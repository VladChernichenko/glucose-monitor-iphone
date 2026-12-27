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

// MARK: - Notes List

// MARK: - Sheet state

private enum NoteSheet: Identifiable {
    case add
    case activity
    case edit(BackendAPI.GlucoseNote)

    var id: String {
        switch self {
        case .add: return "add"
        case .activity: return "activity"
        case .edit(let n): return n.id
        }
    }
}

struct NotesView: View {
    @EnvironmentObject var appState: AppState
    @Binding var selectedTab: Int
    @State private var activeSheet: NoteSheet?

    private var sortedNotes: [BackendAPI.GlucoseNote] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        return appState.notes
            .filter { ($0.timestamp ?? .distantPast) >= cutoff }
            .sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !appState.isAuthenticated {
                    notSignedInPlaceholder
                } else if sortedNotes.isEmpty {
                    emptyPlaceholder
                } else {
                    List {
                        Group {
                            ForEach(sortedNotes) { note in
                                NoteRowView(note: note)
                                    .contentShape(Rectangle())
                                    .onTapGesture { activeSheet = .edit(note) }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            Task { await appState.deleteNote(id: note.id) }
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                        .listRowBackground(DashboardTheme.card)
                    }
                    .dashboardList()
                }
            }
            .navigationTitle("Notes")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 4) {
                        activityButton
                        addNoteButton
                    }
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .add:
                    NoteEditorSheet { input, photo in
                        await appState.createNote(input, photo: photo)
                        selectedTab = 0
                    }
                    .environmentObject(appState)
                case .activity:
                    ActivityNoteSheet()
                        .environmentObject(appState)
                case .edit(let note) where note.isLongActing:
                    LongActingInsulinSheet(insulinName: note.meal, editing: note)
                        .environmentObject(appState)
                case .edit(let note):
                    EditNoteSheet(note: note) { body in
                        await appState.updateNote(id: note.id, body: body)
                        selectedTab = 0
                    }
                    .environmentObject(appState)
                }
            }
            .task(id: appState.isAuthenticated) {
                guard appState.isAuthenticated else { return }
                await appState.fetchNotes()
                await appState.refreshGlucoseOnly()
            }
        }
    }

    private var addNoteButton: some View {
        Button {
            activeSheet = .add
        } label: {
            Image(systemName: "plus")
        }
        .disabled(!appState.isAuthenticated)
    }

    private var activityButton: some View {
        Button {
            activeSheet = .activity
        } label: {
            Image(systemName: "figure.run")
        }
        .disabled(!appState.isAuthenticated)
        .accessibilityLabel("Log activity")
    }

    private var notSignedInPlaceholder: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.badge.key")
                .font(.system(size: 56))
                .foregroundColor(.secondary)
            Text("Not signed in")
                .font(.title2.bold())
            Text("Sign in from Settings to manage notes.")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 16) {
            Image(systemName: "note.text")
                .font(.system(size: 56))
                .foregroundColor(.secondary)
            Text("No notes yet")
                .font(.title2.bold())
            Text("Tap + to log a meal or insulin, or the run icon for activity. For a meal photo, use the Chat tab.")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }
}

// MARK: - Note Row

struct NoteRowView: View {
    let note: BackendAPI.GlucoseNote
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(activityRowTitle(note))
                    .font(.headline)
                if note.isLongActing {
                    Text("Long-acting")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.indigo.opacity(0.15))
                        .foregroundColor(.indigo)
                        .clipShape(Capsule())
                }
                if note.isActivity {
                    Text("Activity")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.15))
                        .foregroundColor(.green)
                        .clipShape(Capsule())
                }
                Spacer()
                if let ts = note.timestamp {
                    Text(ts, style: .relative)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 12) {
                if note.isActivity {
                    if let minutes = note.durationMin, minutes > 0 {
                        Label("\(minutes) min", systemImage: "timer")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let intensity = note.intensity,
                       let level = BackendAPI.ActivityIntensityLevel(rawValue: intensity) {
                        Label(level.title, systemImage: "flame")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else {
                    if note.carbs > 0 {
                        Label(String(format: "%.0f g carbs", note.carbs), systemImage: "fork.knife")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if note.insulin > 0 {
                        Label(String(format: "%.1f u", note.insulin), systemImage: "cross.vial")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let gv = appState.glucoseMmolForNoteRowDisplay(note) {
                        Label(String(format: "%.1f", gv), systemImage: "drop.fill")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if let comment = note.comment, !comment.isEmpty {
                Text(comment)
                    .font(.caption)
                    .foregroundColor(.secondary.opacity(0.75))
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, hasPhoto ? 52 : 0)
        .overlay(alignment: .trailing) {
            if let photoUrl = note.photoUrl, !photoUrl.isEmpty {
                NotePhotoThumbnail(urlString: photoUrl, width: 44, height: 44)
                    .accessibilityLabel("Meal photo")
            }
        }
        .padding(.vertical, 2)
    }

    private var hasPhoto: Bool { !(note.photoUrl ?? "").isEmpty }

    private func activityRowTitle(_ note: BackendAPI.GlucoseNote) -> String {
        if note.isActivity,
           let raw = note.activityType,
           let kind = BackendAPI.ActivityKind(rawValue: raw) {
            return kind.title
        }
        return note.displayTitle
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

// MARK: - Unified Note Editor

/// Single sheet for both manual note entry and food-scan result review.
/// Shows captured image and detected nutrition when available; falls back to plain form.
struct NoteEditorSheet: View {
    var image: UIImage? = nil
    var snapshot: BackendAPI.NutritionSnapshot? = nil
    let onCreate: (BackendAPI.NoteInput, UIImage?) async -> Void

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var noteDate = Date()
    @State private var meal = MealTypeDefaults.byTime(Date())
    @State private var manualMealSelection = false
    @State private var carbs: Int = 0
    @State private var protein: Int = 0
    @State private var fat: Int = 0
    @State private var fiber: Int = 0
    @State private var insulin: Double = 0.0
    @State private var glucoseWheelValue: Double = 0.0
    @State private var isSaving = false
    @State private var prospectiveCalc: BackendAPI.GlucoseCalculationsResponse? = nil
    @State private var isFetchingProspective = false

    private static let glucoseOptions: [Double] = [0.0] + stride(from: 1.0, through: 25.0, by: 0.1)
                                                       .map { ($0 * 10).rounded() / 10 }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    // -- Image (meal photo) -----------------------------------------
                    if let img = image {
                        Section {
                            Image(uiImage: img)
                                .resizable().scaledToFit()
                                .frame(maxHeight: 220).frame(maxWidth: .infinity)
                                .cornerRadius(10)
                                .listRowInsets(EdgeInsets())
                        }
                    }

                    // -- Detected foods -------------------------------------------
                    // Prefer the per-food mass breakdown so each segment shows its
                    // total weight in grams; fall back to the name-only list.
                    if let breakdown = snapshot?.foodMassBreakdown, !breakdown.isEmpty {
                        Section("Detected foods") {
                            ForEach(breakdown) { item in
                                HStack {
                                    Text((item.label ?? item.offProductName ?? "Food").capitalized)
                                    Spacer()
                                    if let mass = item.massG {
                                        Text("\(Int(mass.rounded())) g").foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    } else if let foods = snapshot?.normalizedFoods, !foods.isEmpty {
                        Section("Detected foods") {
                            ForEach(foods, id: \.self) { Text($0.capitalized) }
                        }
                    }

                    // -- Nutrition summary (read-only) ----------------------------
                    if let snap = snapshot {
                        Section("Nutrition") {
                            nutritionRow("Carbs",          value: snap.totalCarbs,   unit: "g")
                            nutritionRow("Fiber",          value: snap.fiber,        unit: "g")
                            nutritionRow("Protein",        value: snap.protein,      unit: "g")
                            nutritionRow("Fat",            value: snap.fat,          unit: "g")
                            nutritionRow("Glycemic Index", value: snap.estimatedGi,  unit: "")
                            nutritionRow("Glycemic Load",  value: snap.glycemicLoad, unit: "")
                            if let speed = snap.absorptionSpeedClass {
                                HStack { Text("Absorption"); Spacer()
                                    Text(speed.capitalized).foregroundColor(.secondary) }
                            }
                            if let strategy = snap.bolusStrategy {
                                HStack { Text("Bolus type"); Spacer()
                                    Text(strategy).foregroundColor(.secondary) }
                            }
                        }
                        if let curve = snap.curveDescription {
                            Section("Glucose curve") {
                                Text(curve).font(.subheadline).foregroundStyle(.secondary)
                                glucoseForecastRow()
                            }
                        }
                    }

                    Section("Insulin") {
                        NoteDoubleStepSliderRow(
                            title: "Units (u)", unit: "u",
                            value: $insulin, range: 0...10, step: 0.5
                        )
                    }
                    Section("Time") {
                        DatePicker("Date & time", selection: $noteDate, in: ...Date(),
                                   displayedComponents: [.date, .hourAndMinute])
                    }
                    Section("Meal") {
                        StyledPicker("Type", selection: Binding(
                            get: { meal },
                            set: { manualMealSelection = true; meal = $0 }
                        ), options: MealTypeDefaults.options(including: meal).map { PickerOption(value: $0, label: $0) })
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
                    Section {
                        Button(action: saveTapped) {
                            if isSaving { ProgressView().frame(maxWidth: .infinity) }
                            else { Text(snapshot != nil ? "Add to Note" : "Save Note")
                                    .frame(maxWidth: .infinity).bold() }
                        }
                        .disabled(isSaving)
                    }
                }
                .listRowBackground(DashboardTheme.card)
            }
            .dashboardList()
            .navigationTitle(snapshot != nil ? "Nutrition" : "Add Note")
            .navigationBarTitleDisplayMode(.inline)
            .dismissKeyboardOnInteraction()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { hideKeyboard(); dismiss() }
                }
            }
            .task {
                await appState.refreshGlucoseOnly()
                prefillFromSnapshot()
                prefillGlucoseIfEmpty(appState.glucoseMmolForNewNote(at: noteDate))
                refreshSuggestedMeal()
                if snapshot != nil { await fetchProspectivePrediction() }
            }
            .onChange(of: noteDate) { _ in
                glucoseWheelValue = 0.0
                prefillGlucoseIfEmpty(appState.glucoseMmolForNewNote(at: noteDate))
                refreshSuggestedMeal()
            }
            .onChange(of: carbs) { _ in refreshSuggestedMeal() }
            .onChange(of: insulin) { _ in refreshSuggestedMeal() }
            .onChange(of: glucoseWheelValue) { _ in refreshSuggestedMeal() }
        }
    }

    // MARK: Meal type

    /// Re-derive the pre-selected type from the current entry, until the user
    /// picks a type by hand.
    private func refreshSuggestedMeal() {
        guard !manualMealSelection else { return }
        let glucose = glucoseWheelValue > 0
            ? glucoseWheelValue
            : appState.glucoseMmolForNewNote(at: noteDate)
        meal = MealTypeDefaults.suggested(carbs: Double(carbs), insulin: insulin,
                                          glucoseMmol: glucose, at: noteDate)
    }

    // MARK: Prefill

    private func prefillFromSnapshot() {
        guard let snap = snapshot else { return }
        let rounded = Int((snap.totalCarbs ?? 0).rounded())
        carbs   = max(0, min(100, (rounded / 5) * 5))
        protein = min(100, max(0, Int(((snap.protein ?? 0) / 5).rounded()) * 5))
        fat     = min(100, max(0, Int(((snap.fat     ?? 0) / 5).rounded()) * 5))
        fiber   = min(50,  max(0, Int((snap.fiber    ?? 0).rounded())))
    }

    private func prefillGlucoseIfEmpty(_ value: Double?) {
        guard glucoseWheelValue == 0.0, let v = value else { return }
        let snapped = (v * 10).rounded() / 10
        glucoseWheelValue = Self.glucoseOptions.contains(snapped) ? snapped : 0.0
    }

    // MARK: Glucose forecast

    private func fetchProspectivePrediction() async {
        guard !isFetchingProspective, let snap = snapshot,
              let currentGlucose = appState.currentGlucoseMmolForAPI() else { return }
        isFetchingProspective = true
        defer { isFetchingProspective = false }
        prospectiveCalc = try? await BackendAPI.fetchGlucoseCalculations(
            currentGlucose: currentGlucose, prospectiveSnapshot: snap)
    }

    @ViewBuilder
    private func glucoseForecastRow() -> some View {
        let calc = prospectiveCalc ?? appState.calculations
        let cur  = appState.currentGlucoseMmolForAPI()
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                forecastCell(label: "Now", value: cur)
                if !appState.forecastHiddenWhileLearning {
                // Only as far as the forecast goes; before 2 h that is its last point.
                if let short = calc?.shortHorizonLabel {
                    forecastArrow()
                    forecastCell(label: short, value: calc?.predictionPath?.last?.predictedGlucose)
                }
                if calc?.forecastReaches(120) != false {
                forecastArrow()
                forecastCell(label: "2 h",  value: calc?.twoHourPrediction)
                }
                if calc?.forecastReaches(240) != false {
                forecastArrow()
                forecastCell(label: "4 h",  value: calc?.fourHourPrediction)
                }
                if calc?.eightHourPrediction != nil && calc?.forecastReaches(240) != false {
                    forecastArrow()
                    forecastCell(label: "8 h", value: calc?.eightHourPrediction)
                }
                }
            }
            .padding(.vertical, 4)
            if isFetchingProspective {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.7)
                    Text("Calculating meal impact...").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func forecastArrow() -> some View {
        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func forecastCell(label: String, value: Double?) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.tertiary)
            if let v = value {
                Text(String(format: "%.1f", v)).font(.title3.bold()).foregroundStyle(glucoseColor(v))
            } else {
                Text("-").font(.title3.bold()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func glucoseColor(_ mmol: Double) -> Color {
        if mmol < 4.0 { return .red }
        if mmol > 10.0 { return .orange }
        return .green
    }

    // MARK: Sub-views

    private func nutritionRow(_ label: String, value: Double?, unit: String) -> some View {
        HStack {
            Text(label); Spacer()
            if let v = value {
                Text(unit.isEmpty ? String(format: "%.0f", v)
                                  : String(format: "%.1f %@", v, unit))
                    .foregroundColor(.secondary)
            } else { Text("-").foregroundColor(.secondary) }
        }
    }

    // MARK: Save

    private func saveTapped() {
        guard !isSaving else { return }
        hideKeyboard()
        Task {
            await MainActor.run { isSaving = true }
            let glucoseVal: Double? = glucoseWheelValue > 0 ? glucoseWheelValue
                : appState.glucoseMmolForNewNote(at: noteDate)
            // Build nutrition profile: prefer food-scan snapshot, but always merge manual macros.
            let nutritionProfile: String?
            if let snap = snapshot {
                nutritionProfile = BackendAPI.snapshotToNutritionProfileJson(snap)
            } else if protein > 0 || fat > 0 || fiber > 0 {
                nutritionProfile = BackendAPI.macroNutritionProfileJson(
                    carbs: Double(carbs), protein: Double(protein),
                    fat: Double(fat), fiber: Double(fiber))
            } else {
                nutritionProfile = nil
            }
            let input = BackendAPI.NoteInput(
                timestamp: BackendAPI.formatNoteTimestampForRequest(noteDate),
                carbs: Double(carbs),
                insulin: insulin,
                meal: meal,
                comment: buildComment(),
                glucoseValue: glucoseVal,
                absorptionMode: snapshot?.absorptionMode,
                nutritionProfile: nutritionProfile
            )
            await onCreate(input, image)
            try? await Task.sleep(nanoseconds: 80_000_000)
            await MainActor.run { hideKeyboard(); isSaving = false; dismiss() }
        }
    }

    private func buildComment() -> String? {
        var parts: [String] = []
        if let foods = snapshot?.normalizedFoods, !foods.isEmpty {
            parts.append(foods.joined(separator: ", "))
        }
        if let gi = snapshot?.estimatedGi { parts.append("GI \(Int(gi))") }
        return parts.isEmpty ? nil : parts.joined(separator: " | ")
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
