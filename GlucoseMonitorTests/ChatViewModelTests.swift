import XCTest
@testable import GlucoseMonitor

/// Mock-first tests for the dashboard chat: the backend is replaced by `FakeAssistantService`,
/// which replays scripted NDJSON events and history pages.
@MainActor
final class ChatViewModelTests: XCTestCase {

    // MARK: - Fake

    final class FakeAssistantService: AssistantChatService {
        var scriptedEvents: [BackendAPI.AssistantEvent] = []
        var sendError: Error?
        /// Called after each scripted event is delivered.
        var afterEvent: (() -> Void)?
        var pages: [[BackendAPI.ChatMessageDTO]] = []
        var undoResult = BackendAPI.AssistantUndoResult(messageId: "u1", noteIds: ["n1"], undone: true)
        private(set) var sent: [(text: String?, photo: Data?, clientTime: String, timezone: String)] = []
        private(set) var historyRequests: [(before: Date?, limit: Int)] = []
        private(set) var undone: [String] = []
        var hitRate: Result<BackendAPI.AssistantHitRate, Error> = .success(.init(hits: 0, checks: 0, percent: nil))

        private(set) var hitRateFetches = 0
        func fetchHitRate() async throws -> BackendAPI.AssistantHitRate { hitRateFetches += 1; return try hitRate.get() }

        private(set) var secondPhotos: [Data?] = []

        func sendMessage(text: String?, photoJPEG: Data?, secondPhotoJPEG: Data?, clientTime: String,
                         timezone: String, onEvent: @MainActor @escaping (BackendAPI.AssistantEvent) -> Void) async throws {
            secondPhotos.append(secondPhotoJPEG)
            try await sendMessage(text: text, photoJPEG: photoJPEG, clientTime: clientTime, timezone: timezone,
                                  onEvent: onEvent)
        }

        func sendMessage(text: String?, photoJPEG: Data?, clientTime: String, timezone: String,
                         onEvent: @MainActor @escaping (BackendAPI.AssistantEvent) -> Void) async throws {
            sent.append((text, photoJPEG, clientTime, timezone))
            for e in scriptedEvents { await onEvent(e); afterEvent?() }
            if let sendError { throw sendError }
        }

        /// The page "on device"; `beforeFetch` runs as each history request starts.
        var cached: [BackendAPI.ChatMessageDTO]?
        var beforeFetch: (() -> Void)?
        var historyError: Error?
        func cachedHistory() -> [BackendAPI.ChatMessageDTO]? { cached }

        func fetchHistory(before: Date?, limit: Int) async throws -> [BackendAPI.ChatMessageDTO] {
            historyRequests.append((before, limit))
            beforeFetch?()
            if let historyError { throw historyError }
            return pages.isEmpty ? [] : pages.removeFirst()
        }

        func undo(messageId: String) async throws -> BackendAPI.AssistantUndoResult {
            undone.append(messageId)
            return undoResult
        }

        func recheckDose(messageId: String, doseUnits: Double, clientTime: String,
                         timezone: String) async throws -> BackendAPI.DoseRecheck { throw URLError(.badServerResponse) }
        func confirmEvent(messageId: String, clientTime: String,
                          timezone: String) async throws -> BackendAPI.EventConfirmResult { throw URLError(.badURL) }

        var planResult: Result<BackendAPI.MealPlanActionResult, Error> = .failure(URLError(.badServerResponse))
        /// Suspends inside the call so a second tap can arrive while the first is in flight.
        var planActionYields = false
        private(set) var planActions: [(messageId: String, action: BackendAPI.MealPlanAction, clientTime: String, timezone: String)] = []

        func mealPlanAction(messageId: String, action: BackendAPI.MealPlanAction, clientTime: String,
                            timezone: String) async throws -> BackendAPI.MealPlanActionResult {
            planActions.append((messageId, action, clientTime, timezone))
            if planActionYields { try? await Task.sleep(nanoseconds: 50_000_000) }
            return try planResult.get()
        }
    }

    private func row(_ id: String, _ t: TimeInterval, role: String = "USER", text: String? = nil,
                     intent: String? = nil,
                     payload: BackendAPI.ChatMessagePayload? = nil) -> BackendAPI.ChatMessageDTO {
        BackendAPI.ChatMessageDTO(id: id, createdAt: Date(timeIntervalSince1970: t), role: role,
                                  text: text ?? id, intent: intent, hasPhoto: false, noteIds: [], payload: payload)
    }

    private let fixedNow = Date(timeIntervalSince1970: 1_793_358_000) // 2026-10-30T11:00:00Z

    private func makeVM(_ fake: FakeAssistantService, pageSize: Int = 3) -> ChatViewModel {
        ChatViewModel(service: fake, pageSize: pageSize, now: { self.fixedNow },
                      timeZone: TimeZone(identifier: "Europe/Berlin")!)
    }

    // MARK: - Sick mode card

    private let sickCardId = UUID(uuidString: "6F1C2A52-0D1E-4C53-9A53-3B1F0A9D7E11")!

    private func makeSickVM() async -> ChatViewModel {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.sickMode(messageId: sickCardId, action: "START", severity: .mild,
                                         current: SickModeStatus(active: false))]
        let vm = makeVM(fake)
        await vm.send(text: "I'm sick", photoJPEG: nil)
        return vm
    }

    private func sickCard(_ vm: ChatViewModel) -> SickModeChatCard? {
        for item in vm.items { if case .sickMode(let c) = item.kind { return c } }
        return nil
    }

    func testSickCommandSuccessMarksTheCardDone() async {
        let vm = await makeSickVM()
        let id = sickCardId.uuidString.lowercased()
        await vm.runSickCommand(messageId: id) { "Sick mode is on · mild" }
        XCTAssertEqual(sickCard(vm)?.state, .done("Sick mode is on · mild"))
        XCTAssertTrue(vm.busySickIds.isEmpty)
    }

    func testSickCommandFailureKeepsTheCardOpenAndClearsBusy() async {
        let vm = await makeSickVM()
        await vm.runSickCommand(messageId: sickCardId.uuidString.lowercased()) { nil }
        XCTAssertEqual(sickCard(vm)?.state, .open)
        XCTAssertTrue(vm.busySickIds.isEmpty)
    }

    func testSickCommandWhileBusyIsIgnored() async {
        let vm = await makeSickVM()
        let id = sickCardId.uuidString.lowercased()
        var secondRan = false
        let first = Task { @MainActor in
            await vm.runSickCommand(messageId: id) {
                try? await Task.sleep(nanoseconds: 100_000_000)
                return "first"
            }
        }
        while !vm.busySickIds.contains(id) { await Task.yield() }
        await vm.runSickCommand(messageId: id) { secondRan = true; return "second" }
        await first.value
        XCTAssertFalse(secondRan)
        XCTAssertEqual(sickCard(vm)?.state, .done("first"))
    }

    func testSickCommandOnADoneCardIsIgnored() async {
        let vm = await makeSickVM()
        let id = sickCardId.uuidString.lowercased()
        await vm.runSickCommand(messageId: id) { "done" }
        var ran = false
        await vm.runSickCommand(messageId: id) { ran = true; return "again" }
        XCTAssertFalse(ran)
        XCTAssertEqual(sickCard(vm)?.state, .done("done"))
    }

    // MARK: - Sick mode card from history

    private func sickHistoryRows(action: String = "START", severity: String? = "MODERATE") throws -> [BackendAPI.ChatMessageDTO] {
        let sev = severity.map { #","severity":"\#($0)""# } ?? ""
        let json = #"""
        [{"id":"6f1c2a52-0d1e-4c53-9a53-3b1f0a9d7e11","createdAt":"2026-10-30T10:00:00Z","role":"ASSISTANT",
          "text":"Sorry you are unwell. Turn on sick mode? Tap the card.","intent":"sick_mode_proposal",
          "hasPhoto":false,"noteIds":[],
          "payload":{"userMessageId":"u1","language":"en","action":"\#(action)"\#(sev)}}]
        """#
        return try GlucoseMonitorAPI.jsonDecoder().decode([BackendAPI.ChatMessageDTO].self, from: Data(json.utf8))
    }

    func testSickModeProposalRowDecodesItsPayload() throws {
        let rows = try sickHistoryRows()
        XCTAssertEqual(rows.first?.sickModeProposal,
                       BackendAPI.SickModeProposalPayload(action: "START", severity: .moderate))
        XCTAssertNil(try sickHistoryRows(severity: "VERY_SICK").first?.sickModeProposal)
        XCTAssertEqual(try sickHistoryRows(action: "END", severity: nil).first?.sickModeProposal,
                       BackendAPI.SickModeProposalPayload(action: "END", severity: nil))
    }

    func testSickModeProposalRowBecomesARestoredCard() throws {
        let items = ChatViewModel.items(fromNewestFirst: try sickHistoryRows())
        guard case .sickMode(let card) = items.first?.kind else { return XCTFail("not a sick mode card") }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.id, "6f1c2a52-0d1e-4c53-9a53-3b1f0a9d7e11")
        XCTAssertEqual(card.messageId, "6f1c2a52-0d1e-4c53-9a53-3b1f0a9d7e11")
        XCTAssertEqual(card.action, .start)
        XCTAssertEqual(card.severity, .moderate)
        XCTAssertTrue(card.isRestored)
        XCTAssertTrue(card.awaitingStatus)
    }

    func testSickModeProposalRowWithAnUnknownSeverityOrActionStaysText() throws {
        for rows in [try sickHistoryRows(severity: "VERY_SICK"), try sickHistoryRows(action: "PAUSE")] {
            guard case .assistant(let text) = ChatViewModel.items(fromNewestFirst: rows).first?.kind else {
                return XCTFail("expected plain text")
            }
            XCTAssertEqual(text, "Sorry you are unwell. Turn on sick mode? Tap the card.")
        }
    }

    func testRestoredStartCardOffersNothingWhileSickModeIsAlreadyOn() async throws {
        let fake = FakeAssistantService()
        fake.pages = [try sickHistoryRows()]
        let vm = makeVM(fake)
        vm.syncSickMode(SickModeStatus(active: true, severity: .moderate))
        await vm.loadInitial()
        XCTAssertEqual(sickCard(vm)?.alreadyOn, true)
        XCTAssertFalse(sickCard(vm)?.awaitingStatus ?? true)
    }

    func testRestoredCardWaitsForTheLiveStatusThenFollowsIt() async throws {
        let fake = FakeAssistantService()
        fake.pages = [try sickHistoryRows(action: "END", severity: nil)]
        let vm = makeVM(fake)
        await vm.loadInitial()
        let id = "6f1c2a52-0d1e-4c53-9a53-3b1f0a9d7e11"
        var ran = false
        await vm.runSickCommand(messageId: id) { ran = true; return "ended" }
        XCTAssertFalse(ran, "status unknown: the restored card must not act")

        vm.syncSickMode(SickModeStatus(active: false))
        XCTAssertEqual(sickCard(vm)?.alreadyOff, true)

        vm.syncSickMode(SickModeStatus(active: true, severity: .mild))
        XCTAssertEqual(sickCard(vm)?.alreadyOff, false)
        await vm.runSickCommand(messageId: id) { ran = true; return SickModeChatCard.doneEndedText }
        XCTAssertTrue(ran)
        XCTAssertEqual(sickCard(vm)?.state, .done(SickModeChatCard.doneEndedText))

        // A done card keeps its text whatever the status does next.
        vm.syncSickMode(SickModeStatus(active: true, severity: .mild))
        XCTAssertEqual(sickCard(vm)?.state, .done(SickModeChatCard.doneEndedText))
    }

    func testStreamedSickCardIgnoresTheLiveStatus() async {
        let vm = await makeSickVM()
        vm.syncSickMode(SickModeStatus(active: true, severity: .severe))
        XCTAssertEqual(sickCard(vm)?.current, SickModeStatus(active: false))
    }

    // MARK: - Hit rate

    func testHitRateHiddenWhenNoChecks() async {
        let fake = FakeAssistantService()
        fake.hitRate = .success(.init(hits: 0, checks: 0, percent: nil))
        let vm = makeVM(fake)
        await vm.loadHitRate()
        XCTAssertNil(vm.hitRateLabel)
    }

    func testHitRatePillTextShowsRoundedPercent() async {
        let fake = FakeAssistantService()
        fake.hitRate = .success(.init(hits: 37, checks: 50, percent: 74.0))
        let vm = makeVM(fake)
        await vm.loadHitRate()
        XCTAssertEqual(vm.hitRateLabel, "Twin 74%")
    }

    func testHitRateFetchFailureKeepsPillHidden() async {
        let fake = FakeAssistantService()
        fake.hitRate = .failure(URLError(.notConnectedToInternet))
        let vm = makeVM(fake)
        await vm.loadHitRate()
        XCTAssertNil(vm.hitRateLabel)
    }

    func testHitRateLoadedOnAppearWithoutExpanding() async {
        let fake = FakeAssistantService()
        fake.hitRate = .success(.init(hits: 37, checks: 50, percent: 74.0))
        let vm = makeVM(fake)
        await vm.loadInitial()
        XCTAssertEqual(vm.hitRateLabel, "Twin 74%")
        await vm.loadInitial() // later appearances refresh it too
        XCTAssertEqual(fake.hitRateFetches, 2)
    }

    func testCompletedSendRefreshesHitRate() async {
        let fake = FakeAssistantService()
        let vm = makeVM(fake)
        await vm.loadInitial()
        XCTAssertNil(vm.hitRateLabel)
        fake.hitRate = .success(.init(hits: 20, checks: 20, percent: 100.0, minChecks: 20))
        await vm.send(text: "5u", photoJPEG: nil)
        XCTAssertEqual(vm.hitRateLabel, "Twin 100%")
    }

    /// Dec 26: a new user's first checks showed "Twin 100%". The new backend sends no percent before 20 checks.
    func testFewChecksShowLearningNotAPercent() async {
        let fake = FakeAssistantService()
        fake.hitRate = .success(.init(hits: 2, checks: 2, percent: nil, minChecks: 20))
        let vm = makeVM(fake)
        await vm.loadHitRate()
        XCTAssertEqual(vm.hitRateLabel, "Twin learning")
        XCTAssertEqual(vm.hitRateAccessibilityLabel,
                       "Twin still learning: 2 of 20 forecast checks so far, tap to see suggested coefficients")
    }

    /// An older backend sends a percent from the first check and no minChecks: still "learning".
    func testOlderBackendPercentFromTwoChecksStillLearning() async {
        let fake = FakeAssistantService()
        fake.hitRate = .success(.init(hits: 2, checks: 2, percent: 100.0))
        let vm = makeVM(fake)
        await vm.loadHitRate()
        XCTAssertEqual(vm.hitRateLabel, "Twin learning")
    }

    func testPercentShownFromMinChecks() async {
        let fake = FakeAssistantService()
        fake.hitRate = .success(.init(hits: 15, checks: 19, percent: 78.9))
        let vm = makeVM(fake)
        await vm.loadHitRate()
        XCTAssertEqual(vm.hitRateLabel, "Twin learning")

        fake.hitRate = .success(.init(hits: 15, checks: 20, percent: 75.0, minChecks: 20))
        await vm.loadHitRate()
        XCTAssertEqual(vm.hitRateLabel, "Twin 75%")
        XCTAssertEqual(vm.hitRateAccessibilityLabel, "Twin 75% forecast accuracy, tap to see suggested coefficients")
    }

    func testHitRateDecodesMinChecks() throws {
        let json = #"{"hits":2,"checks":2,"percent":null,"minChecks":20}"#.data(using: .utf8)!
        let r = try JSONDecoder().decode(BackendAPI.AssistantHitRate.self, from: json)
        XCTAssertEqual(r, .init(hits: 2, checks: 2, percent: nil, minChecks: 20))
        let old = #"{"hits":2,"checks":2,"percent":100.0}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(BackendAPI.AssistantHitRate.self, from: old).minChecks)
    }

    // MARK: - History paging

    func testLoadInitialShowsNewestPageOldestFirst() async {
        let fake = FakeAssistantService()
        fake.pages = [[row("m3", 300), row("m2", 200), row("m1", 100)]] // server: newest first
        let vm = makeVM(fake)
        await vm.loadInitial()
        XCTAssertEqual(vm.items.map(\.id), ["m1", "m2", "m3"])
        XCTAssertNil(fake.historyRequests.first?.before)
        XCTAssertEqual(fake.historyRequests.first?.limit, 3)
        XCTAssertTrue(vm.hasMoreHistory)
    }

    func testCachedHistoryShowsBeforeTheServerPageThenIsReplaced() async {
        let fake = FakeAssistantService()
        fake.cached = [row("m2", 200), row("gone", 150), row("m1", 100)]
        fake.pages = [[row("m3", 300), row("m2", 200), row("m1", 100)]]
        let vm = makeVM(fake)
        var shownWhileLoading: [String] = []
        fake.beforeFetch = { shownWhileLoading = vm.items.map(\.id) }

        await vm.loadInitial()

        XCTAssertEqual(shownWhileLoading, ["m1", "gone", "m2"], "the cached page shows before the network answers")
        XCTAssertEqual(vm.items.map(\.id), ["m1", "m2", "m3"], "the server page replaces the cached copy")
        XCTAssertTrue(vm.historyLoaded)
    }

    func testCachedHistoryStaysWhenTheServerIsUnreachable() async {
        let fake = FakeAssistantService()
        fake.cached = [row("m2", 200), row("m1", 100)]
        fake.historyError = URLError(.notConnectedToInternet)
        let vm = makeVM(fake)

        await vm.loadInitial()

        XCTAssertEqual(vm.items.map(\.id), ["m1", "m2"])
        XCTAssertFalse(vm.historyLoaded, "the next appearance retries the server")
    }

    func testDefaultPageIsTheLast30Messages() async {
        let fake = FakeAssistantService()
        let vm = ChatViewModel(service: fake)
        await vm.loadInitial()
        XCTAssertEqual(fake.historyRequests.first?.limit, 30)
    }

    func testHistoryCacheRoundTripsTheRawPageAndClears() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chat-cache-\(UUID().uuidString).json")
        let json = #"[{"id":"m1","createdAt":"2026-10-31T11:00:00Z","role":"USER","text":"hi","intent":null,"hasPhoto":false,"noteIds":[]}]"#
        ChatHistoryCache.save(Data(json.utf8), to: url)
        XCTAssertEqual(ChatHistoryCache.load(from: url)?.map(\.id), ["m1"])
        ChatHistoryCache.clear(at: url)
        XCTAssertNil(ChatHistoryCache.load(from: url))
    }

    func testSignOutRemovesEveryUsersChatCache() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["chat-history-v1.json", "chat-history-v1-che.json", "other.json"] {
            try Data("[]".utf8).write(to: dir.appendingPathComponent(name))
        }

        ChatHistoryCache.removeAll(in: dir)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["other.json"])
    }

    func testAFailedFirstLoadIsRetriedWhenTheChatIsOpenedAgain() async {
        let fake = FakeAssistantService()
        fake.historyError = URLError(.notConnectedToInternet)
        let vm = makeVM(fake)
        await vm.loadInitial()
        XCTAssertTrue(vm.items.isEmpty)

        fake.historyError = nil
        fake.pages = [[row("a", 1)]]
        await vm.reloadIfNeeded()

        XCTAssertEqual(vm.items.map(\.id), ["a"])
        XCTAssertTrue(vm.historyLoaded)
    }

    func testReloadDoesNotDuplicateAMessageTheServerAlreadyHas() async {
        let fake = FakeAssistantService()
        fake.historyError = URLError(.notConnectedToInternet)
        let vm = makeVM(fake)
        await vm.loadInitial()
        await vm.send(text: "hello", photo: nil)

        fake.historyError = nil
        // Stamped after the local bubbles: the server saved this exchange.
        fake.pages = [[row("u", Date().timeIntervalSince1970 + 60, text: "hello")]]
        await vm.reloadIfNeeded()

        XCTAssertEqual(vm.items.map(\.id), ["u"])
    }

    func testSendingRefreshesTheCopyKeptOnTheDevice() async {
        let fake = FakeAssistantService()
        let vm = makeVM(fake)
        await vm.loadInitial()
        await vm.send(text: "hello", photo: nil)

        // The real service saves every newest page it fetches.
        XCTAssertEqual(fake.historyRequests.filter { $0.before == nil }.count, 2)
    }

    func testLoadOlderPrependsAndKeepsAnchor() async {
        let fake = FakeAssistantService()
        fake.pages = [[row("m5", 500), row("m4", 400), row("m3", 300)],
                      [row("m2", 200), row("m1", 100)]]
        let vm = makeVM(fake)
        await vm.loadInitial()
        await vm.loadOlder()

        XCTAssertEqual(vm.items.map(\.id), ["m1", "m2", "m3", "m4", "m5"], "older page inserted before")
        XCTAssertEqual(vm.scrollAnchorId, "m3", "anchor stays on the message that was first before the load")
        XCTAssertEqual(fake.historyRequests.last?.before, Date(timeIntervalSince1970: 300), "pages by oldest createdAt")
        XCTAssertFalse(vm.hasMoreHistory, "short page means no more history")

        await vm.loadOlder()
        XCTAssertEqual(fake.historyRequests.count, 2, "no request once history is exhausted")
    }

    func testLoadOlderSkipsRowsAlreadyShown() async {
        let fake = FakeAssistantService()
        fake.pages = [[row("m4", 400), row("m3", 300), row("m2", 200)],
                      [row("m2", 200), row("m1", 100)]]
        let vm = makeVM(fake)
        await vm.loadInitial()
        await vm.loadOlder()
        XCTAssertEqual(vm.items.map(\.id), ["m1", "m2", "m3", "m4"])
    }

    func testHistoryLoggedRowBecomesLoggedEntryWithUndoState() async {
        let fake = FakeAssistantService()
        let loggedPayload = BackendAPI.ChatMessagePayload(type: "logged", noteIds: ["n1"], summary: "Logged 5 U.",
                                                          iob: 5, forecastMin: 5.8, userMessageId: "u1",
                                                          undone: nil, hypoEventId: nil)
        let userPayload = BackendAPI.ChatMessagePayload(type: nil, noteIds: nil, summary: nil, iob: nil,
                                                        forecastMin: nil, userMessageId: nil, undone: true,
                                                        hypoEventId: nil)
        fake.pages = [[row("a1", 200, role: "ASSISTANT", text: "Logged 5 U.", payload: loggedPayload),
                       row("u1", 100, text: "5u", payload: userPayload)]]
        let vm = makeVM(fake, pageSize: 50)
        await vm.loadInitial()
        XCTAssertEqual(vm.items.count, 2)
        guard case .logged(let entry) = vm.items[1].kind else { return XCTFail("expected logged row") }
        XCTAssertEqual(entry.undoMessageId, "u1")
        XCTAssertEqual(entry.forecastMin, 5.8)
        XCTAssertTrue(entry.undone)
    }

    // MARK: - Sending

    func testFollowUpWaitsForTheInjectionSiteStep() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [
            .logged(BackendAPI.AssistantLogged(noteIds: ["n1"], summary: "Logged 2 U.", iob: 2, forecastMin: 3.5,
                                               followUp: "ASK_PURPOSE")),
            .done(BackendAPI.AssistantDone(userMessageId: "u1", assistantMessageId: "a1", intent: "quick_log")),
        ]
        let vm = makeVM(fake)
        vm.onDoseLogged = { _ in }
        await vm.send(text: "2u", photoJPEG: nil)

        XCTAssertEqual(vm.heldFollowUpIds, [vm.items[1].id])
        vm.revealFollowUps()
        XCTAssertTrue(vm.heldFollowUpIds.isEmpty)
    }

    func testDoseQuestionClosesOnceAnsweredOrTheChatMovedOn() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [
            .logged(BackendAPI.AssistantLogged(noteIds: ["n1"], summary: "Logged 2 U.", iob: 2, forecastMin: nil,
                                               followUp: "ASK_PURPOSE")),
            .done(BackendAPI.AssistantDone(userMessageId: "u1", assistantMessageId: "a1", intent: "quick_log")),
        ]
        let vm = makeVM(fake)
        await vm.send(text: "2u", photoJPEG: nil)
        let loggedId = vm.items[1].id
        XCTAssertTrue(vm.followUpIsOpen(loggedId))

        vm.markFollowUpAnswered(loggedId)
        XCTAssertFalse(vm.followUpIsOpen(loggedId))

        let second = makeVM(fake)
        await second.send(text: "2u", photoJPEG: nil)
        let id = second.items[1].id
        await second.send(text: "2u", photoJPEG: nil)   // a later message: the first question is stale
        XCTAssertFalse(second.followUpIsOpen(id))
    }

    func testDoseFollowUpQuestion() {
        func question(_ followUp: String?, _ purpose: String?, undone: Bool = false) -> ChatLoggedEntry.Question? {
            ChatLoggedEntry(summary: "", forecastMin: nil, undoMessageId: nil, undone: undone,
                            followUp: followUp, purpose: purpose).question
        }
        XCTAssertEqual(question("ASK_PURPOSE", nil), .purpose)
        XCTAssertEqual(question("ASK_PURPOSE", "MEAL"), .meal)
        XCTAssertEqual(question("ASK_PURPOSE", "CORRECTION"), .correctionSaved)
        XCTAssertEqual(question("ASK_MEAL", nil), .meal)
        XCTAssertEqual(question("CORRECTION", nil), .correctionSaved)
        XCTAssertNil(question(nil, nil))
        XCTAssertNil(question("ASK_MEAL", nil, undone: true))
        let line = #"{"type":"logged","noteIds":["n1"],"summary":"Logged 3 U.","iob":3,"followUp":"ASK_PURPOSE"}"#
        guard case .logged(let logged)? = BackendAPI.decodeAssistantEvent(line: line) else { return XCTFail("expected logged") }
        XCTAssertEqual(logged.followUp, "ASK_PURPOSE")
    }

    func testQuickLogShowsLoggedRowAndUndoMarksItUndone() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [
            .logged(BackendAPI.AssistantLogged(noteIds: ["n1"], summary: "Logged 5 U + 50 g. IOB 5.3 U.", iob: 5.3, forecastMin: nil)),
            .done(BackendAPI.AssistantDone(userMessageId: "u1", assistantMessageId: "a1", intent: "quick_log")),
        ]
        var notesChanged = 0
        let vm = makeVM(fake)
        vm.onNotesChanged = { notesChanged += 1 }
        await vm.send(text: "5u 50g", photoJPEG: nil)

        XCTAssertEqual(fake.sent.first?.text, "5u 50g")
        XCTAssertEqual(fake.sent.first?.clientTime, "2026-10-30T12:00:00")
        XCTAssertEqual(fake.sent.first?.timezone, "Europe/Berlin")
        XCTAssertEqual(vm.items.count, 2)
        guard case .user(let text, _) = vm.items[0].kind else { return XCTFail("expected user bubble") }
        XCTAssertEqual(text, "5u 50g")
        guard case .logged(let entry) = vm.items[1].kind else { return XCTFail("expected logged row") }
        XCTAssertEqual(entry.undoMessageId, "u1")
        XCTAssertFalse(entry.undone)
        XCTAssertEqual(notesChanged, 1)
        XCTAssertFalse(vm.isSending)

        await vm.undo(itemId: vm.items[1].id)
        XCTAssertEqual(fake.undone, ["u1"])
        guard case .logged(let after) = vm.items[1].kind else { return XCTFail("expected logged row") }
        XCTAssertTrue(after.undone)
        XCTAssertEqual(notesChanged, 2)
    }

    func testQuestionTokensStreamIntoOneAssistantBubble() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.token("Your glucose "), .token("rose because"),
                               .done(BackendAPI.AssistantDone(userMessageId: "u1", assistantMessageId: "a1", intent: "question"))]
        let vm = makeVM(fake)
        await vm.send(text: "why high?", photoJPEG: nil)
        XCTAssertEqual(vm.items.count, 2)
        XCTAssertEqual(vm.items[1].kind, .assistant(text: "Your glucose rose because"))
        XCTAssertEqual(vm.lastMessageLine, "Your glucose rose because")
    }

    func testRejectedQuickLogRendersAsAssistantText() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.token("50 U looks too large to log."),
                               .done(BackendAPI.AssistantDone(userMessageId: "u1", assistantMessageId: "a1", intent: "quick_log_rejected"))]
        let vm = makeVM(fake)
        await vm.send(text: "50u", photoJPEG: nil)
        XCTAssertEqual(vm.items.last?.kind, .assistant(text: "50 U looks too large to log."))
    }

    func testUnknownEventsDoNotAddBubbles() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.citations([]), .token("ok"),
                               .done(BackendAPI.AssistantDone(userMessageId: nil, assistantMessageId: nil, intent: "question"))]
        let vm = makeVM(fake)
        await vm.send(text: "q", photoJPEG: nil)
        XCTAssertEqual(vm.items.count, 2)
        XCTAssertEqual(vm.items[1].kind, .assistant(text: "ok"))
    }

    private func citation(_ ref: Int) -> BackendAPI.AssistantCitation {
        BackendAPI.AssistantCitation(ref: ref, title: "T\(ref)", source: "ADA", year: 2024, url: URL(string: "https://a.org/\(ref)")!)
    }

    func testCitationsAttachUnderTheirReply() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.episodes([episode("e1")]), .citations([citation(1), citation(2)]), .token("Answer [1][2]."),
                               .done(BackendAPI.AssistantDone(userMessageId: "u1", assistantMessageId: "a1", intent: "question"))]
        let vm = makeVM(fake)
        await vm.send(text: "q1", photoJPEG: nil)
        fake.scriptedEvents = [.token("Second."), .done(BackendAPI.AssistantDone(userMessageId: "u2", assistantMessageId: "a2", intent: "question"))]
        await vm.send(text: "q2", photoJPEG: nil)
        // user, episodes, reply, chips, user, reply (the second reply has none)
        XCTAssertEqual(vm.items.count, 6)
        XCTAssertEqual(vm.items[2].kind, .assistant(text: "Answer [1][2]."))
        XCTAssertEqual(vm.items[3].kind, .citations([citation(1), citation(2)]))
        XCTAssertEqual(vm.items[5].kind, .assistant(text: "Second."))
        XCTAssertEqual(vm.lastMessageLine, "Second.")
    }

    func testDeletionReplacesThePeekWithTheDeletionRecord() async {
        let fake = FakeAssistantService()
        fake.pages = [[row("u1", 100, text: "2u")]]
        let vm = makeVM(fake, pageSize: 50)
        await vm.loadInitial()
        XCTAssertEqual(vm.lastMessageLine, "2u")

        let deletion = "Deleted note at 22:48: meal Correction, insulin 2 U."
        fake.pages = [[row("d1", 200, text: deletion, intent: "note_deleted"),
                       row("u1", 100, text: "2u")]]
        await vm.refreshLoggedUndoState()
        XCTAssertEqual(vm.lastMessageLine, deletion)
        XCTAssertEqual(vm.items.map(\.kind), [
            .user(text: "2u", hasPhoto: false),
            .noteDeleted(deletion)
        ])

        fake.pages = [[row("d1", 200, text: deletion, intent: "note_deleted"),
                       row("u1", 100, text: "2u")]]
        await vm.refreshLoggedUndoState()
        XCTAssertEqual(vm.items.filter {
            if case .noteDeleted = $0.kind { return true }
            return false
        }.count, 1)
    }

    func testLoggedAndDeletedNotesAreCaptions() throws {
        let json = #"""
        [{"id":"d1","createdAt":"2026-11-04T19:12:00Z","role":"USER","text":"Deleted note at 23:12: carbs 40 g.","intent":"note_deleted","hasPhoto":false,"noteIds":[],"payload":null},
         {"id":"l1","createdAt":"2026-11-04T19:10:00Z","role":"USER","text":"Logged note at 23:10: insulin 2 U.","intent":"note_logged","hasPhoto":false,"noteIds":[],"payload":null}]
        """#
        let rows = try GlucoseMonitorAPI.jsonDecoder().decode([BackendAPI.ChatMessageDTO].self, from: Data(json.utf8))
        let items = ChatViewModel.items(fromNewestFirst: rows)
        XCTAssertEqual(items.map(\.kind), [
            .noteLogged("Logged note at 23:10: insulin 2 U."),
            .noteDeleted("Deleted note at 23:12: carbs 40 g.")
        ])
    }

    func testDeletedNoteIsACaptionNotAUserBubble() throws {
        let json = #"""
        [{"id":"d1","createdAt":"2026-11-04T19:10:00Z","role":"USER","text":"Deleted note at 23:10: meal Raffaello, carbs 17.4 g.","intent":"note_deleted","hasPhoto":false,"noteIds":[],"payload":null}]
        """#
        let rows = try GlucoseMonitorAPI.jsonDecoder().decode([BackendAPI.ChatMessageDTO].self, from: Data(json.utf8))
        let items = ChatViewModel.items(fromNewestFirst: rows)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .noteDeleted("Deleted note at 23:10: meal Raffaello, carbs 17.4 g."))
    }

    func testHistoryPutsCitationsAfterTheStoredReply() throws {
        let json = #"""
        [{"id":"a1","createdAt":"2026-10-30T11:00:00Z","role":"ASSISTANT","text":"Answer [1].","intent":"question","hasPhoto":false,"noteIds":[],"payload":{"citations":[{"ref":1,"title":"T1","source":"ADA","year":2024,"url":"https://a.org/1"}]}},
         {"id":"u1","createdAt":"2026-10-30T10:59:00Z","role":"USER","text":"q","intent":"question","hasPhoto":false,"noteIds":[],"payload":null}]
        """#
        let rows = try GlucoseMonitorAPI.jsonDecoder().decode([BackendAPI.ChatMessageDTO].self, from: Data(json.utf8))
        let items = ChatViewModel.items(fromNewestFirst: rows)
        XCTAssertEqual(items.map(\.id), ["u1", "a1", "citations-a1"])
        XCTAssertEqual(items[2].kind, .citations([citation(1)]))
    }

    private func episode(_ id: String) -> BackendAPI.AssistantEpisode {
        let json = #"{"id":"\#(id)","kind":"MEAL","at":"2026-10-12T13:00","text":"soup","doseUnits":3.0,"peak":13.6}"#
        return try! JSONDecoder().decode(BackendAPI.AssistantEpisode.self, from: Data(json.utf8))
    }

    func testEpisodesAttachAboveTheReplyAndThinkingShowsUntilFirstToken() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.episodes([episode("e1"), episode("e2")]), .token("Because of the soup."),
                               .done(BackendAPI.AssistantDone(userMessageId: "u1", assistantMessageId: "a1", intent: "question"))]
        let vm = makeVM(fake)
        var thinking: [Bool] = []
        fake.afterEvent = { thinking.append(vm.items.last?.isThinking ?? false) }
        await vm.send(text: "why high after soup?", photoJPEG: nil)
        XCTAssertEqual(thinking, [true, false, false]) // still thinking after episodes, not after the token
        XCTAssertEqual(vm.items.count, 3)
        guard case .episodes(let list) = vm.items[1].kind else { return XCTFail("expected episodes row") }
        XCTAssertEqual(list.map(\.id), ["e1", "e2"])
        XCTAssertEqual(vm.items[2].kind, .assistant(text: "Because of the soup."))
        XCTAssertEqual(vm.lastMessageLine, "Because of the soup.")
    }

    private func historyRow(_ payloadJSON: String) throws -> BackendAPI.ChatMessageDTO {
        let json = #"{"id":"a1","createdAt":"2026-10-30T10:00:00Z","role":"ASSISTANT","text":"Answer","intent":"question","hasPhoto":false,"noteIds":[],"payload":"# + payloadJSON + "}"
        return try GlucoseMonitorAPI.jsonDecoder().decode(BackendAPI.ChatMessageDTO.self, from: Data(json.utf8))
    }

    func testHistoryQuestionReplyShowsEpisodesRowBeforeIt() throws {
        let r = try historyRow(#"{"type":"question","episodes":[{"id":"e1","kind":"MEAL","at":"2026-10-12T13:00","text":"soup"},{"id":"bad","kind":"SLEEP","at":"x"}]}"#)
        let items = ChatViewModel.items(fromNewestFirst: [r])
        XCTAssertEqual(items.count, 2)
        guard case .episodes(let list) = items[0].kind else { return XCTFail("expected episodes first") }
        XCTAssertEqual(list.map(\.id), ["e1"])
        XCTAssertEqual(items[1].kind, .assistant(text: "Answer"))
    }

    func testHistoryMalformedEpisodesStillShowTheReply() throws {
        for payload in [#"{"episodes":"oops"}"#, #"{"episodes":[{"nope":1}]}"#, #"{"episodes":[]}"#, #"{"type":"question"}"#] {
            let items = ChatViewModel.items(fromNewestFirst: [try historyRow(payload)])
            XCTAssertEqual(items.map(\.kind), [.assistant(text: "Answer")], payload)
        }
    }

    func testEmptyEpisodesAddNoRow() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.episodes([]), .token("ok")]
        let vm = makeVM(fake)
        await vm.send(text: "q", photoJPEG: nil)
        XCTAssertEqual(vm.items.count, 2)
    }

    func testEpisodeRowTextUsesUserUnit() {
        let e = episode("e1")
        XCTAssertEqual(EpisodeFormatting.row(e, unit: "mmol/L"), .init(text: "Oct 12 · soup · 3.0 U · peak 13.6", mark: false))
        XCTAssertEqual(EpisodeFormatting.row(e, unit: "mg/dL").text, "Oct 12 · soup · 3.0 U · peak 245")
        XCTAssertEqual(EpisodeFormatting.title([e]), "Similar meals")
    }

    func testErrorEventShowsErrorRow() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.error("Assistant reply failed")]
        let vm = makeVM(fake)
        await vm.send(text: "q", photoJPEG: nil)
        XCTAssertEqual(vm.items.last?.kind, .error("Assistant reply failed"))
        XCTAssertFalse(vm.isSending)
    }

    func testErrorAfterPartialReplyEndsSendingAndKeepsPartialText() async {
        // Backend contract: a failed question reply ends with `error` and no `done` after it.
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.token("Your glucose "), .token("rose"), .error("Assistant reply failed")]
        let vm = makeVM(fake)
        await vm.send(text: "why high?", photoJPEG: nil)
        XCTAssertFalse(vm.isSending)
        XCTAssertEqual(vm.items.count, 3)
        XCTAssertEqual(vm.items[1].kind, .assistant(text: "Your glucose rose"))
        XCTAssertEqual(vm.items[2].kind, .error("Assistant reply failed"))
    }

    func testHistoryQuestionFailedRowIsMutedAssistantBubble() async {
        let fake = FakeAssistantService()
        fake.pages = [[BackendAPI.ChatMessageDTO(id: "a1", createdAt: Date(timeIntervalSince1970: 200), role: "ASSISTANT",
                                                 text: "Your glucose rose", intent: "question_failed",
                                                 hasPhoto: false, noteIds: [], payload: nil)]]
        let vm = makeVM(fake, pageSize: 50)
        await vm.loadInitial()
        XCTAssertEqual(vm.items.first?.kind, .assistant(text: "Your glucose rose"))
        XCTAssertEqual(vm.items.first?.isFailed, true)
    }

    func testConnectionLostMidStreamEndsSendingKeepsPartialAndShowsErrorRow() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.token("Your glucose")]
        fake.sendError = URLError(.networkConnectionLost)
        let vm = makeVM(fake)
        await vm.send(text: "why high?", photoJPEG: nil)
        XCTAssertFalse(vm.isSending)
        XCTAssertEqual(vm.items.count, 3)
        XCTAssertEqual(vm.items[1].kind, .assistant(text: "Your glucose"))
        guard case .error = vm.items[2].kind else { return XCTFail("expected error row") }
    }

    func testTransportFailureShowsErrorRow() async {
        let fake = FakeAssistantService()
        fake.sendError = URLError(.badServerResponse)
        let vm = makeVM(fake)
        await vm.send(text: "q", photoJPEG: nil)
        guard case .error = vm.items.last?.kind else { return XCTFail("expected error row") }
    }

    func testBlankMessageWithoutPhotoIsNotSent() async {
        let fake = FakeAssistantService()
        let vm = makeVM(fake)
        await vm.send(text: "   ", photoJPEG: nil)
        XCTAssertTrue(fake.sent.isEmpty)
        XCTAssertTrue(vm.items.isEmpty)
    }

    func testPhotoOnlyMessageSendsNoText() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.token("Looks like soup.")]
        let vm = makeVM(fake)
        await vm.send(text: "", photoJPEG: Data([1, 2, 3]))
        XCTAssertNil(fake.sent.first?.text)
        XCTAssertEqual(fake.sent.first?.photo, Data([1, 2, 3]))
        guard case .user(_, let hasPhoto) = vm.items[0].kind else { return XCTFail("expected user bubble") }
        XCTAssertTrue(hasPhoto)
    }

    func testSecondAngleTravelsWithTheFirst() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.token("Looks like soup.")]
        let vm = makeVM(fake)
        await vm.send(text: "", photoJPEG: Data([1, 2, 3]), secondPhotoJPEG: Data([4]))
        XCTAssertEqual(fake.secondPhotos, [Data([4])])
    }

    func testPhotoOfADeletedMealNoteLeavesTheSentBubble() async {
        let fake = FakeAssistantService()
        fake.scriptedEvents = [.token("Pear, 22 g carbs."),
                               .done(.init(userMessageId: "srv-u1", assistantMessageId: "srv-a1", intent: nil))]
        let vm = makeVM(fake, pageSize: 50)
        await vm.loadInitial()
        // A real JPEG so the bubble keeps a local copy to show right away.
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).jpegData(withCompressionQuality: 0.5) { _ in }
        await vm.send(text: "", photoJPEG: jpeg)
        let localId = vm.items[0].id
        XCTAssertNotNil(vm.sentPhotos[localId])

        // Still stored: nothing changes.
        fake.pages = [[BackendAPI.ChatMessageDTO(id: "srv-u1", createdAt: fixedNow, role: "USER", text: "",
                                                 intent: nil, hasPhoto: true, noteIds: [], payload: nil)]]
        await vm.refreshLoggedUndoState()
        XCTAssertEqual(vm.items[0].kind, .user(text: "", hasPhoto: true))

        // The meal note was deleted, and its photo with it: the server message has no photo any more.
        fake.pages = [[BackendAPI.ChatMessageDTO(id: "srv-u1", createdAt: fixedNow, role: "USER", text: "",
                                                 intent: nil, hasPhoto: false, noteIds: [], payload: nil)]]
        await vm.refreshLoggedUndoState()
        XCTAssertEqual(vm.items[0].kind, .user(text: "", hasPhoto: false))
        XCTAssertNil(vm.sentPhotos[localId])
        // Photo-only, so the bubble has nothing left: no empty row.
        XCTAssertFalse(vm.bubbles.contains { $0.id == localId })
        XCTAssertTrue(vm.bubbles.contains { $0.kind == .assistant(text: "Pear, 22 g carbs.") })
    }

    func testMessageWithTextKeepsItsBubbleWhenThePhotoIsDeleted() async {
        let fake = FakeAssistantService()
        fake.pages = [[BackendAPI.ChatMessageDTO(id: "u1", createdAt: fixedNow, role: "USER", text: "pear",
                                                 intent: nil, hasPhoto: false, noteIds: [], payload: nil)]]
        let vm = makeVM(fake, pageSize: 50)
        await vm.loadInitial()
        XCTAssertEqual(vm.bubbles.map(\.kind), [.user(text: "pear", hasPhoto: false)])
    }

    // MARK: - Glycemic prompt

    private func promptEvent() -> BackendAPI.GlycemicEvent {
        BackendAPI.GlycemicEvent(id: "g1", category: "UNLOGGED_FOOD", detectorCategory: "UNLOGGED_FOOD", userLabel: nil,
                                 displayLabel: "Unexplained rise", direction: "RISE", phase: "PROVISIONAL", state: "OPEN",
                                 onsetAt: fixedNow.addingTimeInterval(-3000), windowStart: fixedNow.addingTimeInterval(-3000),
                                 windowEnd: fixedNow, resolvesAt: nil, confidence: nil, suppressed: false,
                                 linkedEventId: nil, meanResidualMmol: 3.2, promptOptions: ["UNLOGGED_FOOD", "STRESS"])
    }

    func testPendingGlycemicPromptRenderedAsBubble() async {
        let fake = FakeAssistantService()
        fake.pages = [[row("m1", 100)]]
        let vm = makeVM(fake)
        await vm.loadInitial()
        var answered: [(String, String?, Double?, Double?)] = []
        vm.onAnswerPrompt = { event, category, carbs, insulin in
            answered.append((event.id, category, carbs, insulin)); return true
        }

        vm.setPendingPrompt(promptEvent(), displayUnit: "mg/dL")

        // Pinned as the last bubble, in the user's unit, and shown in the peek line.
        guard case .glycemicPrompt(let event, let text) = vm.bubbles.last?.kind else { return XCTFail("expected prompt bubble") }
        XCTAssertEqual(event.id, "g1")
        XCTAssertTrue(text.contains("58 mg/dL"), text)
        XCTAssertEqual(vm.lastMessageLine, text)

        // A new user message does not push the prompt out of last place.
        await vm.send(text: "hi", photoJPEG: nil)
        guard case .glycemicPrompt = vm.bubbles.last?.kind else { return XCTFail("prompt must stay last") }

        await vm.answerPrompt(category: "UNLOGGED_FOOD", carbs: 30, insulin: nil)
        XCTAssertEqual(answered.count, 1)
        XCTAssertEqual(answered.first?.0, "g1")
        XCTAssertEqual(answered.first?.1, "UNLOGGED_FOOD")
        XCTAssertEqual(answered.first?.2, 30)
        XCTAssertNil(answered.first?.3)
        XCTAssertNil(vm.pendingPrompt)
        // Client-side confirmation bubble, nothing posted to the assistant.
        guard case .assistant(let confirmation) = vm.bubbles.last?.kind else { return XCTFail("expected confirmation") }
        XCTAssertTrue(confirmation.contains("I ate"), confirmation)
        XCTAssertEqual(fake.sent.count, 1)
    }

    func testFailedPromptAnswerKeepsPrompt() async {
        let vm = makeVM(FakeAssistantService())
        vm.onAnswerPrompt = { _, _, _, _ in false }
        vm.setPendingPrompt(promptEvent(), displayUnit: "mmol/L")
        await vm.answerPrompt(category: "STRESS", carbs: nil, insulin: nil)
        XCTAssertNotNil(vm.pendingPrompt)
        XCTAssertTrue(vm.items.isEmpty)
    }

    // MARK: - Units

    func testGlucoseShownInMgdlWhenUnitIsMgdl() {
        XCTAssertEqual(ChatFormatting.glucose(mmol: 7.9, unit: "mg/dL"), "142")
        XCTAssertEqual(ChatFormatting.glucose(mmol: 7.9, unit: "mmol/L"), "7.9")
    }

    func testLoggedSummaryDropsTheForecastClause() {
        XCTAssertEqual(ChatFormatting.withoutForecast("Logged 3 U. IOB 5 U, lowest 7 in the next 4 h."),
                       "Logged 3 U. IOB 5 U.")
        XCTAssertEqual(ChatFormatting.withoutForecast("Logged 6 U + 48 g. IOB 6 U, lowest 5.8 in the next 4 h."),
                       "Logged 6 U + 48 g. IOB 6 U.")
        XCTAssertEqual(ChatFormatting.withoutForecast("Записано 5 ед. IOB 5 ед, минимум 5.8 в ближайшие 4 ч."),
                       "Записано 5 ед. IOB 5 ед.")
        XCTAssertEqual(ChatFormatting.withoutForecast("Logged 5 U. IOB 5 U."), "Logged 5 U. IOB 5 U.")
    }

    func testLoggedSummaryForecastMinConvertedToMgdl() {
        let en = "Logged 5 U + 50 g. IOB 5.3 U, lowest 5.8 in the next 4 h."
        XCTAssertEqual(ChatFormatting.loggedSummary(en, forecastMin: 5.8, unit: "mg/dL"),
                       "Logged 5 U + 50 g. IOB 5.3 U, lowest 105 in the next 4 h.")
        XCTAssertEqual(ChatFormatting.loggedSummary(en, forecastMin: 5.8, unit: "mmol/L"), en)
        let ru = "Записано 5 ЕД. IOB 5 ЕД, минимум 6 в ближайшие 4 ч."
        XCTAssertEqual(ChatFormatting.loggedSummary(ru, forecastMin: 6.0, unit: "mg/dL"),
                       "Записано 5 ЕД. IOB 5 ЕД, минимум 108 в ближайшие 4 ч.")
        XCTAssertEqual(ChatFormatting.loggedSummary("Logged 5 U. IOB 5 U.", forecastMin: nil, unit: "mg/dL"),
                       "Logged 5 U. IOB 5 U.")
    }

    func testHeaderIobCobLine() {
        XCTAssertEqual(ChatFormatting.iobCob(iob: 4.12, cob: 32.4), "IOB 4.1 U · COB 32 g")
        XCTAssertEqual(ChatFormatting.iobCob(iob: nil, cob: nil), "IOB -- · COB --")
    }

    func testInsulinCurveMatchesTheServer() {
        // Server values for 4 U on a 4 h / 55 min curve (InsulinCalculatorService.iobOpenApsExponential).
        XCTAssertEqual(InsulinCurve.remaining(units: 4, minutesAgo: 0, diaHours: 4, peakMinutes: 55), 4, accuracy: 0.001)
        XCTAssertEqual(InsulinCurve.remaining(units: 4, minutesAgo: 30, diaHours: 4, peakMinutes: 55), 3.5053, accuracy: 0.001)
        XCTAssertEqual(InsulinCurve.remaining(units: 4, minutesAgo: 120, diaHours: 4, peakMinutes: 55), 0.9574, accuracy: 0.001)
        XCTAssertEqual(InsulinCurve.remaining(units: 4, minutesAgo: 240, diaHours: 4, peakMinutes: 55), 0)
    }

    func testBannerFromTheOldStatusStrings() {
        XCTAssertEqual(Banner.fromStatus("OK: insulin preferences saved.")?.kind, .success)
        XCTAssertEqual(Banner.fromStatus("OK: insulin preferences saved.")?.text, "Insulin preferences saved.")
        XCTAssertEqual(Banner.fromStatus("Error: bad server address")?.kind, .error)
        XCTAssertEqual(Banner.fromStatus("Error: bad server address")?.text, "Bad server address")
        XCTAssertEqual(Banner.fromStatus("The Internet connection appears to be offline.")?.kind, .error)
        XCTAssertNil(Banner.fromStatus("  "))
    }
}
