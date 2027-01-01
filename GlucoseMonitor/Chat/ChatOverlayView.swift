import SwiftUI

/// Full-screen Chat tab: glucose header, transcript, and composer. Always open (no peek / collapse).
struct ChatOverlayView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = ChatViewModel()
    /// After a meal is logged from a plan card: parent switches to the dashboard and scrolls up.
    var onMealLogged: (() -> Void)? = nil
    /// Bumped by the tab container when Chat is opened, to scroll to the latest message.
    var scrollToBottomTick: Int = 0
    /// Set by the Dashboard's quick note bar: focus the field or start a photo once Chat is open.
    var composeRequest: ChatComposeRequest? = nil

    @State private var draft = ""
    @State private var photo: UIImage?
    /// The same meal from another angle; optional, and only used to judge the portion.
    @State private var secondPhoto: UIImage?
    @State private var capturingSecond = false
    @State private var showFoodCamera = false
    @State private var showFoodLibrary = false
    @State private var pagingEnabled = false
    @State private var showTwin = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                messageList
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Messages scroll underneath the input (and the tab bar below it).
                    .safeAreaInset(edge: .bottom, spacing: 0) { inputArea }
            }
            .reservesTabBarSpace()
            .background(DashboardTheme.background.ignoresSafeArea())
            .navigationBarHidden(true)
        }
        .task {
            model.onNotesChanged = { [weak appState] in
                Task { await appState?.refreshAfterChatNotesChanged() }
            }
            model.onDoseLogged = { [weak appState] noteIds in
                Task { await appState?.refreshAfterChatNotesChanged(askSiteFor: noteIds) }
            }
            model.onMealLogged = { onMealLogged?() }
            model.onAnswerPrompt = { [weak appState] event, category, carbs, insulin in
                await appState?.answerGlycemicEvent(event, category: category, carbs: carbs, insulin: insulin) ?? false
            }
            model.onDismissPrompt = { [weak appState] event in
                await appState?.dismissGlycemicEvent(event) ?? false
            }
            model.onSnoozePrompt = { [weak appState] in appState?.snoozeGlycemicPrompt() }
            syncPrompt()
            await model.loadInitial()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task {
                await model.reloadIfNeeded()
                await model.loadHitRate()
            }
        }
        .onChange(of: scrollToBottomTick) { _ in Task { await model.reloadIfNeeded() } }
        .onChange(of: composeRequest) { request in
            guard let request else { return }
            // Wait for the page swipe to finish: focus or a sheet asked for mid-animation is dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                switch request.kind {
                case .write: inputFocused = true
                case .photo: pickFoodPhoto(second: false)
                case .camera: openFoodCamera()
                }
            }
        }
        .sheet(isPresented: $showTwin) {
            NavigationStack { TwinCoefficientsView(hitRate: model.hitRate) }
                .environmentObject(appState)
        }
        .onChange(of: appState.siteStepDoneTick) { _ in model.revealFollowUps() }
        .onChange(of: appState.visibleGlycemicPrompt) { _ in syncPrompt() }
        .onChange(of: appState.notes.map(\.id)) { _ in Task { await model.refreshLoggedUndoState() } }
        .onChange(of: appState.preferredGlucoseUnit) { _ in syncPrompt() }
        .fullScreenCover(isPresented: $showFoodCamera) {
            CameraPickerView(isPresented: $showFoodCamera, sourceType: .camera, hint: angleHint, onCapture: captured)
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showFoodLibrary) {
            CameraPickerView(isPresented: $showFoodLibrary, sourceType: .photoLibrary, onCapture: captured)
            .ignoresSafeArea()
        }
    }

    private func mealPlanActions(_ card: MealPlanCard) -> MealPlanActions {
        let id = card.messageId
        return MealPlanActions(
            isBusy: model.busyPlanIds.contains(id),
            isReplaced: MealPlanRules.isReplaced(card, newestPlanId: model.newestPlanId),
            onTook: { dose, pause in Task { await model.tookPlan(messageId: id, doseUnits: dose, pauseMinutes: pause) } },
            onEat: { macros, ateAt in Task { await model.eatPlan(messageId: id, macros: macros, ateAt: ateAt) } },
            onSkip: { Task { await model.skipPlan(messageId: id) } },
            onReplan: { items in Task { await model.replan(items: items) } },
            onPortion: { grams in Task { await model.setPortion(messageId: id, grams: grams) } },
            bannerState: model.bannerState(id),
            onChooseDose: { units in Task { await model.chooseBannerDose(messageId: id, units: units) } },
            onConfirmRed: { model.confirmBannerRed(messageId: id) },
            onBannerBack: { model.resetBanner(messageId: id) },
            onPreviewDose: { units in await model.previewDose(messageId: id, units: units) },
            activeInsulinUnits: appState.displayedIOB)
    }

    private func proposalActions(_ card: EventProposalCard) -> EventProposalActions {
        let id = card.messageId
        return EventProposalActions(
            isBusy: model.busyProposalIds.contains(id),
            onConfirm: { Task { await model.confirmProposal(messageId: id) } },
            onDismiss: { model.dismissProposal(messageId: id) })
    }

    private func sickActions(_ card: SickModeChatCard) -> SickModeChatActions {
        let id = card.messageId
        return SickModeChatActions(
            isBusy: model.busySickIds.contains(id),
            onTurnOn: { severity, since in
                Task {
                    await model.runSickCommand(messageId: id) {
                        guard let status = await appState.startSickMode(severity, since: since), status.active else { return nil }
                        return SickModeChatCard.doneOnText(status.severity ?? severity)
                    }
                }
            },
            onEnd: {
                Task {
                    await model.runSickCommand(messageId: id) {
                        guard let status = await appState.endSickMode(reason: "USER"), !status.active else { return nil }
                        return SickModeChatCard.doneEndedText
                    }
                }
            })
    }

    private func removalActions(_ card: NoteRemovalCard) -> NoteRemovalActions {
        let id = card.messageId
        return NoteRemovalActions(
            isBusy: model.busyRemovalIds.contains(id),
            onRemove: { Task { await model.confirmRemoval(messageId: id) } },
            onKeep: { model.keepRemoval(messageId: id) })
    }

    private func syncPrompt() {
        model.setPendingPrompt(appState.visibleGlycemicPrompt, displayUnit: appState.preferredGlucoseUnit)
    }

    private var promptActions: GlycemicPromptActions {
        GlycemicPromptActions(
            isBusy: appState.isAnsweringGlycemicPrompt,
            onAnswer: { category, carbs, insulin in
                Task { await model.answerPrompt(category: category, carbs: carbs, insulin: insulin) }
            },
            onNotSure: { model.snoozePrompt() },
            onNothing: { Task { await model.dismissPrompt() } })
    }

    // MARK: Header

    private var header: some View {
        let unit = appState.preferredGlucoseUnit
        let reading = appState.currentGlucoseMmolForAPI().map { ChatFormatting.glucose(mmol: $0, unit: unit) } ?? "--"
        let arrow = appState.currentReading?.trendArrow.flatMap { $0.isEmpty || $0 == "?" ? nil : $0 } ?? ""
        let mmol = appState.currentGlucoseMmolForAPI()
        let dot: Color = mmol.map { $0 < 4 ? .red : $0 > 10 ? .orange : DashboardTheme.good } ?? .secondary
        return VStack(spacing: 3) {
            Text("AI Assistant")
                .font(.headline)
            HStack(spacing: 6) {
                Circle().fill(dot).frame(width: 9, height: 9)
                Text(mmol == nil ? reading : "\(reading) \(ChatFormatting.unitLabel(unit))")
                    .fontWeight(.semibold)
                    .foregroundStyle(dot)
                    .monospacedDigit()
                if !arrow.isEmpty {
                    Text([arrow, DashboardTheme.trendWord(arrow)].compactMap { $0 }.joined(separator: " "))
                        .foregroundStyle(.secondary)
                }
                Text("|").foregroundStyle(.secondary.opacity(0.5))
                Text(ChatFormatting.iobCob(iob: appState.displayedIOB, cob: appState.calculations?.activeCarbsOnBoard))
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) { hitRatePill }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var hitRatePill: some View {
        // The pill states forecast accuracy, so it goes with the forecast.
        if !appState.forecastHiddenAsUnreliable, let label = model.hitRateLabel {
            Button { showTwin = true } label: {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.blue.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.blue)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.hitRateAccessibilityLabel ?? label)
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if model.historyLoaded && model.hasMoreHistory {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .onAppear {
                                guard pagingEnabled else { return }
                                Task { await model.loadOlder() }
                            }
                    }
                    let bubbles = model.bubbles
                    ForEach(Array(bubbles.enumerated()), id: \.element.id) { index, item in
                        if index == 0 || !Calendar.current.isDate(item.createdAt, inSameDayAs: bubbles[index - 1].createdAt) {
                            ChatDaySeparator(date: item.createdAt)
                        }
                        ChatMessageRow(item: item, displayUnit: appState.preferredGlucoseUnit,
                                       onUndo: { Task { await model.undo(itemId: item.id) } },
                                       prompt: promptActions,
                                       mealPlan: mealPlanActions,
                                       proposal: proposalActions,
                                       followUp: model.heldFollowUpIds.contains(item.id) || !model.followUpIsOpen(item.id) ? nil : DoseFollowUpActions(
                                           isBusy: model.busyPurposeIds.contains(item.id),
                                           onPurpose: { p in Task { await model.setDosePurpose(itemId: item.id, purpose: p) } },
                                           onTakePhoto: { model.markFollowUpAnswered(item.id); pickFoodPhoto(second: false) },
                                           onWrite: { model.markFollowUpAnswered(item.id); inputFocused = true }),
                                       removal: removalActions,
                                       sickMode: sickActions,
                                       sentPhoto: model.sentPhotos[item.id])
                        .id(item.id)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomId)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                scrollToBottom(proxy)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { pagingEnabled = true }
            }
            .onDisappear { pagingEnabled = false }
            .onChange(of: model.scrollAnchorId) { anchor in
                if let anchor { proxy.scrollTo(anchor, anchor: .top) }
            }
            .onChange(of: model.bubbles.last?.id) { _ in scrollToBottom(proxy) }
            .onChange(of: model.lastMessageLine) { _ in scrollToBottom(proxy) }
            .onChange(of: model.isSending) { _ in scrollToBottom(proxy) }
            .onChange(of: model.heldFollowUpIds) { _ in scrollToBottom(proxy) }
            .onChange(of: scrollToBottomTick) { _ in
                // Tab opened: jump to the latest message without a vertical scroll animation.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
            }
            // Keep the latest message just above the input as the keyboard opens and closes; the
            // keyboard changes the list's height but not its scroll position.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                scrollToBottomAfterKeyboardChange(proxy)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                scrollToBottomAfterKeyboardChange(proxy)
            }
        }
    }

    private static let bottomId = "chat-bottom"

    /// Waits a moment for the list to pick up the keyboard's new safe area, then scrolls.
    private func scrollToBottomAfterKeyboardChange(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(Self.bottomId, anchor: .bottom)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(Self.bottomId, anchor: .bottom)
            }
        }
    }

    // MARK: Input

    private var canSend: Bool {
        !model.isSending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photo != nil)
    }

    /// One compact rounded bar: "+" for a photo (camera or library), the field, a direct camera button
    /// while nothing is typed, and the round send button. Text alone or a photo (with text) both work.
    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            photoPreview
            CompactNoteBar(disabled: model.isSending,
                           onAddPhoto: { pickFoodPhoto(second: false) },
                           onCamera: cameraShortcut,
                           onSend: send,
                           canSend: canSend) {
                draftField
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(DashboardTheme.background)
    }

    @ViewBuilder
    private var photoPreview: some View {
        if let photo {
            HStack(spacing: 12) {
                thumbnail(photo, removeLabel: "Remove photo") {
                    self.photo = secondPhoto
                    secondPhoto = nil
                }
                if let secondPhoto {
                    thumbnail(secondPhoto, removeLabel: "Remove second photo") { self.secondPhoto = nil }
                } else {
                    Button { pickFoodPhoto(second: true) } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "plus")
                            Text("Side view").font(.caption2)
                        }
                        .frame(width: 56, height: 56)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSending)
                    .accessibilityLabel("Add a side view of the same meal")
                }
            }
        }
    }

    private func thumbnail(_ image: UIImage, removeLabel: String, remove: @escaping () -> Void) -> some View {
        ZStack(alignment: .topTrailing) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .offset(x: 6, y: -6)
            .accessibilityLabel(removeLabel)
        }
    }

    private var draftField: some View {
        TextField("New note", text: $draft, axis: .vertical)
            .lineLimit(1...4)
            .focused($inputFocused)
            .keyboardHideAccessory()
    }

    private var angleHint: String {
        capturingSecond ? "Now shoot from the side" : "Shoot from the top"
    }

    private func captured(_ image: UIImage) {
        if capturingSecond { secondPhoto = image } else { photo = image }
    }

    private func pickFoodPhoto(second: Bool) {
        capturingSecond = second
        FoodSourcePicker.present(
            hint: angleHint,
            onCamera: { FoodCameraAuth.requestAndRun { showFoodCamera = true } },
            onLibrary: { showFoodLibrary = true })
    }

    /// The direct camera button shows only while nothing is typed or attached, like a mic next to an empty field.
    private var cameraShortcut: (() -> Void)? {
        guard draft.isEmpty, photo == nil else { return nil }
        return { openFoodCamera() }
    }

    /// Straight to the camera, skipping the camera-or-library choice.
    private func openFoodCamera() {
        capturingSecond = false
        FoodCameraAuth.requestAndRun { showFoodCamera = true }
    }

    private func send() {
        guard canSend else { return }
        let text = draft
        let image = photo
        let side = secondPhoto
        draft = ""
        photo = nil
        secondPhoto = nil
        inputFocused = false
        Task { await model.send(text: text, photo: image, secondPhoto: side) }
    }
}

/// What the Dashboard's quick note bar asked Chat to do when it opens. A new id each tap, so the same
/// kind twice in a row still fires.
struct ChatComposeRequest: Equatable {
    enum Kind { case write, photo, camera }
    let kind: Kind
    let id = UUID()
}

/// Compact note entry in one rounded bar: "+" (photo from camera or library) on the left, the field in
/// the middle, round buttons on the right. The chat composer and the Dashboard shortcut both use it.
struct CompactNoteBar<Field: View>: View {
    var disabled = false
    let onAddPhoto: () -> Void
    /// Direct camera button; hidden when nil.
    var onCamera: (() -> Void)? = nil
    /// Round send button; hidden when nil.
    var onSend: (() -> Void)? = nil
    var canSend = false
    @ViewBuilder let field: () -> Field

    private static let buttonSize: CGFloat = 40

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)
        HStack(alignment: .bottom, spacing: 2) {
            Button(action: onAddPhoto) {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(.primary)
                    .frame(width: Self.buttonSize, height: Self.buttonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel("Add a photo")
            field()
                .frame(maxWidth: .infinity, minHeight: Self.buttonSize, alignment: .leading)
                .padding(.horizontal, 4)
            if let onCamera {
                Button(action: onCamera) {
                    Image(systemName: "camera")
                        .font(.system(size: 19))
                        .foregroundStyle(.secondary)
                        .frame(width: Self.buttonSize, height: Self.buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
                .accessibilityLabel("Take a photo of food")
            }
            if let onSend {
                Button(action: onSend) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(canSend ? Color(UIColor.systemBackground) : Color.secondary)
                        .frame(width: Self.buttonSize, height: Self.buttonSize)
                        .background(canSend ? Color.primary : Color.secondary.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(5)
        .background(DashboardTheme.bubble, in: shape)
        .overlay(shape.stroke(DashboardTheme.border))
    }
}
