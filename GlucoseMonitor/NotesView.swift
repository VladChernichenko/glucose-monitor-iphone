import SwiftUI

// MARK: - Meal type defaults

/// Note types and the rules that pre-select one from the entry itself.
enum MealTypeDefaults {
    static let categories = ["Breakfast", "Lunch", "Dinner", "Pre-bolus", "Correction", "Other"]

    /// At or above this glucose an insulin-only entry is a correction, not a pre-bolus.
    static let correctionGlucoseThresholdMmol = 10.0

    /// Meal windows: Breakfast 05:00-11:00, Lunch 11:00-16:00, Dinner 16:00-05:00.
    /// Dinner covers the night so every carb entry lands on a named meal.
    static func byTime(_ date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<11:  return "Breakfast"
        case 11..<16: return "Lunch"
        default:      return "Dinner"
        }
    }

    /// Insulin with no carbs is a pre-bolus below the correction threshold and a
    /// correction at or above it; anything else falls back to the time window.
    static func suggested(carbs: Double, insulin: Double,
                          glucoseMmol: Double?, at date: Date) -> String {
        if carbs == 0 && insulin > 0 {
            return (glucoseMmol ?? 0) >= correctionGlucoseThresholdMmol ? "Correction" : "Pre-bolus"
        }
        return byTime(date)
    }

    /// Picker options: the current set, plus the note's own type when it is a
    /// retired category (e.g. "Snack") so editing an old note never retags it.
    static func options(including current: String) -> [String] {
        categories.contains(current) ? categories : categories + [current]
    }
}

/// A note is editable for a short while after it happened; older ones open read-only (they can still be deleted).
enum NoteEditPolicy {
    static let window: TimeInterval = 30 * 60

    static func canEdit(_ note: BackendAPI.GlucoseNote, now: Date) -> Bool {
        guard let at = note.timestamp else { return false }
        return now.timeIntervalSince(at) <= window
    }
}

// MARK: - Note amount sliders

private struct NoteIntStepSliderRow: View {
    let title: String
    let unit: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(value) \(unit)")
                    .font(.subheadline.monospacedDigit().weight(.medium))
            }
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { raw in
                        let stepped = Int((raw / Double(step)).rounded()) * step
                        value = min(range.upperBound, max(range.lowerBound, stepped))
                    }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: Double(step)
            )
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Meal macros

/// One row of the meal editor.
enum MacroKind: CaseIterable {
    case carbs, protein, fat, fiber

    static let limit = 500

    var title: String {
        switch self {
        case .carbs: return "Carbs"
        case .protein: return "Protein"
        case .fat: return "Fat"
        case .fiber: return "Fiber"
        }
    }

    var icon: String {
        switch self {
        case .carbs: return "fork.knife"
        case .protein: return "fish.fill"
        case .fat: return "drop.fill"
        case .fiber: return "leaf.fill"
        }
    }

    var color: Color {
        switch self {
        case .carbs: return .orange
        case .protein: return .blue
        case .fat: return .yellow
        case .fiber: return .green
        }
    }

    private var step: Int { self == .fiber ? 1 : 5 }
    /// Grams at which the bar is full.
    private var full: Int {
        switch self {
        case .carbs: return 75
        case .protein, .fat: return 50
        case .fiber: return 15
        }
    }

    func stepped(_ value: Int, up: Bool) -> Int {
        min(Self.limit, max(0, value + (up ? step : -step)))
    }

    func fill(_ value: Int) -> Double { min(1, max(0, Double(value) / Double(full))) }

    static func grams(from text: String) -> Int {
        min(limit, Int(String(text.filter(\.isNumber).prefix(6))) ?? 0)
    }

    static func kcal(carbs: Int, protein: Int, fat: Int) -> Int { carbs * 4 + protein * 4 + fat * 9 }
}

private struct MacroRow: View {
    let kind: MacroKind
    @Binding var value: Int
    let typing: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kind.icon)
                .font(.title3)
                .foregroundStyle(kind.color)
                .frame(width: 42, height: 42)
                .background(kind.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text(kind.title)
                    Spacer(minLength: 4)
                    if typing {
                        TextField("0", text: Binding(get: { value == 0 ? "" : String(value) },
                                                     set: { value = MacroKind.grams(from: $0) }))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                            .padding(.horizontal, 4)
                            .background(DashboardTheme.bubble, in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityLabel(kind.title)
                    } else {
                        Text(String(value))
                    }
                    Text("g")
                }
                .font(.body.weight(.semibold).monospacedDigit())
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.25))
                        Capsule().fill(kind.color).frame(width: geo.size.width * kind.fill(value))
                    }
                }
                .frame(height: 8)
            }
            HStack(spacing: 0) {
                button("minus", label: "Less \(kind.title)", up: false)
                Divider().frame(height: 20)
                button("plus", label: "More \(kind.title)", up: true)
            }
            .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.vertical, 12)
    }

    private func button(_ icon: String, label: String, up: Bool) -> some View {
        Button { value = kind.stepped(value, up: up) } label: {
            Image(systemName: icon).frame(width: 40, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Edit note

struct EditNoteSheet: View {
    let note: BackendAPI.GlucoseNote
    let onSave: (BackendAPI.UpdateNoteBody) async -> Void
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var noteDate: Date
    @State private var meal: String
    @State private var descriptionText: String
    @State private var carbs: Int           // steps of 5 g  (iOS-3 fix)
    @State private var protein: Int         // steps of 5 g
    @State private var fat: Int             // steps of 5 g
    @State private var fiber: Int           // steps of 1 g
    @State private var activityKind: BackendAPI.ActivityKind
    @State private var activityIntensity: BackendAPI.ActivityIntensityLevel
    @State private var durationMin: Int
    @State private var insulin: Double      // pre-bolus notes edit only this (steps of 0.5 U)
    @State private var insulinKind: String  // "Pre-bolus" or "Correction"
    @State private var isSaving = false
    @State private var isDeleting = false
    @State private var confirmDelete = false
    @State private var deleteFailed = false
    @State private var typing = false
    @State private var newPhoto: UIImage?
    @State private var photoSource: UIImagePickerController.SourceType = .camera
    @State private var showPhotoPicker = false
    @State private var photoFailed = false
    /// Grams as the sheet opened; untouched ones are not written back.
    private let initialGrams: [Int]
    /// Older than the edit window: the note opens as logged, only Delete still works.
    private let readOnly: Bool

    /// Insulin logged without food (pre-bolus or correction): the dose and the time since it was taken.
    private var isInsulinOnly: Bool {
        guard !note.isActivity, !note.isLongActing, note.carbs <= 0, note.insulin > 0 else { return false }
        let m = note.meal.lowercased()
        return m == "pre-bolus" || m == "prebolus" || m == "correction"
    }

    /// A correction also shows how much of its dose is still active; follows the type picked above.
    private var isCorrection: Bool { insulinKind == "Correction" }

    init(note: BackendAPI.GlucoseNote, onSave: @escaping (BackendAPI.UpdateNoteBody) async -> Void) {
        self.note = note
        self.onSave = onSave
        readOnly = !NoteEditPolicy.canEdit(note, now: Date())
        _noteDate = State(initialValue: note.timestamp ?? Date())
        // A food name stored as the meal (e.g. "chocolate") is a description, not a type:
        // move it into the description and pick the type from the entry itself.
        let storedMeal = note.meal.trimmingCharacters(in: .whitespacesAndNewlines)
        let comment = note.comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if note.isActivity || storedMeal.isEmpty || MealTypeDefaults.categories.contains(storedMeal) {
            _meal = State(initialValue: storedMeal.isEmpty ? "Other" : storedMeal)
            _descriptionText = State(initialValue: comment)
        } else {
            _meal = State(initialValue: MealTypeDefaults.suggested(
                carbs: note.carbs, insulin: note.insulin,
                glucoseMmol: note.glucoseValue, at: note.timestamp ?? Date()))
            let hasMeal = comment.localizedCaseInsensitiveContains(storedMeal)
            _descriptionText = State(initialValue: comment.isEmpty ? storedMeal
                                     : (hasMeal ? comment : storedMeal + ", " + comment))
        }
        let grams = min(MacroKind.limit, max(0, Int(note.carbs.rounded())))
        _carbs = State(initialValue: grams)
        // Populate protein/fat/fiber from the stored nutrition profile.
        let macros = BackendAPI.initialMacroValues(from: note)
        _protein = State(initialValue: macros.protein)
        _fat = State(initialValue: macros.fat)
        _fiber = State(initialValue: macros.fiber)
        initialGrams = [grams, macros.protein, macros.fat, macros.fiber]
        let kind = note.activityType.flatMap { BackendAPI.ActivityKind(rawValue: $0) } ?? .walking
        let intensity = note.intensity.flatMap { BackendAPI.ActivityIntensityLevel(rawValue: $0) } ?? .moderate
        _activityKind = State(initialValue: kind)
        _activityIntensity = State(initialValue: intensity)
        _durationMin = State(initialValue: min(240, max(5, note.durationMin ?? 30)))
        _insulin = State(initialValue: note.insulin)
        _insulinKind = State(initialValue: note.meal.lowercased() == "correction" ? "Correction" : "Pre-bolus")
    }

    var body: some View {
        NavigationStack {
            Group {
                if note.isActivity {
                    Form {
                        Group {
                            activityForm.disabled(readOnly)
                            Section {
                                Button(role: .destructive) { confirmDelete = true } label: {
                                    deleteLabel.frame(maxWidth: .infinity)
                                }
                                .disabled(isSaving || isDeleting)
                            }
                        }
                        .listRowBackground(DashboardTheme.card)
                    }
                    .dashboardList()
                } else if isInsulinOnly {
                    preBolusCards
                } else {
                    mealCards
                }
            }
            .deleteConfirmation(note.isActivity ? "Delete this activity?" : "Delete this note?",
                                isPresented: $confirmDelete, onDelete: deleteTapped)
            .alert("Couldn't delete", isPresented: $deleteFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(appState.errorMessage ?? "Please try again.")
            }
            .navigationTitle(note.isActivity ? "Edit activity" : "Edit Note")
            .task {
                await appState.refreshGlucoseOnly()
            }
            .navigationBarTitleDisplayMode(.inline)
            .dismissKeyboardOnInteraction()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(readOnly ? "Close" : "Cancel") {
                        hideKeyboard()
                        dismiss()
                    }
                }
                if !readOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: saveTapped)
                            .buttonStyle(.cardPrimary)
                            .foregroundStyle(.black)
                            .disabled(isSaving || isDeleting || (note.isActivity && durationMin <= 0))
                    }
                }
            }
        }
        .tint(DashboardTheme.line)
    }

    private var mealCards: some View {
        ScrollView {
            VStack(spacing: 20) {
                headerCard.disabled(readOnly)
                VStack(spacing: 0) {
                    ForEach(MacroKind.allCases, id: \.self) { kind in
                        MacroRow(kind: kind, value: binding(for: kind), typing: typing)
                        Divider()
                    }
                    Button {
                        if typing { hideKeyboard() }
                        typing.toggle()
                    } label: {
                        Label(typing ? "Done typing" : "Quick keyboard entry", systemImage: "keyboard")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal)
                .dashboardCard()
                .disabled(readOnly)
                Button(role: .destructive) { confirmDelete = true } label: {
                    deleteLabel
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.red.opacity(0.35)))
                }
                .buttonStyle(.plain)
                .disabled(isSaving || isDeleting)
            }
            .padding()
        }
        .background(DashboardTheme.background.ignoresSafeArea())
    }

    /// What is left of this dose now, on the user's rapid-insulin curve (the one the dashboard IOB uses).
    private var insulinOnBoardCard: some View {
        let rapid = appState.insulinPrefs?.rapidInsulin
        return VStack(spacing: 6) {
            Text("Insulin on board").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let minutes = max(0, context.date.timeIntervalSince(note.timestamp ?? context.date) / 60)
                let left = InsulinCurve.remaining(units: insulin, minutesAgo: minutes,
                                                  diaHours: rapid?.diaHours ?? InsulinCurve.defaultDiaHours,
                                                  peakMinutes: Double(rapid?.peakMinutes ?? Int(InsulinCurve.defaultPeakMinutes)))
                VStack(spacing: 2) {
                    Text(String(format: "%.2f U", left))
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color(red: 0.35, green: 0.45, blue: 0.95))
                    Text(String(format: "of %.1f U", insulin)).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(12)
        .dashboardCard()
    }

    /// Where the dose went in; opens the body map as the next page.
    private var injectionSiteRow: some View {
        let current = appState.notes.first { $0.id == note.id } ?? note
        return Group {
            if readOnly {
                siteRowLabel(current)
            } else {
                NavigationLink {
                    InjectionSitePickerSheet(note: current, embedded: true)
                } label: {
                    siteRowLabel(current)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func siteRowLabel(_ current: BackendAPI.GlucoseNote) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Injection site", systemImage: "figure.arms.open")
                    .font(.subheadline.weight(.semibold))
                Text(InjectionZone.label(for: current.siteZone) ?? "Not set")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let zone = InjectionZone.all.first(where: { $0.code == current.siteZone }) {
                BodyMapView(view: zone.view, sites: nil, selected: zone.code, onPick: { _ in })
                    .frame(width: 52)
                    .allowsHitTesting(false)
            }
            if !readOnly {
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .contentShape(Rectangle())
        .dashboardCard()
    }

    private var preBolusCards: some View {
        ScrollView {
            VStack(spacing: 12) {
                Picker("Type", selection: $insulinKind) {
                    Text("Pre-bolus").tag("Pre-bolus")
                    Text("Correction").tag("Correction")
                }
                .pickerStyle(.segmented)
                .disabled(readOnly)
                VStack(spacing: 8) {
                    Text("Insulin").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    MiniStepper(label: "Insulin", text: String(format: "%.1f", insulin), unit: "U",
                                canDecrease: insulin > 0.5, canIncrease: insulin < 30,
                                onDecrease: { insulin = max(0.5, insulin - 0.5) },
                                onIncrease: { insulin = min(30, insulin + 0.5) },
                                compact: true)
                        .disabled(readOnly)
                }
                .padding(12)
                .dashboardCard()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if isCorrection || PreBolusTimer.isRunning(note, in: appState.notes, now: context.date) {
                        let elapsed = max(0, Int(context.date.timeIntervalSince(note.timestamp ?? context.date)))
                        VStack(spacing: 4) {
                            Text("Since the dose").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                            Text(String(format: "%d:%02d", elapsed / 60, elapsed % 60))
                                .font(.system(size: 30, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .frame(maxWidth: .infinity)
                        }
                        .padding(12)
                        .dashboardCard()
                    }
                }
                if isCorrection { insulinOnBoardCard }
                injectionSiteRow
                Button(role: .destructive) { confirmDelete = true } label: {
                    deleteLabel
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.red.opacity(0.35)))
                }
                .buttonStyle(.plain)
                .disabled(isSaving || isDeleting)
            }
            .padding()
        }
        .background(DashboardTheme.background.ignoresSafeArea())
    }

    @ViewBuilder
    private var deleteLabel: some View {
        if isDeleting {
            ProgressView()
        } else {
            Label(note.isActivity ? "Delete Activity" : "Delete Note", systemImage: "trash")
        }
    }

    private var headerCard: some View {
        HStack(spacing: 16) {
            Button {
                FoodSourcePicker.present(title: "Meal photo",
                                         onCamera: { pickPhoto(.camera) },
                                         onLibrary: { pickPhoto(.photoLibrary) })
            } label: { photoTile }
                .buttonStyle(.plain)
                .disabled(hasPhoto)   // a saved photo stays as it was taken
                .accessibilityLabel(hasPhoto ? "Meal photo" : "Add photo")
            VStack(alignment: .leading, spacing: 6) {
                TextField("What did you eat?", text: $descriptionText, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.title3.weight(.semibold))
                let kcal = MacroKind.kcal(carbs: carbs, protein: protein, fat: fat)
                if kcal > 0 {
                    Text("Est. \(kcal) kcal").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .dashboardCard()
        .fullScreenCover(isPresented: $showPhotoPicker) {
            CameraPickerView(isPresented: $showPhotoPicker, sourceType: photoSource) { newPhoto = $0 }
                .ignoresSafeArea()
        }
        .alert("Couldn't upload the photo", isPresented: $photoFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The other changes are saved. Tap Save to try again.")
        }
    }

    private var hasPhoto: Bool { !(note.photoUrl ?? "").isEmpty }

    private var photoTile: some View {
        ZStack(alignment: .bottom) {
            if let newPhoto {
                Image(uiImage: newPhoto).resizable().scaledToFill()
            } else if let url = note.photoUrl, !url.isEmpty {
                NotePhotoThumbnail(urlString: url, width: 120, height: 120)
            } else {
                Color.secondary.opacity(0.18)
                    .overlay(Image(systemName: "photo").font(.title2).foregroundStyle(.secondary))
            }
            if !hasPhoto {
                Label(newPhoto == nil ? "Add photo" : "Tap to change", systemImage: "camera.fill")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(.bottom, 6)
            }
        }
        .frame(width: 120, height: 120)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func pickPhoto(_ source: UIImagePickerController.SourceType) {
        photoSource = source
        showPhotoPicker = true
    }

    private func binding(for kind: MacroKind) -> Binding<Int> {
        switch kind {
        case .carbs: return $carbs
        case .protein: return $protein
        case .fat: return $fat
        case .fiber: return $fiber
        }
    }

    @ViewBuilder
    private var activityForm: some View {
        Section("Activity") {
            StyledPicker("Type", selection: $activityKind,
                         options: BackendAPI.ActivityKind.allCases.map { PickerOption(value: $0, label: $0.title, icon: $0.systemImage) })
            StyledPicker("Intensity", selection: $activityIntensity,
                         options: BackendAPI.ActivityIntensityLevel.allCases.map { PickerOption(value: $0, label: $0.title) })
            NoteIntStepSliderRow(
                title: "Duration", unit: "min",
                value: $durationMin, range: 5...240, step: 5
            )
        }
        Section("Start time") {
            DatePicker("Started", selection: $noteDate, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
        }
    }

    private func deleteTapped() {
        guard !isDeleting, !isSaving else { return }
        hideKeyboard()
        isDeleting = true
        Task { @MainActor in
            await appState.deleteNote(id: note.id)
            isDeleting = false
            // AppState only removes the note locally when the backend delete succeeded.
            if appState.notes.contains(where: { $0.id == note.id }) {
                deleteFailed = true
            } else {
                dismiss()
            }
        }
    }

    private func saveTapped() {
        guard !isSaving else { return }
        hideKeyboard()
        Task {
            await MainActor.run { isSaving = true }
            let ts = BackendAPI.formatNoteTimestampForRequest(noteDate)
            var body: BackendAPI.UpdateNoteBody
            if note.isActivity {
                body = BackendAPI.UpdateNoteBody(
                    timestamp: ts,
                    carbs: 0,
                    insulin: 0,
                    meal: activityKind.title,
                    comment: note.comment,
                    type: BackendAPI.NoteType.activity,
                    activityType: activityKind.rawValue,
                    intensity: activityIntensity.rawValue,
                    durationMin: durationMin
                )
            } else if isInsulinOnly {
                body = BackendAPI.UpdateNoteBody(
                    timestamp: nil,
                    carbs: nil,
                    insulin: insulin == note.insulin ? nil : insulin,
                    meal: insulinKind,
                    comment: nil)
            } else {
                // The stored profile holds more than these numbers, so only a real change replaces it.
                let changed = [carbs, protein, fat, fiber] != initialGrams
                let macroProfile: String? = changed && (protein > 0 || fat > 0 || fiber > 0)
                    ? BackendAPI.macroNutritionProfileJson(
                        carbs: Double(carbs), protein: Double(protein),
                        fat: Double(fat), fiber: Double(fiber))
                    : nil
                body = BackendAPI.UpdateNoteBody(
                    timestamp: nil,   // nil keeps the logged time
                    carbs: carbs == initialGrams[0] ? nil : Double(carbs),
                    insulin: nil,   // nil keeps the logged dose
                    meal: meal,
                    comment: nil,   // set below from the description field
                    glucoseValue: nil,  // nil keeps the stored reading
                    nutritionProfile: macroProfile
                )
                body.comment = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            await onSave(body)
            if let photo = newPhoto, !(await appState.replaceNotePhoto(id: note.id, image: photo)) {
                await MainActor.run { isSaving = false; photoFailed = true }
                return
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
            await MainActor.run {
                hideKeyboard()
                isSaving = false
                dismiss()
            }
        }
    }
}

// MARK: - Mini window parts

extension View {
    /// The frame of a mini window, as the glucometer and weight windows have it.
    func miniWindow(height: CGFloat) -> some View {
        padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DashboardTheme.background.ignoresSafeArea())
            .tint(DashboardTheme.line)
            .presentationDetents([.height(height)])
    }
}

private extension View {
    /// iOS 17 and later; earlier a tap is one step.
    @ViewBuilder func repeatsWhileHeld() -> some View {
        if #available(iOS 17.0, *) { buttonRepeatBehavior(.enabled) } else { self }
    }
}

/// A large value between two buttons. Holding a button repeats the step.
private struct MiniStepper: View {
    let label: String
    let text: String
    let unit: String
    let canDecrease: Bool
    let canIncrease: Bool
    let onDecrease: () -> Void
    let onIncrease: () -> Void
    var compact = false

    var body: some View {
        HStack(spacing: 12) {
            button("minus", "Less", enabled: canDecrease, action: onDecrease)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(text).font(.system(size: compact ? 28 : 40, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label) \(text) \(unit)")
            button("plus", "More", enabled: canIncrease, action: onIncrease)
        }
    }

    private func button(_ icon: String, _ word: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3.weight(.bold))
                .foregroundStyle(enabled ? DashboardTheme.line : Color.secondary)
                .frame(width: compact ? 48 : 64, height: compact ? 38 : 50)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .repeatsWhileHeld()
        .disabled(!enabled)
        .accessibilityLabel("\(word): \(label)")
    }
}

/// One choice in a row: filled when selected, outlined otherwise.
struct MiniChoice: View {
    let title: String
    var icon: String? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.title3) }
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(isSelected ? Color.black : DashboardTheme.line)
            .frame(maxWidth: .infinity, minHeight: icon == nil ? 36 : 54)
            .background(isSelected ? DashboardTheme.line : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(isSelected ? 0 : 0.4)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Long-acting insulin

/// Sheet for logging a long-acting (basal) insulin dose. The insulin name is pre-filled from the
/// user's configured long-acting preference; the dose is saved as a note with type "long_acting".
struct LongActingInsulinSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let insulinName: String
    /// When set, the sheet edits this existing long-acting note instead of logging a new one.
    var editing: BackendAPI.GlucoseNote? = nil
    /// An old note is shown as logged: nothing to change, nothing to save.
    var readOnly = false

    @State private var dose: Double = 10
    @State private var time: Date = Date()
    @State private var isSaving = false

    private static let lastDoseKey = "lastLongActingDose"

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 2) {
                Text(editing == nil ? "Long-acting insulin" : readOnly ? "Long-acting insulin" : "Edit long-acting").font(.headline)
                Text(insulinName).font(.footnote).foregroundStyle(.secondary)
            }
            MiniStepper(label: "Dose", text: String(format: "%.1f", dose), unit: "U",
                        canDecrease: dose > 0.5, canIncrease: dose < 100,
                        onDecrease: { dose = max(0.5, dose - 0.5) }, onIncrease: { dose = min(100, dose + 0.5) })
                .disabled(readOnly)
            DatePicker("Time", selection: $time, displayedComponents: [.hourAndMinute])
                .disabled(readOnly)
            if let site = InjectionZone.label(for: editing?.siteZone) {
                LabeledContent("Injection site", value: site)
            }
            if readOnly {
                Button("Close") { dismiss() }.buttonStyle(.cardOutline)
            } else {
                MiniWindowButtons(confirm: "Save", icon: "checkmark.circle.fill", isEnabled: !isSaving && dose > 0,
                                  onCancel: { dismiss() }) { save() }
            }
        }
        .miniWindow(height: InjectionZone.label(for: editing?.siteZone) == nil ? 310 : 345)
        .onAppear {
            if let note = editing {
                dose = note.insulin
                time = note.timestamp ?? Date()
            } else {
                dose = previousDose
            }
        }
    }

    private func save() {
        isSaving = true
        UserDefaults.standard.set(dose, forKey: Self.lastDoseKey)
        Task {
            if let note = editing {
                await appState.updateNote(id: note.id, body: Self.editBody(dose: dose, at: time))
            } else {
                await appState.logLongActingInsulin(dose: dose, name: insulinName, at: time)
            }
            dismiss()
        }
    }

    /// Update sent when editing: only dose and time change. The stored insulin name and the
    /// long_acting type are left untouched.
    static func editBody(dose: Double, at time: Date) -> BackendAPI.UpdateNoteBody {
        BackendAPI.UpdateNoteBody(
            timestamp: BackendAPI.formatNoteTimestampForRequest(time),
            insulin: dose
        )
    }

    /// Returns the last-used long-acting dose, preferring a recent note in appState
    /// over the UserDefaults persisted value, falling back to 10 U.
    private var previousDose: Double {
        // 1. Most recent long-acting note already loaded in appState (last 12 h)
        let longActing = appState.notes.filter { $0.isLongActing && $0.insulin > 0 }
        let sorted = longActing.sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
        if let recentDose = sorted.first?.insulin { return recentDose }
        // 2. Persisted from a previous session / earlier in the day
        let stored = UserDefaults.standard.double(forKey: Self.lastDoseKey)
        if stored > 0 { return stored }
        // 3. Hardcoded fallback
        return 10
    }
}

// MARK: - Activity note

/// Sheet for logging physical activity (type, intensity, duration, start time).
struct ActivityNoteSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var kind: BackendAPI.ActivityKind = .walking
    @State private var intensity: BackendAPI.ActivityIntensityLevel = .moderate
    @State private var durationMin: Int = 30
    @State private var startTime: Date = Date()
    @State private var isSaving = false

    var body: some View {
        VStack(spacing: 14) {
            Text("Log activity").font(.headline)
            HStack(spacing: 6) {
                ForEach(BackendAPI.ActivityKind.allCases) { option in
                    MiniChoice(title: option.title, icon: option.systemImage, isSelected: kind == option) { kind = option }
                }
            }
            HStack(spacing: 6) {
                ForEach(BackendAPI.ActivityIntensityLevel.allCases) { option in
                    MiniChoice(title: option.title, isSelected: intensity == option) { intensity = option }
                }
            }
            MiniStepper(label: "Duration", text: "\(durationMin)", unit: "min",
                        canDecrease: durationMin > 5, canIncrease: durationMin < 240,
                        onDecrease: { durationMin = max(5, durationMin - 5) },
                        onIncrease: { durationMin = min(240, durationMin + 5) })
            DatePicker("Started", selection: $startTime, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
            MiniWindowButtons(confirm: "Save", icon: "checkmark.circle.fill", isEnabled: !isSaving,
                              onCancel: { dismiss() }) { save() }
        }
        .miniWindow(height: 390)
    }

    private func save() {
        isSaving = true
        Task {
            await appState.logActivity(kind: kind, intensity: intensity, durationMin: durationMin, at: startTime)
            dismiss()
        }
    }
}

// MARK: - Insulin curve

/// Insulin still active from one dose: the server's OpenAPS exponential curve (InsulinCalculatorService),
/// so a note's remainder matches the dashboard's insulin on board.
enum InsulinCurve {
    static let defaultDiaHours = 4.0
    static let defaultPeakMinutes = 55.0

    static func remaining(units: Double, minutesAgo: Double, diaHours: Double, peakMinutes: Double) -> Double {
        let end = diaHours * 60
        guard units > 0, diaHours > 0, peakMinutes > 0, minutesAgo >= 0, minutesAgo < end else { return 0 }
        let denom = 1 - 2 * peakMinutes / end
        guard abs(denom) >= 1e-5 else { return units * max(0, 1 - minutesAgo / end) }
        let tau = peakMinutes * (1 - peakMinutes / end) / denom
        let a = 2 * tau / end
        let s = 1 / (1 - a + (1 + a) * exp(-end / tau))
        let bracket = (minutesAgo * minutesAgo / (tau * end * (1 - a)) - minutesAgo / tau - 1) * exp(-minutesAgo / tau) + 1
        let value = units * (1 - s * (1 - a) * bracket)
        guard value.isFinite else { return units * max(0, 1 - minutesAgo / end) }
        return max(0, min(units, value))
    }
}
