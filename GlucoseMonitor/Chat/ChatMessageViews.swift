import SwiftUI

/// One chat row: user bubble (right), assistant bubble (left), quick-log row with Undo, or error note.
struct ChatMessageRow: View {
    let item: ChatItem
    let displayUnit: String
    let onUndo: () -> Void
    var prompt: GlycemicPromptActions?
    /// Actions for a meal plan card row.
    var mealPlan: ((MealPlanCard) -> MealPlanActions)?
    /// Actions for an event proposal row (Confirm / No).
    var proposal: ((EventProposalCard) -> EventProposalActions)?
    /// Actions under a units-only log.
    var followUp: DoseFollowUpActions? = nil
    /// Actions for a removal proposal row (Remove / Keep).
    var removal: ((NoteRemovalCard) -> NoteRemovalActions)?
    /// Actions for a sick mode card row (Turn on / End sick mode).
    var sickMode: ((SickModeChatCard) -> SickModeChatActions)?
    /// The photo itself when it was sent from this device in this session; otherwise a "Photo" label.
    var sentPhoto: UIImage? = nil
    @State private var showFullPhoto = false

    /// Backend proxy for a stored chat photo; nil for a bubble not yet saved on the server ("local-" id).
    static func photoURL(_ itemId: String) -> String? {
        itemId.hasPrefix("local-") ? nil : "/api/assistant/messages/\(itemId)/photo"
    }

    var body: some View {
        switch item.kind {
        case .user(let text, let hasPhoto):
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 4) {
                    // The photo stands on its own, without the blue bubble around it.
                    if hasPhoto, let sentPhoto {
                        Button { showFullPhoto = true } label: {
                            Image(uiImage: sentPhoto)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 160, height: 120)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Sent photo")
                    } else if hasPhoto, let url = Self.photoURL(item.id) {
                        Button { showFullPhoto = true } label: {
                            NotePhotoThumbnail(urlString: url, width: 160, height: 120)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Sent photo")
                    }
                    let photoLabel = hasPhoto && sentPhoto == nil && Self.photoURL(item.id) == nil
                    if !text.isEmpty || photoLabel {
                        VStack(alignment: .trailing, spacing: 4) {
                            if photoLabel {
                                Label("Photo", systemImage: "photo")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                            if !text.isEmpty { Text(text) }
                            Text(ChatFormatting.clock(item.createdAt))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(DashboardTheme.userBubble, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }
            .fullScreenCover(isPresented: $showFullPhoto) {
                FullScreenPhotoView(image: sentPhoto, urlString: Self.photoURL(item.id))
            }
        case .assistant(let text):
            HStack {
                Group {
                    if text.isEmpty {
                        TypingDots()
                    } else {
                        Text(text).textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(item.isFailed ? .secondary : .primary)
                .background(DashboardTheme.bubble, in: RoundedRectangle(cornerRadius: 16))
                Spacer(minLength: 48)
            }
        case .logged(let entry):
            VStack(spacing: 6) {
                LoggedRow(entry: entry, displayUnit: displayUnit, onUndo: onUndo)
                if let question = entry.question, let followUp {
                    DoseFollowUpRow(question: question, actions: followUp)
                }
            }
        case .glycemicPrompt(let event, let text):
            if let prompt {
                GlycemicPromptBubble(event: event, text: text, actions: prompt)
            }
        case .mealPlan(let card):
            if let mealPlan {
                MealPlanCardView(card: card, unit: displayUnit, actions: mealPlan(card))
            }
        case .episodes(let episodes):
            EpisodeCardView(episodes: episodes, unit: displayUnit)
        case .citations(let citations):
            CitationChipsView(citations: citations)
        case .eventProposal(let card):
            if let proposal {
                EventProposalBubble(card: card, actions: proposal(card))
            }
        case .noteLogged(let text), .noteDeleted(let text):
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .sickMode(let card):
            if let sickMode {
                SickModeChatCardView(card: card, actions: sickMode(card))
            }
        case .noteRemoval(let card):
            if let removal {
                NoteRemovalBubble(card: card, actions: removal(card))
            }
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What the pinned glycemic question can do; wired to AppState by the overlay.
struct GlycemicPromptActions {
    let isBusy: Bool
    let onAnswer: (_ category: String, _ carbs: Double?, _ insulin: Double?) -> Void
    let onNotSure: () -> Void
    let onNothing: () -> Void
}

/// The glycemic event engine's question as an assistant bubble, with the same one-tap answers the
/// dashboard card had (reuses `GlycemicAnswerButtons`).
struct GlycemicPromptBubble: View {
    let event: BackendAPI.GlycemicEvent
    let text: String
    let actions: GlycemicPromptActions

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 8) {
                Label(event.displayLabel, systemImage: event.isRise ? "arrow.up.right" : "arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(GlycemicEventStyle.color(for: event))
                Text(text).textSelection(.enabled)
                GlycemicAnswerButtons(options: event.promptOptions, isBusy: actions.isBusy, onAnswer: actions.onAnswer)
                HStack {
                    Button("Not sure", action: actions.onNotSure)
                    Button("Nothing", action: actions.onNothing)
                }
                .buttonStyle(.cardOutline)
                .controlSize(.small)
                .disabled(actions.isBusy)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(DashboardTheme.bubble, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(GlycemicEventStyle.color(for: event).opacity(0.4)))
            Spacer(minLength: 24)
        }
    }
}

/// "✓ Logged 6 U + 48 g · IOB …" with an Undo button; struck through once undone.
struct LoggedRow: View {
    let entry: ChatLoggedEntry
    let displayUnit: String
    let onUndo: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: entry.undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill")
                .foregroundStyle(entry.undone ? Color.secondary : DashboardTheme.good)
            Text(ChatFormatting.loggedSummary(entry.summary, forecastMin: entry.forecastMin, unit: displayUnit))
                .font(.subheadline)
                .strikethrough(entry.undone)
                .foregroundStyle(entry.undone ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if entry.undone {
                Text("Undone").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Undo", action: onUndo)
                    .buttonStyle(.cardOutline)
                    .controlSize(.small)
                    .disabled(entry.undoMessageId == nil)
            }
        }
        .padding(12)
        .background(DashboardTheme.bubble, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(DashboardTheme.border, lineWidth: 1.5))
    }
}

struct DoseFollowUpActions {
    let isBusy: Bool
    let onPurpose: (String) -> Void
    let onTakePhoto: () -> Void
    let onWrite: () -> Void
}

/// "Meal or correction?" and "photo or text?" under a units-only log.
struct DoseFollowUpRow: View {
    let question: ChatLoggedEntry.Question
    let actions: DoseFollowUpActions

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                switch question {
                case .purpose:
                    buttons("Pre-bolus", { actions.onPurpose("MEAL") },
                            "Correction", { actions.onPurpose("CORRECTION") })
                case .meal:
                    buttons("Take photo", actions.onTakePhoto, "Write", actions.onWrite, leads: true)
                case .correctionSaved:
                    EmptyView()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(DashboardTheme.bubble, in: RoundedRectangle(cornerRadius: 16))
            Spacer(minLength: 48)
        }
    }

    private var text: String {
        switch question {
        case .purpose: return "I can't forecast this dose right now. Is it a pre-bolus or a correction?"
        case .meal: return "Saved as a pre-bolus. Take a photo or write what you're going to eat."
        case .correctionSaved: return "Saved as a correction."
        }
    }

    private func buttons(_ first: String, _ onFirst: @escaping () -> Void,
                         _ second: String, _ onSecond: @escaping () -> Void,
                         leads: Bool = false) -> some View {
        // `leads` fills the first button; a real either/or (pre-bolus or correction) stays even.
        HStack(spacing: 8) {
            Button(first, action: onFirst).buttonStyle(CardButtonStyle(isPrimary: leads, expands: true))
            Button(second, action: onSecond).buttonStyle(CardButtonStyle(expands: true))
        }
        .disabled(actions.isBusy)
    }
}

/// "Today" / "Yesterday" / date label between days.
struct ChatDaySeparator: View {
    let date: Date

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }

    private var label: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Placeholder shown while the first reply token is on its way.
struct TypingDots: View {
    @State private var phase = 0
    private let timer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .frame(width: 6, height: 6)
                        .opacity(phase == i ? 1 : 0.3)
                }
            }
            Text("Thinking…").font(.footnote)
        }
        .foregroundStyle(.secondary)
        .onReceive(timer) { _ in phase = (phase + 1) % 3 }
        .accessibilityLabel("Assistant is replying")
    }
}

/// A chat or note photo shown full screen; tap anywhere or the close button to dismiss.
struct FullScreenPhotoView: View {
    var image: UIImage?
    var urlString: String?
    @State private var loaded: UIImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let img = image ?? loaded {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .white.opacity(0.3))
            }
            .padding()
            .accessibilityLabel("Close photo")
        }
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
        .task {
            guard image == nil, let urlString else { return }
            loaded = await NotePhotoCache.shared.image(for: urlString, maxPixel: 2400)
        }
    }
}
