import SwiftUI

// MARK: - Texts

extension BackendAPI.BasalSuggestion {
    struct Card: Equatable {
        let text: String
        /// What to do so that the next nights count.
        var blockers: [String] = []
        /// Only with a dose to suggest.
        var canAccept = false
        /// Says something about the dose itself, not only about progress.
        var isAboutDose = false
    }

    private static let nightsNeeded = 3

    /// The dashboard card; nil when there is nothing to show. A dose that looks right is only on the Twin screen.
    var card: Card? {
        guard show else { return nil }
        switch verdict {
        case nil:
            return Card(text: "First, let's check your long-acting insulin. Clean nights: \(cleanNights ?? 0) of \(Self.nightsNeeded).",
                        blockers: (blockers ?? []).compactMap(Self.blockerText))
        case "RISING":
            return doseCard("rose", noNumber: "You had a low recently, so a higher dose is not suggested.")
        case "FALLING":
            return doseCard("fell", noNumber: "Your dose is already at the minimum, so a lower one can't be suggested.")
        default:
            return nil
        }
    }

    /// The Twin screen's line for a dose that holds glucose flat.
    var flatText: String? {
        guard verdict == "FLAT" else { return nil }
        return "Long-acting dose looks right (\(cleanNights ?? Self.nightsNeeded) flat nights)."
    }

    private func doseCard(_ change: String, noNumber: String) -> Card {
        let intro = "Your night glucose \(change) on \(cleanNights ?? Self.nightsNeeded) clean nights. "
        guard let currentUnits else {
            return Card(text: intro + "Your long-acting dose is logged as several injections, so no number can be suggested.",
                        isAboutDose: true)
        }
        guard let proposedUnits else { return Card(text: intro + noNumber, isAboutDose: true) }
        let current = String(format: "%g", currentUnits)
        return Card(text: intro + "Consider \(proposedUnits) U of long-acting insulin instead of \(current) U.",
                    canAccept: true, isAboutDose: true)
    }

    private static func blockerText(_ code: String) -> String? {
        switch code {
        case "late_meal_or_dose": return "Finish eating and correcting at least 5 hours before morning."
        case "activity": return "No activity in the evening."
        case "sensor_gap": return "Keep the sensor on all night."
        case "sick": return "Nights when you are sick don't count."
        case "no_basal_dose": return "Log your long-acting dose."
        default: return nil
        }
    }
}

extension BackendAPI.BasalSuggestion.Night {
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    private static let input = formatter("yyyy-MM-dd")
    private static let output = formatter("MMM d")

    /// "Dec 19", the evening the night began on.
    var dateText: String {
        Self.input.date(from: date).map(Self.output.string) ?? date
    }

    /// "6.0 → 10.0 mmol/L in 11 h"
    func changeText(unit: String) -> String {
        let isMgdl = GlucoseUnit.isMgdl(unit)
        func value(_ mmol: Double) -> String {
            String(format: isMgdl ? "%.0f" : "%.1f", GlucoseUnit.fromMmol(mmol, displayUnit: unit))
        }
        return "\(value(startMmol)) → \(value(endMmol)) \(isMgdl ? "mg/dL" : "mmol/L") in \(String(format: "%g", hours)) h"
    }

    var verdictText: String {
        switch verdict {
        case "FLAT": return "Flat"
        case "RISING": return "Rose"
        case "FALLING": return "Fell"
        default: return "—"
        }
    }
}

// MARK: - Model

@MainActor
final class BasalSuggestionModel: ObservableObject {
    enum Choice { case accept, dismiss }

    enum Outcome: Equatable {
        case done
        /// 409 with the server's reason; the newest suggestion is loaded.
        case refused(String)
        case failed
        /// No dose to accept, or another answer is on its way.
        case ignored
    }

    @Published private(set) var suggestion: BackendAPI.BasalSuggestion?
    @Published private(set) var isBusy = false

    private let fetch: () async throws -> BackendAPI.BasalSuggestion
    private let accept: () async throws -> Void
    private let dismiss: () async throws -> Void
    /// Only the newest load may write its result.
    private var generation = 0

    init(fetch: @escaping () async throws -> BackendAPI.BasalSuggestion = { try await BackendAPI.fetchBasalSuggestion() },
         accept: @escaping () async throws -> Void = { try await BackendAPI.acceptBasalSuggestion() },
         dismiss: @escaping () async throws -> Void = { try await BackendAPI.dismissBasalSuggestion() }) {
        self.fetch = fetch
        self.accept = accept
        self.dismiss = dismiss
    }

    /// Any failure (the feature is off, an older backend, no network) shows nothing: old advice may no longer hold.
    func load() async {
        generation += 1
        let mine = generation
        let loaded = try? await fetch()
        guard mine == generation else { return }
        suggestion = loaded
    }

    func clear() {
        generation += 1
        suggestion = nil
    }

    /// Records the answer; no dose is changed by it.
    func answer(_ choice: Choice) async -> Outcome {
        guard !isBusy, let card = suggestion?.card, choice == .dismiss || card.canAccept else { return .ignored }
        isBusy = true
        defer { isBusy = false }
        do {
            switch choice {
            case .accept: try await accept()
            case .dismiss: try await dismiss()
            }
        } catch {
            guard let reason = BackendAPI.conflictReason(error) else { return .failed }
            await load()
            return .refused(reason)
        }
        await load()
        return .done
    }
}

// MARK: - Dashboard card

/// Progress of the long-acting insulin check, or the dose it suggests.
struct BasalSuggestionCard: View {
    @ObservedObject var model: BasalSuggestionModel

    var body: some View {
        if let card = model.suggestion?.card {
            VStack(alignment: .leading, spacing: 10) {
                Label("Long-acting insulin", systemImage: "moon.stars")
                    .font(.subheadline.weight(.semibold))
                Text(card.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(card.blockers, id: \.self) { line in
                    Label(line, systemImage: "circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    button("Not now", .dismiss)
                        .buttonStyle(.cardOutline)
                    if card.canAccept {
                        button("Got it", .accept)
                            .buttonStyle(CardButtonStyle(isPrimary: true, color: .indigo))
                    }
                }
                .disabled(model.isBusy)
                if card.isAboutDose {
                    Text("Check with your doctor before changing a dose.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.indigo.opacity(0.45), lineWidth: 1))
        }
    }

    private func button(_ title: String, _ choice: BasalSuggestionModel.Choice) -> some View {
        Button {
            Task { await answer(choice) }
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
    }

    private func answer(_ choice: BasalSuggestionModel.Choice) async {
        switch await model.answer(choice) {
        case .refused(let reason): BannerCenter.shared.show(.warning, reason)
        case .failed: BannerCenter.shared.show(.error, "Could not save your choice.")
        case .done, .ignored: break
        }
    }
}

// MARK: - Twin screen

/// The clean nights behind the long-acting insulin check; empty while there are none.
struct BasalNightsCard: View {
    let suggestion: BackendAPI.BasalSuggestion?

    @EnvironmentObject private var appState: AppState

    var body: some View {
        if let suggestion, let nights = suggestion.nights, !nights.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Long-acting insulin")
                    .font(.headline)
                if let flat = suggestion.flatText {
                    Text(flat)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(nights) { night in
                    HStack {
                        Text(night.dateText)
                        Text(night.verdictText)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(night.changeText(unit: appState.preferredGlucoseUnit))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .dashboardCard()
        }
    }
}
