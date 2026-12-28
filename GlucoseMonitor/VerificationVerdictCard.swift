import SwiftUI

// MARK: - Verdict

extension BackendAPI.GlucoseCalculationsResponse.CoefficientsVerification {
    /// Defaults key holding the id of the last closed result that was on screen.
    static let shownResultKey = "gm_shown_coefficients_result_id"

    var awaitsDecision: Bool { status == "AWAITING_DECISION" }

    /// What the check found; nil when there is nothing to tell. Numbers the backend did not send are left out.
    var verdictText: String? {
        switch status {
        case "AWAITING_DECISION": return hypoTriggered == true ? moreLowsText : worseText
        case "CLOSED_KEPT":
            // Kept by the user after more lows or a worse forecast: they have read it already.
            guard hypoTriggered != true else { return nil }
            switch verdict {
            case "BETTER": return "New coefficients checked: the forecast got more accurate."
            case "SAME": return "New coefficients checked: no noticeable difference."
            case "NOT_ENOUGH_DATA": return "Not enough data to check. New coefficients are kept."
            default: return nil
            }
        default: return nil
        }
    }

    private var moreLowsText: String {
        guard let hypoBefore, let hypoAfter else { return "More lows since the change." }
        return "More lows since the change: \(hypoAfter), against \(hypoBefore) before."
    }

    private var worseText: String {
        guard verdict == "WORSE" else { return "Decide whether to keep the new coefficients." }
        var text = "The forecast got less accurate"
        if let errorNewMmol, let errorOldMmol {
            text += String(format: ": %.1f vs %.1f mmol/L", errorNewMmol, errorOldMmol)
            if let comparedPairs { text += " over \(comparedPairs) meals and doses" }
        }
        return text + "."
    }

    /// A decision stays until it is answered; a closed result is announced once.
    func shouldShowVerdict(in defaults: UserDefaults) -> Bool {
        guard verdictText != nil else { return false }
        if awaitsDecision { return true }
        guard let id else { return false }
        return defaults.string(forKey: Self.shownResultKey) != id.uuidString
    }

    func markVerdictShown(in defaults: UserDefaults) {
        guard !awaitsDecision, verdictText != nil, let id else { return }
        defaults.set(id.uuidString, forKey: Self.shownResultKey)
    }
}

// MARK: - Answer

@MainActor
final class VerificationDecisionModel: ObservableObject {
    enum Choice { case restore, keep }

    @Published private(set) var isBusy = false

    private let restore: () async throws -> Void
    private let keep: () async throws -> Void

    init(restore: @escaping () async throws -> Void = { try await BackendAPI.restoreCoefficients() },
         keep: @escaping () async throws -> Void = { try await BackendAPI.keepCoefficients() }) {
        self.restore = restore
        self.keep = keep
    }

    /// True when the server has an answer and `reload` ran; the buttons stay busy until it ends.
    /// 409 means it was answered already, so there is only the reload left to do.
    func answer(_ choice: Choice, reload: () async -> Void) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            switch choice {
            case .restore: try await restore()
            case .keep: try await keep()
            }
        } catch GlucoseMonitorAPI.APIError.httpStatus(409, _) {
        } catch {
            return false
        }
        await reload()
        return true
    }
}

// MARK: - Card

/// The result of the check of newly accepted coefficients, on the dashboard and the Twin screen.
struct VerificationVerdictCard: View {
    /// What the hosting screen reloads after an answer, besides the forecast.
    var onAnswered: () async -> Void = {}

    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = VerificationDecisionModel()
    /// Keeps a closed result up for as long as this card lives, although it is already marked as shown.
    @State private var onScreenId: UUID?

    var body: some View {
        if let result = appState.calculations?.coefficientsVerification, let text = result.verdictText,
           (result.id != nil && result.id == onScreenId) || result.shouldShowVerdict(in: .standard) {
            card(result, text)
                // Only an app in front has shown it to anyone.
                .task(id: "\(result.id?.uuidString ?? "") \(result.status ?? "") \(scenePhase == .active)") {
                    guard scenePhase == .active else { return }
                    onScreenId = result.id
                    result.markVerdictShown(in: .standard)
                }
        }
    }

    private func card(_ result: BackendAPI.GlucoseCalculationsResponse.CoefficientsVerification,
                      _ text: String) -> some View {
        let tint: Color = result.awaitsDecision ? .orange : .purple
        return VStack(alignment: .leading, spacing: 10) {
            Label("Coefficient check", systemImage: result.awaitsDecision ? "exclamationmark.shield" : "checkmark.shield")
                .font(.subheadline.weight(.semibold))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if result.awaitsDecision {
                HStack(spacing: 10) {
                    button("Restore previous", .restore)
                        .buttonStyle(CardButtonStyle(isPrimary: true, color: .purple))
                    button("Keep new", .keep)
                        .buttonStyle(.cardOutline)
                }
                .disabled(model.isBusy)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 1))
    }

    private func button(_ title: String, _ choice: VerificationDecisionModel.Choice) -> some View {
        Button {
            Task { await answer(choice) }
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
    }

    private func answer(_ choice: VerificationDecisionModel.Choice) async {
        guard !model.isBusy else { return }
        let answered = await model.answer(choice) {
            await appState.coefficientsApplied()
            await onAnswered()
        }
        if !answered { BannerCenter.shared.show(.error, "Could not save your choice.") }
    }
}
