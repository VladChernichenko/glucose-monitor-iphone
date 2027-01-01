import SwiftUI

/// Wording for the sick-mode views. Pure, so it is unit-tested. Never dosing advice.
enum SickModeText {
    static let ketoneHint = "Check ketones if you can."
    static let helpLine = "Vomiting, fast breathing, or highs that will not come down are reasons to get medical help."
    static let pickerLevels: [SickSeverity] = SickSeverity.allCases.filter(\.selectable)

    static func name(_ s: SickSeverity) -> String {
        switch s {
        case .mild: return "mild"
        case .moderate: return "moderate"
        case .severe: return "severe"
        case .severeUnresponsive: return "severe, not responding"
        case .unknown: return "unknown level"
        }
    }

    /// Fixed per-level ISF change, used where the server status is not at hand (picker, step-up question).
    static func isfPercent(_ s: SickSeverity) -> Int {
        switch s {
        case .mild: return -15
        case .moderate: return -30
        case .severe: return -50
        case .severeUnresponsive: return -60
        case .unknown: return 0
        }
    }

    private static func basalPercent(_ s: SickSeverity) -> Int {
        switch s {
        case .mild: return 0
        case .moderate: return 15
        case .severe, .severeUnresponsive: return 30
        case .unknown: return 0
        }
    }

    private static func signed(_ n: Int) -> String {
        n < 0 ? "−\(-n)%" : "+\(n)%"
    }

    /// "Sick · moderate · day 2"
    static func title(_ s: SickModeStatus) -> String {
        var parts = ["Sick"]
        if let sev = s.severity, sev != .unknown { parts.append(name(sev)) }
        if let day = s.dayNumber { parts.append("day \(day)") }
        return parts.joined(separator: " · ")
    }

    /// "ISF −30% · basal need +15%"
    static func detail(_ s: SickModeStatus) -> String {
        var parts: [String] = []
        if let isf = s.isfPercent { parts.append("ISF \(signed(isf))") }
        if let basal = s.basalNeedPercent { parts.append("basal need \(signed(basal))") }
        return parts.joined(separator: " · ")
    }

    static func symptoms(_ s: SickSeverity) -> String {
        let effect = "(ISF \(signed(isfPercent(s))), basal need \(signed(basalPercent(s))))"
        switch s {
        case .mild: return "Runny nose, mild cold, no fever \(effect)"
        case .moderate: return "Fever 37.5–38.5 °C, body aches \(effect)"
        case .severe: return "Fever above 38.5 °C, infection \(effect)"
        case .severeUnresponsive: return "Severe, not responding \(effect)"
        // Never offered in a picker, so never shown; no effect is claimed for a level the app doesn't know.
        case .unknown: return "Unknown level"
        }
    }

    static func stepUpQuestion(_ to: SickSeverity?) -> String {
        guard let to else { return "" }
        // A level this app doesn't know: ask without naming it or its effect.
        if to == .unknown { return "Treat this as more severe illness?" }
        let level = to == .severeUnresponsive ? "severe illness, not responding" : "\(name(to)) illness"
        return "Treat this as \(level)? (ISF \(signed(isfPercent(to))))"
    }

    static func keepTitle(_ current: SickSeverity?) -> String {
        let known = current.flatMap { level -> String? in level == .unknown ? nil : name(level) }
        return "Keep \(known ?? "current")"
    }

    static func sinceTitle(_ s: SickSince) -> String {
        switch s {
        case .now: return "Now"
        case .thisMorning: return "This morning"
        case .yesterday: return "Yesterday"
        }
    }
}

private struct SickCardBackground: ViewModifier {
    let tint: Color
    func body(content: Content) -> some View {
        content
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(0.4), lineWidth: 1))
    }
}

private extension View {
    func sickCard(_ tint: Color = .orange) -> some View { modifier(SickCardBackground(tint: tint)) }
}

/// Active state: title, detail and [Change] / [End].
struct SickModeCard: View {
    let status: SickModeStatus
    let isBusy: Bool
    let onChange: () -> Void
    let onEnd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SickModeText.title(status)).font(.subheadline.bold())
            let detail = SickModeText.detail(status)
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Change", action: onChange).buttonStyle(.cardOutline)
                Button("End", role: .destructive, action: onEnd).buttonStyle(.cardOutline)
            }
            .disabled(isBusy)
        }
        .sickCard()
    }
}

/// Off state: a small "Log I've fallen ill" row.
struct SickModeEntry: View {
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            // Styled to match the dashboard's Actions list rows.
            HStack {
                Label("Log I've fallen ill", systemImage: "thermometer.medium")
                    .font(.subheadline)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .foregroundColor(.primary)
        }
        .buttonStyle(.plain)
    }
}

/// Morning question: [Yes, same] [Change] [No].
struct StillSickPrompt: View {
    let isBusy: Bool
    let onSame: () -> Void
    let onChange: () -> Void
    let onNo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Still sick?").font(.subheadline.bold())
            HStack {
                Button("Yes, same", action: onSame)
                Button("Change", action: onChange)
                Button("No", action: onNo)
            }
            .buttonStyle(.cardOutline)
            .disabled(isBusy)
        }
        .sickCard()
    }
}

/// Step-up proposal after a stubborn high. With no target level it is a hint only, answered with [OK].
struct SickStepUpCard: View {
    let stepUp: SickModeStatus.StepUp
    let currentSeverity: SickSeverity?
    let isBusy: Bool
    let onDecide: (_ accept: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stubborn high").font(.subheadline.bold())
            Text("Glucose is not coming down as expected.").font(.footnote)
            if stepUp.toSeverity != nil {
                Text(SickModeText.stepUpQuestion(stepUp.toSeverity)).font(.footnote)
            }
            Text(SickModeText.ketoneHint).font(.footnote)
            if stepUp.showHelpLine {
                Text(SickModeText.helpLine).font(.footnote).foregroundStyle(.red)
            }
            HStack {
                if stepUp.toSeverity != nil {
                    Button("Yes, raise") { onDecide(true) }
                    Button(SickModeText.keepTitle(currentSeverity)) { onDecide(false) }
                } else {
                    Button("OK") { onDecide(false) }
                }
            }
            .buttonStyle(.cardOutline)
            .disabled(isBusy)
        }
        .sickCard(.red)
    }
}

/// Start ("Since when?" shown) or change (severity only) sheet.
struct SickSeverityPicker: View {
    enum Mode { case start, change }

    let mode: Mode
    let initial: SickSeverity?
    let onConfirm: (_ severity: SickSeverity, _ since: SickSince) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var severity: SickSeverity
    @State private var since: SickSince = .now

    init(mode: Mode, initial: SickSeverity?, onConfirm: @escaping (SickSeverity, SickSince) -> Void) {
        self.mode = mode
        self.initial = initial
        self.onConfirm = onConfirm
        _severity = State(initialValue: Self.initialSelection(mode: mode, current: initial))
    }

    /// The level the picker opens on. Changing from the unselectable top level opens on `.severe`
    /// (the nearest selectable one), never on `.mild`, so a hasty "Save" cannot cut the dose
    /// adjustment from -60% to -15%.
    static func initialSelection(mode: Mode, current: SickSeverity?) -> SickSeverity {
        guard mode == .change, let current else { return .mild }
        return current.selectable ? current : .severe
    }

    /// Changing to the level already in force is a no-op, so Save is off for it. The unselectable top
    /// level can never be the selection, so Save stays on with `.severe` preselected (a step down).
    static func canSave(mode: Mode, current: SickSeverity?, selection: SickSeverity) -> Bool {
        mode == .start || selection != current
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(mode == .start ? "How sick are you?" : "Change level").font(.headline)
            VStack(spacing: 8) {
                ForEach(SickModeText.pickerLevels, id: \.self) { level in
                    levelRow(level)
                }
            }
            if mode == .start {
                HStack(spacing: 6) {
                    ForEach([SickSince.now, .thisMorning, .yesterday], id: \.self) { option in
                        MiniChoice(title: SickModeText.sinceTitle(option), isSelected: since == option) { since = option }
                    }
                }
            }
            MiniWindowButtons(confirm: mode == .start ? "Start" : "Save", icon: "checkmark.circle.fill",
                              isEnabled: Self.canSave(mode: mode, current: initial, selection: severity),
                              onCancel: { dismiss() }) {
                onConfirm(severity, since)
                dismiss()
            }
        }
        .miniWindow(height: mode == .start ? 455 : 405)
    }

    private func levelRow(_ level: SickSeverity) -> some View {
        let isSelected = level == severity
        return Button { severity = level } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(SickModeText.name(level).capitalized).font(.subheadline.weight(.semibold))
                    Text(SickModeText.symptoms(level)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? DashboardTheme.line : Color.secondary.opacity(0.4))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(DashboardTheme.line.opacity(isSelected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? DashboardTheme.line : Color.secondary.opacity(0.4)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Dashboard glue: picks which card to show and maps buttons to the AppState commands.
struct SickModeSection: View {
    @ObservedObject var appState: AppState
    @State private var pickerMode: SickSeverityPicker.Mode?
    @State private var isBusy = false

    var body: some View {
        content
            .sheet(item: Binding(get: { pickerMode.map(PickerRequest.init) }, set: { pickerMode = $0?.mode })) { request in
                SickSeverityPicker(mode: request.mode, initial: appState.sickMode?.severity) { severity, since in
                    run {
                        if request.mode == .start {
                            await appState.startSickMode(severity, since: since)
                        } else {
                            await appState.changeSickSeverity(severity)
                        }
                    }
                }
            }
    }

    private struct PickerRequest: Identifiable {
        let mode: SickSeverityPicker.Mode
        var id: Int { mode == .start ? 0 : 1 }
    }

    @ViewBuilder private var content: some View {
        let fromCache = appState.calculationsFromCache
        if let status = appState.sickMode, status.active {
            if !fromCache, let stepUp = status.stepUp {
                SickStepUpCard(stepUp: stepUp, currentSeverity: status.severity, isBusy: isBusy) { accept in
                    run { await appState.decideSickStepUp(accept: accept) }
                }
            } else if !fromCache, status.confirmationDue {
                StillSickPrompt(isBusy: isBusy,
                                onSame: { run { await appState.confirmStillSick() } },
                                onChange: { pickerMode = .change },
                                onNo: { run { await appState.endSickMode(reason: "MORNING_NO") } })
            } else {
                SickModeCard(status: status, isBusy: isBusy || fromCache,
                             onChange: { pickerMode = .change },
                             onEnd: { run { await appState.endSickMode(reason: "USER") } })
            }
        } else if !fromCache {
            SickModeEntry { pickerMode = .start }
        }
    }

    private func run(_ command: @escaping () async -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            await command()
            isBusy = false
        }
    }
}
