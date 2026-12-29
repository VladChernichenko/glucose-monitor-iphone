import SwiftUI

// MARK: - Grid cells

/// One value of the coefficients grid: what it is now, or what Apply turns it into.
struct CoefficientCell: Equatable {
    enum Kind { case changed, same, noData }
    let text: String
    let kind: Kind

    static let noData = CoefficientCell(text: "no data", kind: .noData)

    /// "current → proposed" when the two differ at the shown precision, one value otherwise.
    static func make(current: Double?, proposed: Double?, format: String) -> CoefficientCell {
        let now = current.map { String(format: format, $0) }
        let next = proposed.map { String(format: format, $0) }
        if let next, next != now { return CoefficientCell(text: "\(now ?? "—") → \(next)", kind: .changed) }
        guard let now else { return .noData }
        return CoefficientCell(text: now, kind: .same)
    }
}

extension BackendAPI.IsfMealWindowSuggestion.WindowProposal {
    var isfCell: CoefficientCell {
        .make(current: currentIsf, proposed: hasIsfProposal ? proposedIsf : nil, format: "%.2f")
    }

    var carbCoefficientCell: CoefficientCell {
        .make(current: currentCsf, proposed: hasRatioProposal ? proposedCsf : nil, format: "%.2f")
    }

    /// Grams per unit is calculated from the other two, so it changes when either of them does.
    var carbRatioCell: CoefficientCell {
        let applies = hasIsfProposal || hasRatioProposal
        return .make(current: currentGramsPerUnit ?? (applies ? nil : impliedGramsPerUnit),
                     proposed: impliedGramsPerUnit, format: "%.1f")
    }
}

extension BackendAPI.IsfMealWindowSuggestion {
    /// Why Apply is disabled; nil when nothing blocks it.
    var applyBlockedText: String? {
        switch applyBlockedReason {
        case nil: return nil
        case "verification": return "Apply is available after the current check ends."
        case "decision": return "Decide on the previous change first."
        case "basal_first": return "Check your long-acting insulin first."
        default: return "Apply is not available right now."
        }
    }
}

/// ISF, carb coefficient and carb ratio for all four meal windows.
struct CoefficientsGrid: View {
    let windows: [BackendAPI.IsfMealWindowSuggestion.WindowProposal]

    var body: some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 8) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(["ISF", "Carb coef.", "Carb ratio g/U"], id: \.self) { title in
                    Text(title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            ForEach(windows) { window in
                Divider()
                GridRow {
                    Text(window.displayName)
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    cell(window.isfCell)
                    cell(window.carbCoefficientCell)
                    cell(window.carbRatioCell)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func cell(_ value: CoefficientCell) -> some View {
        Text(value.text)
            .font(.caption.monospacedDigit().weight(value.kind == .changed ? .semibold : .regular))
            .foregroundStyle(value.kind == .changed ? AnyShapeStyle(Color.purple)
                             : value.kind == .same ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

// MARK: - Verification

extension BackendAPI.GlucoseCalculationsResponse.CoefficientsVerification {
    static let noteText = "Verifying new coefficients"

    /// The backend's `active`. Without a status (an older backend) it is ended on device too, since a cached
    /// response outlives its window. A running check is not: `verifiedUntil` is server time without a zone,
    /// so in another zone the note would end hours early.
    func isActive(at now: Date) -> Bool {
        active && (status == "RUNNING" || now < (verifiedUntil ?? .distantFuture))
    }

    /// "Applied 1 day ago. ... for 2 more days."; nil outside the window or without its dates.
    func cardText(at now: Date) -> String? {
        guard isActive(at: now), let acceptedAt, let verifiedUntil else { return nil }
        let day: TimeInterval = 86_400
        let ago = max(0, Int(now.timeIntervalSince(acceptedAt) / day))
        let left = max(1, Int((verifiedUntil.timeIntervalSince(now) / day).rounded(.up)))
        let applied = ago == 0 ? "Applied today" : "Applied \(ago) day\(ago == 1 ? "" : "s") ago"
        return "\(applied). The forecast is shown with this note for \(left) more day\(left == 1 ? "" : "s")."
    }
}

// MARK: - Twin screen

enum TwinCoefficientsText {
    static func accuracy(_ rate: BackendAPI.AssistantHitRate?) -> String {
        guard let rate else { return "—" }
        guard rate.isSettled, let percent = rate.percent else {
            return "Learning · \(rate.checks) of \(rate.minChecks ?? BackendAPI.AssistantHitRate.defaultMinChecks) checks"
        }
        return "\(Int(percent.rounded()))% · \(rate.checks) checks"
    }
}

@MainActor
final class TwinCoefficientsModel: ObservableObject {
    enum ApplyOutcome: Equatable {
        case applied
        /// 409 with the server's reason; nothing was written and the newest suggestion is loaded.
        case refused(String)
        case failed
        /// Nothing to apply, or another answer is on its way.
        case ignored
    }

    @Published private(set) var suggestion: BackendAPI.IsfMealWindowSuggestion?
    @Published private(set) var loadFailed = false
    @Published private(set) var isBusy = false

    private let fetch: () async throws -> BackendAPI.IsfMealWindowSuggestion
    private let accept: (_ proposalToken: String?) async throws -> Void

    init(fetch: @escaping () async throws -> BackendAPI.IsfMealWindowSuggestion = { try await BackendAPI.fetchIsfMealWindowSuggestion() },
         accept: @escaping (_ proposalToken: String?) async throws -> Void = { try await BackendAPI.acceptIsfMealWindowSuggestion(proposalToken: $0) }) {
        self.fetch = fetch
        self.accept = accept
    }

    /// Whether there is a proposal to write and nothing blocks it; the banner's `show`, cadence and morning
    /// rule don't matter here.
    var canApply: Bool {
        !isBusy && suggestion?.applyBlockedReason == nil && suggestion?.proposalLines.isEmpty == false
    }

    /// Always the newest recalculation: proposals are not stored until accepted.
    func load() async {
        do {
            suggestion = try await fetch()
            loadFailed = false
        } catch {
            suggestion = nil
            loadFailed = true
        }
    }

    /// `onRefused` reloads what else may explain a refusal; Apply stays disabled until it ends.
    func apply(onRefused: () async -> Void = {}) async -> ApplyOutcome {
        guard canApply else { return .ignored }
        isBusy = true
        defer { isBusy = false }
        do {
            try await accept(suggestion?.proposalToken)
        } catch {
            guard let reason = BackendAPI.conflictReason(error) else { return .failed }
            await load()
            await onRefused()
            return .refused(reason)
        }
        await load()
        return .applied
    }
}

/// Opened by the "Twin" pill in the chat header: the suggested coefficients, available at any time.
struct TwinCoefficientsView: View {
    let hitRate: BackendAPI.AssistantHitRate?

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = TwinCoefficientsModel()
    @StateObject private var basalModel = BasalSuggestionModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VerificationVerdictCard {
                    await model.load()
                    await basalModel.load()
                }
                if let text = appState.calculations?.coefficientsVerification?.cardText(at: Date()) {
                    verificationCard(text)
                }
                coefficientsCard
                BasalNightsCard(suggestion: basalModel.suggestion,
                                // Apply waits for this check, so say what it needs even without its data.
                                showsNeeds: basalModel.loadFailed && model.suggestion?.applyBlockedReason == "basal_first")
                HStack {
                    Text("Forecast accuracy (14 days)")
                    Spacer()
                    Text(TwinCoefficientsText.accuracy(hitRate))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.subheadline)
                .padding()
                .dashboardCard()
            }
            .padding()
        }
        .background(DashboardTheme.background.ignoresSafeArea())
        .navigationTitle("Twin")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .task { await model.load() }
        .task { await basalModel.load() }
        .bannerHost()
    }

    private func verificationCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(BackendAPI.GlucoseCalculationsResponse.CoefficientsVerification.noteText,
                  systemImage: "checkmark.shield")
                .font(.subheadline.weight(.semibold))
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.yellow.opacity(0.5), lineWidth: 1))
    }

    private var coefficientsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Suggested coefficients")
                .font(.headline)
            if let suggestion = model.suggestion {
                CoefficientsGrid(windows: suggestion.allWindowsOrdered)
                Button {
                    Task { await apply() }
                } label: {
                    Text("Apply")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(isPrimary: true, color: .purple))
                .disabled(!model.canApply)
                if let blocked = suggestion.applyBlockedText {
                    Text(blocked)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if suggestion.proposalLines.isEmpty {
                    Text("Nothing to apply right now.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Carb ratio is calculated from ISF and carb coefficient.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else if model.loadFailed {
                Text("Could not load the coefficients.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Try again") { Task { await model.load() } }
                    .buttonStyle(.cardOutline)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .dashboardCard()
    }

    private func apply() async {
        switch await model.apply(onRefused: { await basalModel.load() }) {
        case .applied:
            BannerCenter.shared.show(.success, "Coefficients applied.")
            await appState.coefficientsApplied()
        case .refused(let reason): BannerCenter.shared.show(.warning, reason)
        case .failed: BannerCenter.shared.show(.error, "Could not apply suggestion.")
        case .ignored: break
        }
    }
}
