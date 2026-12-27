import SwiftUI

/// What the treating-low sheet says, kept free of UI so it can be tested. The sheet opens from the red
/// "Low now" and "Treating low" banners.
enum TreatingLow {
    /// How long a rescue-carb note still belongs to this low [s]. Mirrors the server's
    /// `HypoThresholds.MAX_OPEN_MINUTES`.
    static let episodeWindow: TimeInterval = 60 * 60

    /// Only the two hypo banners open the sheet; every other banner keeps scrolling to the forecast chart.
    static func opens(_ strip: WatchStrip) -> Bool {
        strip.reason == .lowNow || strip.reason == .treatingLow
    }

    /// Rescue carbs logged in the last hour, oldest first.
    static func rescueNotes(_ notes: [BackendAPI.GlucoseNote], now: Date) -> [BackendAPI.GlucoseNote] {
        notes.filter { n in
            guard n.type == BackendAPI.NoteType.hypoTreatment, n.carbs > 0, let t = n.timestamp else { return false }
            return t >= now.addingTimeInterval(-episodeWindow) && t <= now.addingTimeInterval(15 * 60)
        }
        .sorted { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }
    }

    /// "Took 30 g at 21:49", or "Took 30 g at 21:49, 15 g at 22:05 (45 g)"; nil when nothing was logged.
    static func takenText(_ rescue: [BackendAPI.GlucoseNote]) -> String? {
        let dated = rescue.compactMap { n in n.timestamp.map { (grams: n.carbs, at: $0) } }
        guard !dated.isEmpty else { return nil }
        let parts = dated.map { "\(grams($0.grams)) g at \(GlucoseText.clock($0.at))" }
        let total = dated.reduce(0) { $0 + $1.grams }
        return "Took " + parts.joined(separator: ", ") + (dated.count > 1 ? " (\(grams(total)) g)" : "")
    }

    /// What to do now, in the banner's words.
    static func instruction(_ strip: WatchStrip, unit: String) -> String {
        if strip.reason == .lowNow { return "Take \(strip.suggestion?.grams ?? 15) g fast carbs" }
        return "Wait until \(GlucoseText.glucose(mmol: 4.5, unit: unit)) \(GlucoseText.unitLabel(unit)) and holding"
    }

    /// "Recheck 22:04 · in 12 min"; "Recheck now" once that time has come.
    static func recheckText(_ at: Date, now: Date) -> String {
        let minutes = Int((at.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes > 0 else { return "Recheck now" }
        return "Recheck \(GlucoseText.clock(at)) \u{00B7} in \(minutes) min"
    }

    /// The same note the backend writes when a hypo prompt is confirmed.
    static func rescueNote(grams: Double, at: Date, glucoseMmol: Double?) -> BackendAPI.NoteInput {
        BackendAPI.NoteInput(timestamp: BackendAPI.formatNoteTimestampForRequest(at), carbs: grams, insulin: 0,
                             meal: "Hypo treatment", comment: nil, glucoseValue: glucoseMmol,
                             absorptionMode: nil, nutritionProfile: nil, type: BackendAPI.NoteType.hypoTreatment)
    }

    /// A typed amount in (0, 100] g, as the hypo prompt accepts; nil otherwise.
    static func customGrams(_ text: String) -> Double? {
        guard let g = Double(text.replacingOccurrences(of: ",", with: ".")), g > 0, g <= 100 else { return nil }
        return g
    }

    private static func grams(_ g: Double) -> String { String(format: "%.0f", g) }
}

extension AppState {
    /// Logs fast carbs from the treating-low sheet. An open hypo prompt is confirmed with them, because a
    /// plain note would leave the server's event open and the prompt would ask for the same carbs again;
    /// otherwise the carbs go in as the `hypo_treatment` note a confirm writes.
    ///
    /// - Returns: false only when the request failed and trying again makes sense.
    func logRescueCarbs(grams: Double) async -> Bool {
        await refreshHypoEvents()
        if openHypoEvent != nil { return await confirmHypo(grams: grams) }
        do {
            let now = Date()
            let note = try await BackendAPI.createNote(
                TreatingLow.rescueNote(grams: grams, at: now, glucoseMmol: glucoseMmolForNewNote(at: now)))
            notes.append(note)
            await refreshAll()
            return true
        } catch {
            return false
        }
    }
}

/// Opened by tapping the red "Low now" / "Treating low" banner: where the low stands, what was taken,
/// when to recheck, and one tap to log more fast carbs.
struct TreatingLowSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    /// The banner that was tapped. The live strip replaces it while it is still one of the two lows.
    let initialStrip: WatchStrip

    @State private var customGrams = ""
    /// Set for one in-flight log, so a second tap can't log a second amount.
    @State private var isSubmitting = false
    @State private var failed = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            ScrollView { content(now: context.date).padding(24) }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let unit = appState.preferredGlucoseUnit
        let strip = appState.watchStrip(at: now).flatMap { TreatingLow.opens($0) ? $0 : nil } ?? initialStrip
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Text(WatchStripText.headline(strip, unit: unit))
                    .font(.title2.weight(.semibold))
                glucoseNow(unit: unit)
                if let taken = TreatingLow.takenText(TreatingLow.rescueNotes(appState.notes, now: now)) {
                    Text(taken)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            VStack(spacing: 4) {
                Text(TreatingLow.instruction(strip, unit: unit))
                    .font(.headline)
                Text(TreatingLow.recheckText(strip.nextCheckAt, now: now))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity)
            .background(Color.red.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 14))

            logCarbs(strip)

            Button("Close", role: .cancel) { dismiss() }
                .disabled(isSubmitting)
        }
    }

    @ViewBuilder
    private func glucoseNow(unit: String) -> some View {
        if let mmol = appState.currentGlucoseMmolForAPI() {
            let arrow = appState.currentGlucoseSource?.isManual == true ? nil : appState.currentReading?.trendArrow
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(GlucoseText.glucose(mmol: mmol, unit: unit))
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                if let arrow, !arrow.isEmpty, arrow != "?" {
                    Text(arrow).font(.title.weight(.semibold))
                }
                Text(GlucoseText.unitLabel(unit))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(mmol < 3.9 ? Color.orange : Color.primary)
        } else {
            Text("No recent reading")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func logCarbs(_ strip: WatchStrip) -> some View {
        VStack(spacing: 12) {
            Text(strip.reason == .lowNow ? "Log fast carbs" : "Still low at recheck? Log more fast carbs")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(BackendAPI.RescueCarbPresets.options, id: \.self) { grams in
                    Button { submit(grams) } label: {
                        VStack(spacing: 2) {
                            Text("\(Int(grams))").font(.title3.weight(.bold))
                            Text("g").font(.caption2)
                        }
                        .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(.cardPrimary)
                }
            }
            HStack {
                TextField("Other amount", text: $customGrams)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
                Button("Log") {
                    if let grams = TreatingLow.customGrams(customGrams) { submit(grams) }
                }
                .disabled(TreatingLow.customGrams(customGrams) == nil)
                .buttonStyle(.cardPrimary)
            }
            if failed {
                Text("Couldn't log the carbs. Try again.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .disabled(isSubmitting)
        .opacity(isSubmitting ? 0.5 : 1)
    }

    /// Claims the in-flight slot before the request, then closes on success so the banner shows the new state.
    private func submit(_ grams: Double) {
        guard !isSubmitting else { return }
        isSubmitting = true
        failed = false
        Task {
            if await appState.logRescueCarbs(grams: grams) {
                dismiss()
            } else {
                isSubmitting = false
                failed = true
            }
        }
    }
}
