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
        case nil: return progressCard
        case "RISING":
            return doseCard("rose", noNumber: "You had a low recently, so a higher dose is not suggested.")
        case "FALLING":
            return doseCard("fell", noNumber: "Your dose is already at the minimum, so a lower one can't be suggested.")
        default:
            return nil
        }
    }

    /// The Twin screen says where the check stands at any time, also while the dashboard card is hidden.
    var twinCard: Card? {
        if let card { return card }
        switch verdict {
        case nil: return progressCard
        case "FLAT": return Card(text: "Long-acting dose looks right (\(cleanNights ?? Self.nightsNeeded) flat nights).")
        // Hidden after an answer. `proposedUnits` is null then whatever the reason, so none is named.
        case "RISING": return answeredCard("rose")
        case "FALLING": return answeredCard("fell")
        default: return nil
        }
    }

    /// What a night needs to count.
    static let cleanNightNeeds = ["late_meal_or_dose", "activity", "sensor_gap", "no_basal_dose"].compactMap(blockerText)

    private var progressCard: Card {
        let known = (blockers ?? []).compactMap(Self.blockerText)
        let nothingToSay = known.isEmpty && (nights ?? []).isEmpty
        let intro = stage == "COEFFICIENTS" ? "" : "First, let's check your long-acting insulin. "
        return Card(text: intro + "Clean nights: \(cleanNights ?? 0) of \(Self.nightsNeeded).",
                    blockers: nothingToSay ? Self.cleanNightNeeds : known)
    }

    private func answeredCard(_ change: String) -> Card {
        Card(text: changeText(change) + "You have answered this suggestion. It can come back 3 days after your answer.",
             isAboutDose: true)
    }

    private func changeText(_ change: String) -> String {
        "Your night glucose \(change) on \(cleanNights ?? Self.nightsNeeded) clean nights. "
    }

    private func doseCard(_ change: String, noNumber: String) -> Card {
        let intro = changeText(change)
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
    @Published private(set) var loadFailed = false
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
        loadFailed = loaded == nil
    }

    func clear() {
        generation += 1
        suggestion = nil
        loadFailed = false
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
                BasalNeedsList(lines: card.blockers)
                HStack(spacing: 10) {
                    button("Not now", .dismiss)
                        .buttonStyle(.cardOutline)
                    if card.canAccept {
                        button("Got it", .accept)
                            .buttonStyle(CardButtonStyle(isPrimary: true, color: .indigo))
                    }
                }
                .disabled(model.isBusy)
                if card.isAboutDose { BasalDoctorNote() }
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

private struct BasalNeedsList: View {
    let lines: [String]

    var body: some View {
        ForEach(lines, id: \.self) { line in
            Label(line, systemImage: "circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BasalDoctorNote: View {
    var body: some View {
        Text("Check with your doctor before changing a dose.")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Twin screen

/// Where the long-acting insulin check stands and the clean nights behind it; empty while the feature is off.
struct BasalNightsCard: View {
    let suggestion: BackendAPI.BasalSuggestion?
    /// The check could not be loaded but something waits for it.
    let showsNeeds: Bool

    @EnvironmentObject private var appState: AppState

    var body: some View {
        if suggestion?.twinCard != nil || showsNeeds {
            VStack(alignment: .leading, spacing: 8) {
                Text("Long-acting insulin")
                    .font(.headline)
                if let card = suggestion?.twinCard {
                    line(card.text)
                    BasalNeedsList(lines: card.blockers)
                    ForEach(suggestion?.nights ?? []) { row($0) }
                    if card.isAboutDose { BasalDoctorNote() }
                } else {
                    line("Could not load your nights. For a night to count:")
                    BasalNeedsList(lines: BackendAPI.BasalSuggestion.cleanNightNeeds)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .dashboardCard()
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ night: BackendAPI.BasalSuggestion.Night) -> some View {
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
