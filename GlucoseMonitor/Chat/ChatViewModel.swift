import Foundation
import UIKit

/// State of the dashboard chat: history paging, streaming a reply, quick-log Undo.
@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var items: [ChatItem] = []
    /// Photos the user sent in this session, by local item id: shown in the bubble right after sending.
    @Published private(set) var sentPhotos: [String: UIImage] = [:]
    /// Server message id of each local user bubble, from the stream's Done, so a later history read can
    /// tell when its photo was deleted with the meal note.
    private var serverIdForLocal: [String: String] = [:]
    private var streamingUserItemId: String?
    /// Id of the message that was on top before an older page was prepended; the view scrolls back to it.
    @Published private(set) var scrollAnchorId: String?
    @Published private(set) var isSending = false
    @Published private(set) var isLoadingOlder = false
    @Published private(set) var hasMoreHistory = true
    @Published private(set) var historyLoaded = false
    @Published private(set) var hitRate: BackendAPI.AssistantHitRate?
    /// Plan cards with an action in flight; their buttons are disabled (double-tap protection).
    @Published private(set) var busyPlanIds: Set<String> = []
    /// Per plan card: where the user is on the history banner (nothing preselected).
    @Published private(set) var bannerStates: [String: HistoryBannerState] = [:]
    /// Event proposals with a Confirm in flight; their buttons are disabled (double-tap protection).
    @Published private(set) var busyProposalIds: Set<String> = []
    /// Sick mode cards with a command in flight; their buttons are disabled.
    @Published private(set) var busySickIds: Set<String> = []
    /// Units-only logs with a "meal or correction" answer in flight.
    @Published private(set) var busyPurposeIds: Set<String> = []
    /// Logged rows whose question waits for the injection-site step to finish.
    @Published private(set) var heldFollowUpIds: Set<String> = []
    /// Logged rows whose question was answered here (a button was pressed); it is not asked again.
    @Published private(set) var answeredFollowUpIds: Set<String> = []
    /// Removal cards with a Remove in flight; their buttons are disabled (double-tap protection).
    @Published private(set) var busyRemovalIds: Set<String> = []

    /// Called after a quick log is written or undone, so the dashboard reloads notes, IOB and COB.
    var onNotesChanged: (() -> Void)?
    /// Called instead of `onNotesChanged` when the chat wrote dose notes (quick log, plan Took), so the
    /// dashboard can ask where the dose was injected.
    var onDoseLogged: ((_ noteIds: [String]) -> Void)?
    /// Called after a meal plan is eaten (carb note saved): collapse chat and show the dashboard.
    var onMealLogged: (() -> Void)?

    private let service: AssistantChatService
    private let pageSize: Int
    private let now: () -> Date
    private let timeZone: TimeZone
    /// Ids of items shown from the on-device cache until the server's page replaces them.
    private var cachedItemIds: Set<String> = []
    /// The live sick mode status (the dashboard's); sick mode cards rebuilt from history are judged against it.
    private var sickStatus: SickModeStatus?

    init(service: AssistantChatService = BackendAssistantService(), pageSize: Int = 30,
         now: @escaping () -> Date = Date.init, timeZone: TimeZone = .current) {
        self.service = service
        self.pageSize = pageSize
        self.now = now
        self.timeZone = timeZone
    }

    /// The glycemic question awaiting an answer; rendered as the last bubble regardless of new messages.
    @Published private(set) var pendingPrompt: BackendAPI.GlycemicEvent?
    private var pendingPromptText = ""

    /// Answers the prompt (AppState confirm); returns false when saving failed and the prompt must stay.
    var onAnswerPrompt: ((_ event: BackendAPI.GlycemicEvent, _ category: String, _ carbs: Double?, _ insulin: Double?) async -> Bool)?
    /// "Nothing": dismisses the event; returns false on failure.
    var onDismissPrompt: ((_ event: BackendAPI.GlycemicEvent) async -> Bool)?
    /// "Not sure": hides the question on this device only.
    var onSnoozePrompt: (() -> Void)?

    /// History plus the pinned prompt bubble, in display order.
    var bubbles: [ChatItem] {
        // A photo-only message whose photo was deleted with its meal note has nothing left to show.
        let shown = withoutUselessPhotos(items).filter { $0.kind != .user(text: "", hasPhoto: false) }
        guard let event = pendingPrompt else { return shown }
        return shown + [ChatItem(id: "prompt-\(event.id)", createdAt: event.windowEnd,
                                 kind: .glycemicPrompt(event, text: pendingPromptText))]
    }

    /// A photo has done its job once its plan is replaced or skipped, or the reply to it failed: the bubble
    /// then shows only its text. Works from the items, so it holds after a history reload too.
    private func withoutUselessPhotos(_ all: [ChatItem]) -> [ChatItem] {
        let newest = newestPlanId
        var out = all
        var photoIndex: Int?
        for i in out.indices {
            switch out[i].kind {
            case .user(_, let hasPhoto):
                photoIndex = hasPhoto ? i : nil
            case .mealPlan(let card):
                if let j = photoIndex,
                   card.payload.phase == .skipped || MealPlanRules.isReplaced(card, newestPlanId: newest) {
                    dropPhoto(in: &out, at: j)
                    photoIndex = nil
                }
            case .error:
                if let j = photoIndex { dropPhoto(in: &out, at: j); photoIndex = nil }
            default:
                if out[i].isFailed, let j = photoIndex { dropPhoto(in: &out, at: j); photoIndex = nil }
            }
        }
        return out
    }

    private func dropPhoto(in list: inout [ChatItem], at j: Int) {
        if case .user(let text, true) = list[j].kind { list[j].kind = .user(text: text, hasPhoto: false) }
    }

    var lastMessageLine: String? {
        bubbles.last(where: { !$0.previewText.isEmpty })?.previewText
    }

    // MARK: Glycemic prompt

    func setPendingPrompt(_ event: BackendAPI.GlycemicEvent?, displayUnit: String) {
        pendingPrompt = event
        pendingPromptText = event.map { ChatFormatting.promptText($0, unit: displayUnit) } ?? ""
    }

    func answerPrompt(category: String, carbs: Double?, insulin: Double?) async {
        guard let event = pendingPrompt, let handler = onAnswerPrompt else { return }
        guard await handler(event, category, carbs, insulin) else { return }
        clearPrompt(event)
        appendAssistant(ChatFormatting.promptConfirmation(category: category, carbs: carbs, insulin: insulin))
    }

    func dismissPrompt() async {
        guard let event = pendingPrompt, let handler = onDismissPrompt else { return }
        guard await handler(event) else { return }
        clearPrompt(event)
        appendAssistant("OK, nothing to log.")
    }

    func snoozePrompt() {
        onSnoozePrompt?()
        pendingPrompt = nil
        pendingPromptText = ""
    }

    private func clearPrompt(_ event: BackendAPI.GlycemicEvent) {
        if pendingPrompt?.id == event.id { pendingPrompt = nil; pendingPromptText = "" }
    }

    private func appendAssistant(_ text: String) {
        items.append(ChatItem(id: "local-\(UUID().uuidString)", createdAt: now(), kind: .assistant(text: text)))
    }

    // MARK: Hit rate

    /// "Twin 74%" once enough forecasts are checked, "Twin learning" before that; nil (pill hidden) until the
    /// first check. A percent from one or two checks would read as "100%" and look like proof of accuracy.
    var hitRateLabel: String? {
        guard let rate = hitRate, rate.checks > 0 else { return nil }
        guard rate.isSettled, let percent = rate.percent else { return "Twin learning" }
        return "Twin \(Int(percent.rounded()))%"
    }

    /// VoiceOver text for the pill.
    var hitRateAccessibilityLabel: String? {
        guard let label = hitRateLabel, let rate = hitRate else { return nil }
        guard rate.isSettled else {
            let needed = rate.minChecks ?? BackendAPI.AssistantHitRate.defaultMinChecks
            return "Twin still learning: \(rate.checks) of \(needed) forecast checks so far, tap to see suggested coefficients"
        }
        return "\(label) forecast accuracy, tap to see suggested coefficients"
    }

    func loadHitRate() async {
        do {
            hitRate = try await service.fetchHitRate()
        } catch {
            // Keep the last value (or no pill); the next appearance retries.
        }
    }

    // MARK: History

    /// The first open shows the page cached on device at once, then the server's newest page replaces it.
    /// The hit-rate pill loads alongside, not before.
    func loadInitial() async {
        async let hitRateLoaded: Void = loadHitRate()
        if !historyLoaded, cachedItemIds.isEmpty, let cached = service.cachedHistory(), !cached.isEmpty {
            let shown = mapHistory(cached).filter { item in !items.contains { $0.id == item.id } }
            cachedItemIds = Set(shown.map(\.id))
            items = shown + items
        }
        do {
            let page = try await service.fetchHistory(before: nil, limit: pageSize)
            if historyLoaded {
                let mapped = Self.items(fromNewestFirst: page)
                appendNoteCaptions(mapped)
                dropDeletedPhotos(mapped)
            } else {
                let fresh = mapHistory(page)
                let freshIds = Set(fresh.map(\.id))
                // Keep only what this session added (a message sent while loading), not the cached copy. A
                // local bubble older than the newest server row is already in the page under its server id.
                let newest = fresh.map(\.createdAt).max() ?? .distantPast
                let added = items.filter {
                    !cachedItemIds.contains($0.id) && !freshIds.contains($0.id)
                        && !($0.id.hasPrefix("local-") && $0.createdAt <= newest)
                }
                items = fresh + added
                cachedItemIds = []
                hasMoreHistory = page.count >= pageSize
                historyLoaded = true
            }
        } catch {
            // Keep the cached copy (or nothing); the input still works and reloadIfNeeded retries.
        }
        await hitRateLoaded
    }

    /// The chat page stays alive behind the other tabs, so nothing else would load again after a failed
    /// first load: called when the tab is opened and when the app returns to the foreground.
    func reloadIfNeeded() async {
        guard !historyLoaded, !isSending else { return }
        await loadInitial()
    }

    func loadOlder() async {
        guard historyLoaded, hasMoreHistory, !isLoadingOlder, let oldest = items.first else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await service.fetchHistory(before: oldest.createdAt, limit: pageSize)
            let known = Set(items.map(\.id))
            let older = mapHistory(page).filter { !known.contains($0.id) }
            hasMoreHistory = page.count >= pageSize
            guard !older.isEmpty else { return }
            scrollAnchorId = oldest.id
            items = older + items
        } catch {
            // Keep what is shown; scrolling to the top again retries.
        }
    }

    /// Maps a newest-first history page to oldest-first items. A quick-log reply reads its Undo state
    /// from the USER row it belongs to (`payload.undone`). A meal plan row becomes its card followed by
    /// the explanation text.
    static func items(fromNewestFirst rows: [BackendAPI.ChatMessageDTO]) -> [ChatItem] {
        let undoneUserIds = Set(rows.filter { $0.role == "USER" && $0.payload?.undone == true }.map(\.id))
        return rows.reversed().flatMap { row -> [ChatItem] in
            if row.role != "USER", let payload = row.eventProposal {
                let card = EventProposalCard(messageId: row.id, payload: payload, text: row.text)
                return [ChatItem(id: row.id, createdAt: row.createdAt, kind: .eventProposal(card))]
            }
            if row.role == "USER", row.intent == "note_logged" {
                return [ChatItem(id: row.id, createdAt: row.createdAt, kind: .noteLogged(row.text ?? ""))]
            }
            if row.role == "USER", row.intent == "note_deleted" {
                return [ChatItem(id: row.id, createdAt: row.createdAt, kind: .noteDeleted(row.text ?? ""))]
            }
            if row.role != "USER", let payload = row.noteRemoval {
                let card = NoteRemovalCard(messageId: row.id, payload: payload)
                return [ChatItem(id: row.id, createdAt: row.createdAt, kind: .noteRemoval(card))]
            }
            if row.role != "USER", let payload = row.sickModeProposal,
               let card = SickModeChatCard(messageId: row.id, action: payload.action, severity: payload.severity,
                                           current: nil, isRestored: true) {
                // The same card the stream's `sickMode` event shows; it takes the reply text's place there too.
                return [ChatItem(id: row.id, createdAt: row.createdAt, kind: .sickMode(card))]
            }
            if let payload = row.mealPlan, let card = MealPlanCard(messageId: row.id, payload: payload) {
                // The card says it all, so the reply text that came with the plan is not shown.
                return [ChatItem(id: row.id, createdAt: row.createdAt, kind: .mealPlan(card))]
            }
            var out = [item(from: row, undoneUserIds: undoneUserIds)]
            if row.role != "USER", let citations = row.payload?.citations, !citations.isEmpty {
                out.append(ChatItem(id: "citations-\(row.id)", createdAt: row.createdAt, kind: .citations(citations)))
            }
            if row.role != "USER", let episodes = row.payload?.episodes, !episodes.isEmpty {
                out.insert(ChatItem(id: "episodes-\(row.id)", createdAt: row.createdAt, kind: .episodes(episodes)), at: 0)
            }
            return out
        }
    }

    /// A history page as items, with restored sick mode cards judged against the live status.
    private func mapHistory(_ rows: [BackendAPI.ChatMessageDTO]) -> [ChatItem] {
        withLiveSickStatus(Self.items(fromNewestFirst: rows))
    }

    private static func item(from row: BackendAPI.ChatMessageDTO, undoneUserIds: Set<String>) -> ChatItem {
        if row.role == "USER" {
            return ChatItem(id: row.id, createdAt: row.createdAt,
                            kind: .user(text: row.text ?? "", hasPhoto: row.hasPhoto))
        }
        if let p = row.payload, p.type == "logged" {
            let userId = p.userMessageId ?? row.id
            let entry = ChatLoggedEntry(summary: p.summary ?? row.text ?? "", forecastMin: p.forecastMin,
                                        undoMessageId: userId,
                                        undone: undoneUserIds.contains(userId) || p.undone == true,
                                        followUp: p.followUp, purpose: p.purpose, replyMessageId: row.id)
            return ChatItem(id: row.id, createdAt: row.createdAt, kind: .logged(entry))
        }
        return ChatItem(id: row.id, createdAt: row.createdAt, kind: .assistant(text: row.text ?? ""),
                        isFailed: row.intent == "question_failed" || row.intent == "meal_prep_failed")
    }

    // MARK: Sending

    func send(text: String, photo: UIImage?, secondPhoto: UIImage? = nil) async {
        await send(text: text, photoJPEG: photo.flatMap(BackendAPI.assistantPhotoJPEG),
                   secondPhotoJPEG: secondPhoto.flatMap(BackendAPI.assistantPhotoJPEG))
    }

    @discardableResult
    func send(text: String, photoJPEG: Data?, secondPhotoJPEG: Data? = nil) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSending, !trimmed.isEmpty || photoJPEG != nil else { return false }
        sendFailed = false
        isSending = true
        defer { isSending = false }

        let sentAt = now()
        let userItemId = "local-\(UUID().uuidString)"
        streamingUserItemId = userItemId
        defer { streamingUserItemId = nil }
        if let photoJPEG, let image = UIImage(data: photoJPEG) { sentPhotos[userItemId] = image }
        items.append(ChatItem(id: userItemId, createdAt: sentAt,
                              kind: .user(text: trimmed, hasPhoto: photoJPEG != nil)))
        let replyId = "local-\(UUID().uuidString)"
        items.append(ChatItem(id: replyId, createdAt: sentAt, kind: .assistant(text: "")))

        do {
            try await service.sendMessage(text: trimmed.isEmpty ? nil : trimmed, photoJPEG: photoJPEG,
                                          secondPhotoJPEG: secondPhotoJPEG,
                                          clientTime: BackendAPI.assistantClientTime(sentAt, timeZone: timeZone),
                                          timezone: timeZone.identifier) { [weak self] event in
                self?.apply(event, to: replyId)
            }
            // Meal-prep streams plan before the explanation; reveal the card when the
            // stream ends (Done may be missing on older fixtures).
            flushHeldReply(replyId)
        } catch {
            clearHeldReply()
            // A 4xx carries the server's reason (e.g. the phone clock is off); show it as-is.
            appendError(MealPlanRules.serverRejection(error)
                        ?? "Couldn't reach the assistant. \(error.localizedDescription)", replacing: replyId)
        }
        // A reply that never got text (e.g. the stream ended early) leaves no empty bubble behind.
        if let i = index(of: replyId), items[i].kind == .assistant(text: "") { items.remove(at: i) }
        // The stream's plan has no items; the stored payload does (Edit needs them).
        if let planId = streamedPlanId { streamedPlanId = nil; await refreshPlan(messageId: planId) }
        await loadHitRate() // a quick log can add a frozen snapshot
        // Saves the newest page on the device; without it this exchange is missing from the next launch.
        if historyLoaded { _ = try? await service.fetchHistory(before: nil, limit: pageSize) }
        return !sendFailed
    }

    private func attachBanner(messageId: String, _ banner: BackendAPI.HistoryBanner) {
        guard let i = index(of: messageId), case .mealPlan(var card) = items[i].kind else { return }
        card.payload.banner = banner
        items[i].kind = .mealPlan(card)
    }

    private var sendFailed = false
    private var streamedPlanId: String?
    /// A meal plan is held until the stream finishes, so the card appears once and complete.
    private var holdMealReply = false
    private var heldPlan: (messageId: String, plan: BackendAPI.MealPlan, plannedAt: Date?, doseValidUntil: Date?)?
    private var heldBanner: (messageId: String, banner: BackendAPI.HistoryBanner)?
    private var heldText = ""

    private func apply(_ event: BackendAPI.AssistantEvent, to replyId: String) {
        guard let i = index(of: replyId) else { return }
        switch event {
        case .token(let piece):
            if holdMealReply {
                heldText += piece
            } else if case .assistant(let text) = items[i].kind {
                items[i].kind = .assistant(text: text + piece)
            }
        case .logged(let logged):
            items[i].kind = .logged(ChatLoggedEntry(summary: logged.summary, forecastMin: logged.forecastMin,
                                                    undoMessageId: nil, undone: false,
                                                    followUp: logged.followUp))
            if logged.followUp != nil, onDoseLogged != nil { heldFollowUpIds.insert(replyId) }
            notesWritten(logged.noteIds)
        case .done(let done):
            flushHeldReply(replyId)
            if let local = streamingUserItemId, let serverId = done.userMessageId {
                serverIdForLocal[local] = serverId
            }
            if done.intent == "meal_prep_failed" { items[i].isFailed = true }
            if case .logged(var entry) = items[i].kind {
                entry.undoMessageId = done.userMessageId ?? done.assistantMessageId
                entry.replyMessageId = done.assistantMessageId
                items[i].kind = .logged(entry)
            }
        case .error(let message):
            clearHeldReply()
            appendError(message, replacing: replyId)
        case .plan(let messageId, let plan, let plannedAt, let doseValidUntil):
            // Hold until Done/stream end.
            holdMealReply = true
            heldPlan = (messageId, plan, plannedAt, doseValidUntil)
            streamedPlanId = messageId
        case .episodes(let episodes):
            // A meal plan does not list similar meals. Question replies still show their episodes.
            guard streamedPlanId == nil, !holdMealReply, !episodes.isEmpty else { break }
            items.insert(ChatItem(id: "episodes-\(replyId)", createdAt: items[i].createdAt, kind: .episodes(episodes)), at: i)
        case .banner(let messageId, let banner):
            if holdMealReply {
                heldBanner = (messageId, banner)
            } else {
                attachBanner(messageId: messageId, banner)
            }
        case .citations(let citations):
            guard !citations.isEmpty else { break }
            if !holdMealReply {
                // Under the reply bubble it belongs to (the event arrives before the first token).
                items.insert(ChatItem(id: "citations-\(replyId)", createdAt: items[i].createdAt, kind: .citations(citations)), at: i + 1)
            }
        case .proposal(let messageId, let tags, let comment):
            // No tokens follow a proposal: the bubble (with Confirm / No) takes the reply's place.
            let card = EventProposalCard(messageId: messageId, tags: tags, comment: comment)
            items[i] = ChatItem(id: messageId, createdAt: items[i].createdAt, kind: .eventProposal(card))
        case .sickMode(let messageId, let action, let severity, let current):
            // No tokens follow the card: it takes the reply's place.
            guard let card = SickModeChatCard(messageId: messageId, action: action, severity: severity, current: current) else { break }
            items[i] = ChatItem(id: card.messageId, createdAt: items[i].createdAt, kind: .sickMode(card))
        case .removal(let card):
            // No tokens follow a removal proposal: the bubble (with Remove / Keep) takes the reply's place.
            items[i] = ChatItem(id: card.messageId, createdAt: items[i].createdAt, kind: .noteRemoval(card))
        }
    }

    private func flushHeldReply(_ replyId: String) {
        guard holdMealReply, let i = index(of: replyId) else { return }
        if let pending = heldPlan {
            let card = MealPlanCard(messageId: pending.messageId, plan: pending.plan,
                                    plannedAt: pending.plannedAt, doseValidUntil: pending.doseValidUntil)
            items.insert(ChatItem(id: pending.messageId, createdAt: items[i].createdAt, kind: .mealPlan(card)), at: i)
            if let b = heldBanner { attachBanner(messageId: b.messageId, b.banner) }
        }
        // Without a plan the held text is the whole reply; with one, the card replaces it.
        if heldPlan == nil, !heldText.isEmpty, let j = index(of: replyId), case .assistant(let text) = items[j].kind {
            items[j].kind = .assistant(text: text + heldText)
        }
        clearHeldReply()
    }

    private func clearHeldReply() {
        holdMealReply = false
        heldPlan = nil
        heldBanner = nil
        heldText = ""
    }

    /// Turns an empty reply placeholder into the error row, or appends one after partial text.
    private func appendError(_ message: String, replacing replyId: String) {
        sendFailed = true
        if let i = index(of: replyId), items[i].kind == .assistant(text: "") {
            items[i].kind = .error(message)
        } else {
            items.append(ChatItem(id: "local-\(UUID().uuidString)", createdAt: now(), kind: .error(message)))
        }
    }

    private func notesWritten(_ noteIds: [String]) {
        if let onDoseLogged { onDoseLogged(noteIds) } else { onNotesChanged?() }
    }

    // MARK: Undo

    func undo(itemId: String) async {
        guard let i = index(of: itemId), case .logged(let entry) = items[i].kind,
              !entry.undone, let messageId = entry.undoMessageId else { return }
        do {
            _ = try await service.undo(messageId: messageId)
            // `undone:false` means it was already undone elsewhere; either way the notes are gone.
            if let j = index(of: itemId), case .logged(var current) = items[j].kind {
                current.undone = true
                items[j].kind = .logged(current)
            }
            // Drop the photo from the user bubble immediately so it disappears together with the
            // struck-through logged row, without waiting for the next history refresh.
            if let j = index(of: messageId), case .user(let text, true) = items[j].kind {
                items[j].kind = .user(text: text, hasPhoto: false)
                sentPhotos[messageId] = nil
            }
            onNotesChanged?()
        } catch {
            items.append(ChatItem(id: "local-\(UUID().uuidString)", createdAt: now(),
                                  kind: .error("Undo failed. \(error.localizedDescription)")))
        }
    }

    // MARK: Dose purpose

    /// A question under a log is worth showing only while it can still be answered: not after a button was
    /// pressed, and not once the user has written anything after it (the conversation moved on).
    func followUpIsOpen(_ itemId: String) -> Bool {
        guard !answeredFollowUpIds.contains(itemId), let i = index(of: itemId),
              case .logged(let entry) = items[i].kind,
              let question = entry.question, question != .correctionSaved else { return false }
        return !items[(i + 1)...].contains { if case .user = $0.kind { return true } else { return false } }
    }

    func markFollowUpAnswered(_ itemId: String) {
        answeredFollowUpIds.insert(itemId)
    }

    func revealFollowUps() {
        heldFollowUpIds.removeAll()
    }

    /// "For a meal" / "Just a correction" under a units-only log. The dose is already saved.
    func setDosePurpose(itemId: String, purpose: String) async {
        guard !busyPurposeIds.contains(itemId), let i = index(of: itemId), case .logged(let entry) = items[i].kind,
              entry.question == .purpose, let replyId = entry.replyMessageId else { return }
        busyPurposeIds.insert(itemId)
        defer { busyPurposeIds.remove(itemId) }
        do {
            try await service.setDosePurpose(messageId: replyId, purpose: purpose)
            if let j = index(of: itemId), case .logged(var current) = items[j].kind {
                current.purpose = purpose
                items[j].kind = .logged(current)
                if purpose == "CORRECTION" { answeredFollowUpIds.insert(itemId) }
            }
            onNotesChanged?()
        } catch {
            items.append(ChatItem(id: "local-\(UUID().uuidString)", createdAt: now(),
                                  kind: .error("Couldn't save the answer. \(error.localizedDescription)")))
        }
    }

    // MARK: Meal plan actions

    func tookPlan(messageId: String, doseUnits: Double, pauseMinutes: Int) async {
        await runPlanAction(messageId: messageId, .took(doseUnits: doseUnits, pauseMinutes: pauseMinutes))
    }

    /// Eating now (TOOK) or eating without insulin (PLANNED); nil macros (or nil fields) use the
    /// planned meal. `ateAt` dates a late meal; nil = now.
    func eatPlan(messageId: String, macros: BackendAPI.MealMacros?, ateAt: Date?) async {
        let at = ateAt.map { BackendAPI.assistantClientTime($0, timeZone: timeZone) }
        await runPlanAction(messageId: messageId, .eating(macros ?? BackendAPI.MealMacros(), ateAt: at))
    }

    /// The newest plan card in the chat. A PLANNED card is actionable only if it is this one: the backend
    /// supersedes every older PLANNED plan when it makes a new one, whatever happens to the new one later.
    var newestPlanId: String? {
        for item in items.reversed() {
            if case .mealPlan(let card) = item.kind { return card.messageId }
        }
        return nil
    }

    func setPortion(messageId: String, grams: Double) async {
        await runPlanAction(messageId: messageId, .portion(grams: grams))
    }

    func skipPlan(messageId: String) async {
        await runPlanAction(messageId: messageId, .skip)
    }

    /// Edit: there is no re-plan endpoint, so the edited items go out as a new meal-prep message.
    func replan(items: [BackendAPI.MealPlanItem]) async {
        await send(text: MealPlanRules.replanMessage(items), photoJPEG: nil)
    }

    // MARK: Sick mode card

    /// Runs a card's command. `command` returns the done text on success and nil on failure; on failure the
    /// card keeps its previous state (the app already reports the error).
    func runSickCommand(messageId: String, _ command: () async -> String?) async {
        guard !busySickIds.contains(messageId), let shown = sickCard(messageId), shown.state == .open,
              !shown.awaitingStatus else { return }
        busySickIds.insert(messageId)
        defer { busySickIds.remove(messageId) }
        guard let doneText = await command(), let i = index(of: messageId),
              case .sickMode(var card) = items[i].kind else { return }
        card.state = .done(doneText)
        items[i].kind = .sickMode(card)
    }

    private func sickCard(_ messageId: String) -> SickModeChatCard? {
        guard let i = index(of: messageId), case .sickMode(let card) = items[i].kind else { return nil }
        return card
    }

    /// The dashboard's sick mode status, now and whenever it changes. The backend does not record whether a
    /// card was acted on, so an open card rebuilt from history shows what the live status says: a START card
    /// while sick mode is on, or an END card while it is off, offers nothing. Until the status is known its
    /// buttons stay disabled. Streamed cards keep the status they were proposed with.
    func syncSickMode(_ status: SickModeStatus?) {
        sickStatus = status
        let updated = withLiveSickStatus(items)
        if updated != items { items = updated }
    }

    private func withLiveSickStatus(_ list: [ChatItem]) -> [ChatItem] {
        list.map { item -> ChatItem in
            guard case .sickMode(var card) = item.kind, card.isRestored, card.state == .open else { return item }
            card.current = sickStatus
            var out = item
            out.kind = .sickMode(card)
            return out
        }
    }

    // MARK: Event proposals

    /// Confirm: saves the note once (a second tap while in flight, or on a confirmed card, does nothing).
    func confirmProposal(messageId: String) async {
        guard !busyProposalIds.contains(messageId), proposal(messageId)?.state == .proposed else { return }
        busyProposalIds.insert(messageId)
        defer { busyProposalIds.remove(messageId) }
        do {
            let result = try await service.confirmEvent(
                messageId: messageId, clientTime: BackendAPI.assistantClientTime(now(), timeZone: timeZone),
                timezone: timeZone.identifier)
            setProposalState(messageId, EventProposalRules.state(result.payload?.state ?? result.state))
            if result.noteId != nil { onNotesChanged?() }
        } catch {
            switch MealPlanRules.classify(error) {
            case .conflict:
                // Already confirmed elsewhere (or a second device): show the stored state, not an error.
                await refreshProposal(messageId: messageId)
            case .rejected(let message), .failed(let message):
                items.append(ChatItem(id: "local-\(UUID().uuidString)", createdAt: now(), kind: .error(message)))
            }
        }
    }

    /// "No": nothing is saved; the backend keeps the proposal, so it shows again after a reload.
    func dismissProposal(messageId: String) {
        guard !busyProposalIds.contains(messageId), proposal(messageId)?.state == .proposed else { return }
        setProposalState(messageId, .dismissed)
    }

    private func refreshProposal(messageId: String) async {
        guard let i = index(of: messageId) else { return }
        for before in [nil, items[i].createdAt.addingTimeInterval(60)] as [Date?] {
            guard let page = try? await service.fetchHistory(before: before, limit: pageSize) else { continue }
            if let payload = page.first(where: { $0.id == messageId })?.eventProposal {
                setProposalState(messageId, EventProposalRules.state(payload.state))
                return
            }
        }
    }

    private func proposal(_ messageId: String) -> EventProposalCard? {
        guard let i = index(of: messageId), case .eventProposal(let card) = items[i].kind else { return nil }
        return card
    }

    private func setProposalState(_ messageId: String, _ state: EventProposalCard.State) {
        guard let i = index(of: messageId), case .eventProposal(var card) = items[i].kind else { return }
        card.state = state
        items[i].kind = .eventProposal(card)
    }

    // MARK: Note removal

    /// Remove: deletes the note once (a second tap while in flight, or on a removed card, does nothing).
    func confirmRemoval(messageId: String) async {
        guard !busyRemovalIds.contains(messageId), removal(messageId)?.state == .proposed else { return }
        busyRemovalIds.insert(messageId)
        defer { busyRemovalIds.remove(messageId) }
        do {
            _ = try await service.confirmRemoval(messageId: messageId)
            setRemovalState(messageId, .removed)
            onNotesChanged?()
            await refreshLoggedUndoState()
        } catch {
            switch MealPlanRules.classify(error) {
            case .conflict:
                // Already removed (another device, or a reload raced the tap): the note is gone either way.
                setRemovalState(messageId, .removed)
                onNotesChanged?()
            case .rejected(let message), .failed(let message):
                items.append(ChatItem(id: "local-\(UUID().uuidString)", createdAt: now(), kind: .error(message)))
            }
        }
    }

    /// "Keep": nothing is deleted; the backend keeps the proposal, so it shows again after a reload.
    func keepRemoval(messageId: String) {
        guard !busyRemovalIds.contains(messageId), removal(messageId)?.state == .proposed else { return }
        setRemovalState(messageId, .kept)
    }

    /// A note saved or deleted outside this transcript (Notes tab, dashboard Del) is already a chat row.
    /// Pull those captions in, and turn off Undo on a quick log whose notes are gone. The deletion
    /// caption is the line the peek shows; the original "2u" stays in the history under it.
    func refreshLoggedUndoState() async {
        guard historyLoaded, let page = try? await service.fetchHistory(before: nil, limit: pageSize) else { return }
        let mapped = Self.items(fromNewestFirst: page)
        appendNoteCaptions(mapped)
        dropDeletedPhotos(mapped)
        let undoneIds = Set(mapped.compactMap { item -> String? in
            guard case .logged(let entry) = item.kind, entry.undone else { return nil }
            return entry.undoMessageId
        })
        // A plan whose notes were deleted on the dashboard picks up `notesDeleted` here.
        for item in mapped {
            if case .mealPlan(let card) = item.kind, index(of: card.messageId) != nil {
                setPlanPayload(messageId: card.messageId, card.payload)
            }
        }
        for i in items.indices {
            guard case .logged(var entry) = items[i].kind, !entry.undone,
                  let id = entry.undoMessageId, undoneIds.contains(id) else { continue }
            entry.undone = true
            items[i].kind = .logged(entry)
        }
    }

    /// A meal note deleted with its photo frees the photo on the backend too (the chat message no longer
    /// has one): stop showing it in the bubble, local copy included.
    private func dropDeletedPhotos(_ mapped: [ChatItem]) {
        var serverHasPhoto: [String: Bool] = [:]
        for item in mapped {
            if case .user(_, let hasPhoto) = item.kind { serverHasPhoto[item.id] = hasPhoto }
        }
        for i in items.indices {
            guard case .user(let text, true) = items[i].kind else { continue }
            let id = items[i].id
            guard serverHasPhoto[serverIdForLocal[id] ?? id] == false else { continue }
            items[i].kind = .user(text: text, hasPhoto: false)
            sentPhotos[id] = nil
        }
    }

    /// Insulin and carb notes written outside the open transcript: the logged sentence and, on delete,
    /// the deletion sentence. Other history rows are left alone so a local "2u" bubble is not copied.
    private func appendNoteCaptions(_ mapped: [ChatItem]) {
        let fresh = mapped.filter { item in
            switch item.kind {
            case .noteLogged, .noteDeleted:
                return !items.contains { $0.id == item.id }
            default:
                return false
            }
        }
        if !fresh.isEmpty { items.append(contentsOf: fresh) }
    }

    private func removal(_ messageId: String) -> NoteRemovalCard? {
        guard let i = index(of: messageId), case .noteRemoval(let card) = items[i].kind else { return nil }
        return card
    }

    private func setRemovalState(_ messageId: String, _ state: NoteRemovalCard.State) {
        guard let i = index(of: messageId), case .noteRemoval(var card) = items[i].kind else { return }
        card.state = state
        items[i].kind = .noteRemoval(card)
    }

    // MARK: History banner

    func bannerState(_ messageId: String) -> HistoryBannerState { bannerStates[messageId] ?? .initial }

    /// Use N U / Keep N U: re-checks the chosen dose for lows. OK and AMBER adopt it; RED waits for
    /// `confirmBannerRed`; a refusal or failure keeps the dose unknown.
    func chooseBannerDose(messageId: String, units: Double) async {
        guard let i = index(of: messageId), case .mealPlan(let card) = items[i].kind, card.payload.banner != nil else { return }
        if case .checking = bannerState(messageId) { return }
        bannerStates[messageId] = .checking(units: units)
        do {
            let result = try await service.recheckDose(
                messageId: messageId, doseUnits: units,
                clientTime: BackendAPI.assistantClientTime(now(), timeZone: timeZone), timezone: timeZone.identifier)
            bannerStates[messageId] = HistoryBannerRules.state(units: units, recheck: result)
        } catch {
            switch MealPlanRules.classify(error) {
            case .conflict:
                bannerStates[messageId] = .initial
                await refreshPlan(messageId: messageId)
            case .rejected(let message), .failed(let message):
                bannerStates[messageId] = .unanswered(notice: message)
            }
        }
    }

    /// The second, explicit tap on a RED answer ("Use N U anyway").
    func confirmBannerRed(messageId: String) {
        bannerStates[messageId] = HistoryBannerRules.confirmRed(bannerState(messageId))
    }

    /// The forecast for a dose typed on a plan card; nil when the request failed.
    func previewDose(messageId: String, units: Double) async -> BackendAPI.DoseRecheck? {
        try? await service.recheckDose(
            messageId: messageId, doseUnits: units,
            clientTime: BackendAPI.assistantClientTime(now(), timeZone: timeZone), timezone: timeZone.identifier)
    }

    /// "Back": drop the answer; nothing is selected again.
    func resetBanner(messageId: String) {
        if case .checking = bannerState(messageId) { return }
        bannerStates[messageId] = .initial
    }

    private func runPlanAction(messageId: String, _ action: BackendAPI.MealPlanAction) async {
        guard !busyPlanIds.contains(messageId) else { return }
        busyPlanIds.insert(messageId)
        defer { busyPlanIds.remove(messageId) }
        let at = now()
        do {
            let result = try await service.mealPlanAction(
                messageId: messageId, action: action,
                clientTime: BackendAPI.assistantClientTime(at, timeZone: timeZone), timezone: timeZone.identifier)
            setPlanPayload(messageId: messageId, result.payload)
            if let noteId = result.noteId { notesWritten([noteId]) }
            if case .eating = action { onMealLogged?() }
        } catch {
            switch MealPlanRules.classify(error) {
            case .conflict:
                // Already done elsewhere (or a second tap): show the real state, not an error.
                await refreshPlan(messageId: messageId)
            case .rejected(let message), .failed(let message):
                items.append(ChatItem(id: "local-\(UUID().uuidString)", createdAt: now(), kind: .error(message)))
            }
        }
    }

    /// Re-reads one plan message from history (newest page, then the page around it).
    func refreshPlan(messageId: String) async {
        guard let i = index(of: messageId) else { return }
        let around = items[i].createdAt.addingTimeInterval(60)
        for before in [nil, around] as [Date?] {
            guard let page = try? await service.fetchHistory(before: before, limit: pageSize) else { continue }
            if let row = page.first(where: { $0.id == messageId }), let payload = row.mealPlan, payload.plan != nil {
                setPlanPayload(messageId: messageId, payload)
                return
            }
        }
    }

    private func setPlanPayload(messageId: String, _ payload: BackendAPI.MealPlanPayload) {
        guard let i = index(of: messageId), case .mealPlan(var card) = items[i].kind, payload.plan != nil else { return }
        card.payload = payload
        items[i].kind = .mealPlan(card)
        if payload.phase == .skipped { dropPhoto(before: i) }
    }

    /// Not eating deletes the meal photo on the server; the bubble this session sent must lose it too.
    private func dropPhoto(before planIndex: Int) {
        guard let j = items[..<planIndex].lastIndex(where: { if case .user = $0.kind { true } else { false } }),
              case .user(let text, true) = items[j].kind else { return }
        items[j].kind = .user(text: text, hasPhoto: false)
        sentPhotos[items[j].id] = nil
    }

    private func index(of id: String) -> Int? { items.firstIndex { $0.id == id } }
}
