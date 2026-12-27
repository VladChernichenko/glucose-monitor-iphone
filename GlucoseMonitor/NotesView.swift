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

private struct NoteDoubleStepSliderRow: View {
    let title: String
    let unit: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.1f %@", value, unit))
                    .font(.subheadline.monospacedDigit().weight(.medium))
            }
            Slider(
                value: Binding(
                    get: { value },
                    set: { raw in
                        let stepped = (raw / step).rounded() * step
                        value = min(range.upperBound, max(range.lowerBound, stepped))
                    }
                ),
                in: range,
                step: step
            )
        }
        .padding(.vertical, 6)
    }
}

/// Glucose at note time; `0` means not set (shown as em dash).
private struct NoteGlucoseSliderRow: View {
    @Binding var mmol: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Glucose (mmol/L)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(mmol > 0 ? String(format: "%.1f", mmol) : "-")
                    .font(.subheadline.monospacedDigit().weight(.medium))
            }
            Slider(
                value: Binding(
                    get: { mmol },
                    set: { raw in
                        if raw < 0.5 {
                            mmol = 0
                        } else {
                            mmol = (min(25.0, max(1.0, raw)) * 10).rounded() / 10
                        }
                    }
                ),
                in: 0...25,
                step: 0.1
            )
        }
        .padding(.vertical, 6)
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
    @State private var insulin: Double      // steps of 0.5 u (iOS-3 fix)
    @State private var glucoseWheelValue: Double
    @State private var activityKind: BackendAPI.ActivityKind
    @State private var activityIntensity: BackendAPI.ActivityIntensityLevel
    @State private var durationMin: Int
    @State private var isSaving = false
    @State private var isDeleting = false
    @State private var confirmDelete = false
    @State private var deleteFailed = false

    init(note: BackendAPI.GlucoseNote, onSave: @escaping (BackendAPI.UpdateNoteBody) async -> Void) {
        self.note = note
        self.onSave = onSave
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
        // iOS-3 fix: snap to 5g steps instead of 10g (35g -> 35, not 40g)
        let roundedCarbs = min(100, max(0, Int((note.carbs / 5).rounded()) * 5))
        // iOS-3 fix: snap to 0.5u steps instead of 1u (2.7u -> 2.5, not 3u)
        let roundedInsulin = min(10.0, max(0.0, (note.insulin * 2).rounded() / 2))
        _carbs = State(initialValue: roundedCarbs)
        // Populate protein/fat/fiber from the stored nutrition profile (snap to the same step
        // sizes as the sliders below, like carbs/insulin above).
        let macros = BackendAPI.initialMacroValues(from: note)
        _protein = State(initialValue: macros.protein)
        _fat = State(initialValue: macros.fat)
        _fiber = State(initialValue: macros.fiber)
        _insulin = State(initialValue: roundedInsulin)
        let snapped = note.glucoseValue.map { (($0 * 10).rounded() / 10) } ?? 0.0
        _glucoseWheelValue = State(initialValue: snapped)
        let kind = note.activityType.flatMap { BackendAPI.ActivityKind(rawValue: $0) } ?? .walking
        let intensity = note.intensity.flatMap { BackendAPI.ActivityIntensityLevel(rawValue: $0) } ?? .moderate
        _activityKind = State(initialValue: kind)
        _activityIntensity = State(initialValue: intensity)
        _durationMin = State(initialValue: min(240, max(5, note.durationMin ?? 30)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if note.isActivity {
                        activityForm
                    } else {
                        mealForm
                    }
                    Section {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            HStack {
                                Spacer()
                                if isDeleting { ProgressView() } else { Text(note.isActivity ? "Delete Activity" : "Delete Note") }
                                Spacer()
                            }
                        }
                        .disabled(isSaving || isDeleting)
                    }
                }
                .listRowBackground(DashboardTheme.card)
            }
            .dashboardList()
            .confirmationDialog(note.isActivity ? "Delete this activity?" : "Delete this note?",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: deleteTapped)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone.")
            }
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
                    Button("Cancel") {
                        hideKeyboard()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: saveTapped)
                        .disabled(isSaving || isDeleting || (note.isActivity && durationMin <= 0))
                }
            }
        }
    }

    @ViewBuilder
    private var mealForm: some View {
        Section("Description") {
            TextField("What did you eat?", text: $descriptionText, axis: .vertical)
                .lineLimit(1...4)
        }
        if let photoUrl = note.photoUrl, !photoUrl.isEmpty {
            Section("Photo") {
                NotePhotoThumbnail(urlString: photoUrl, width: nil, height: 220, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets())
            }
        }
        Section("Insulin") {
            NoteDoubleStepSliderRow(
                title: "Units (u)", unit: "u",
                value: $insulin, range: 0...10, step: 0.5
            )
            if let site = InjectionZone.label(for: note.siteZone) {
                LabeledContent("Injection site", value: site)
            }
        }
        Section("Time") {
            DatePicker("Date & time", selection: $noteDate, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
        }
        Section("Meal") {
            StyledPicker("Type", selection: $meal,
                         options: MealTypeDefaults.options(including: meal).map { PickerOption(value: $0, label: $0) })
        }
        Section("Amounts") {
            NoteIntStepSliderRow(
                title: "Carbs (g)", unit: "g",
                value: $carbs, range: 0...100, step: 5
            )
            NoteIntStepSliderRow(
                title: "Protein (g)", unit: "g",
                value: $protein, range: 0...100, step: 5
            )
            NoteIntStepSliderRow(
                title: "Fat (g)", unit: "g",
                value: $fat, range: 0...100, step: 5
            )
            NoteIntStepSliderRow(
                title: "Fiber (g)", unit: "g",
                value: $fiber, range: 0...50, step: 1
            )
        }
        Section("Glucose") {
            NoteGlucoseSliderRow(mmol: $glucoseWheelValue)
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
            } else {
                let glucoseVal: Double? = glucoseWheelValue > 0 ? glucoseWheelValue : nil
                let macroProfile: String? = (protein > 0 || fat > 0 || fiber > 0)
                    ? BackendAPI.macroNutritionProfileJson(
                        carbs: Double(carbs), protein: Double(protein),
                        fat: Double(fat), fiber: Double(fiber))
                    : nil
                body = BackendAPI.UpdateNoteBody(
                    timestamp: ts,
                    carbs: Double(carbs),
                    insulin: insulin,          // iOS-3 fix: already Double (0.5u steps)
                    meal: meal,
                    comment: nil,   // set below from the description field
                    glucoseValue: glucoseVal,
                    nutritionProfile: macroProfile
                )
                body.comment = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            await onSave(body)
            try? await Task.sleep(nanoseconds: 80_000_000)
            await MainActor.run {
                hideKeyboard()
                isSaving = false
                dismiss()
            }
        }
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

    @State private var dose: Double = 10
    @State private var time: Date = Date()
    @State private var isSaving = false

    private static let lastDoseKey = "lastLongActingDose"

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section("Long-acting insulin") {
                        HStack {
                            Text("Insulin")
                            Spacer()
                            Text(insulinName).foregroundColor(.secondary)
                        }
                        Stepper(value: $dose, in: 0...100, step: 0.5) {
                            HStack {
                                Text("Dose")
                                Spacer()
                                Text(String(format: "%.1f U", dose))
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        DatePicker("Time", selection: $time, displayedComponents: [.hourAndMinute])
                        if let site = InjectionZone.label(for: editing?.siteZone) {
                            LabeledContent("Injection site", value: site)
                        }
                    }
                }
                .listRowBackground(DashboardTheme.card)
            }
            .dashboardList()
            .navigationTitle(editing == nil ? "Log long-acting" : "Edit long-acting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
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
                    .disabled(isSaving || dose <= 0)
                }
            }
            .onAppear {
                if let note = editing {
                    dose = note.insulin
                    time = note.timestamp ?? Date()
                } else {
                    dose = previousDose
                }
            }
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
        NavigationStack {
            Form {
                Group {
                    Section("Activity") {
                        StyledPicker("Type", selection: $kind,
                                     options: BackendAPI.ActivityKind.allCases.map { PickerOption(value: $0, label: $0.title, icon: $0.systemImage) })
                        StyledPicker("Intensity", selection: $intensity,
                                     options: BackendAPI.ActivityIntensityLevel.allCases.map { PickerOption(value: $0, label: $0.title) })
                        NoteIntStepSliderRow(
                            title: "Duration", unit: "min",
                            value: $durationMin, range: 5...240, step: 5
                        )
                    }
                    Section("Start time") {
                        DatePicker(
                            "Started",
                            selection: $startTime,
                            in: ...Date(),
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                    Section {
                        Text("Logged activity feeds the glucose model during and after the session.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(DashboardTheme.card)
            }
            .dashboardList()
            .navigationTitle("Log activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        isSaving = true
                        Task {
                            await appState.logActivity(
                                kind: kind,
                                intensity: intensity,
                                durationMin: durationMin,
                                at: startTime
                            )
                            dismiss()
                        }
                    }
                    .disabled(isSaving || durationMin <= 0)
                }
            }
        }
    }
}
