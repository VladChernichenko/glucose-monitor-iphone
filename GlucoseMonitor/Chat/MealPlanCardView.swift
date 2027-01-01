import Charts
import SwiftUI

/// What a plan card can do; wired to `ChatViewModel` by the overlay.
struct MealPlanActions {
    let isBusy: Bool
    /// An older PLANNED card (a newer plan exists) or SUPERSEDED: shown as replaced, no actions.
    let isReplaced: Bool
    let onTook: (_ doseUnits: Double, _ pauseMinutes: Int) -> Void
    /// Eating (TOOK) or eating without insulin (PLANNED); `ateAt` nil = now.
    let onEat: (_ macros: BackendAPI.MealMacros?, _ ateAt: Date?) -> Void
    let onSkip: () -> Void
    let onReplan: ([BackendAPI.MealPlanItem]) -> Void
    /// Another total weight for a dosed plan that is not eaten yet.
    var onPortion: (_ grams: Double) -> Void = { _ in }
    /// History banner (Task 22): answer state and the three things the user can do with it.
    var bannerState: HistoryBannerState = .initial
    var onChooseDose: (_ units: Double) -> Void = { _ in }
    var onConfirmRed: () -> Void = {}
    var onBannerBack: () -> Void = {}
    /// The forecast for a dose being typed; nil when it could not be fetched. Writes nothing.
    var onPreviewDose: (_ units: Double) async -> BackendAPI.DoseRecheck? = { _ in nil }
    /// Rapid insulin still active right now, to say so on a plan that has not been dosed yet.
    var activeInsulinUnits: Double?
}

/// Meal prep plan card (spec screens 3, 4, 11): macros with ranges, dose, pause, forecast with cone,
/// pattern label and Took it / Edit / Not eating; after Took a countdown to Eating now, amber when the
/// meal was never logged. Re-evaluated every second, so expiry, countdown and amber need no re-render.
struct MealPlanCardView: View {
    let card: MealPlanCard
    let unit: String
    let actions: MealPlanActions

    @State private var showReplan = false
    @State private var showPortion = false
    @State private var showLateTime = false
    @State private var question: CardQuestion?
    @State private var showDoseEntry = false
    @State private var showEarlier = false
    @State private var doseText = ""
    /// The re-forecast of the typed dose; `recheck` nil = the request failed.
    @State private var preview: (units: Double, recheck: BackendAPI.DoseRecheck?)?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(now: context.date)
        }
        .sheet(isPresented: $showDoseEntry) { doseSheet }
        .sheet(isPresented: $showEarlier) {
            EarlierMealSheet { picked in
                let now = Date()
                actions.onEat(nil, MealPlanRules.ateAtToSend(
                    picked: MealPlanRules.earlierMealTime(picked: picked, now: now),
                    lower: MealPlanRules.ateAtLowerBound(card.payload, now: now), now: now))
            }
        }
        .sheet(isPresented: $showReplan) {
            MealWeightSheet(items: replanSeed, grams: totalGrams) { actions.onReplan($0) }
        }
        .sheet(isPresented: $showPortion) {
            MealWeightSheet(items: replanSeed, grams: totalGrams, confirm: "Save", dose: card.payload.doseUnits,
                            dosedGrams: card.payload.dosedGrams ?? totalGrams) {
                actions.onPortion($0.compactMap(\.grams).reduce(0, +))
            }
        }
        .sheet(isPresented: $showLateTime) {
            let p = card.payload
            EarlierMealSheet(initial: MealPlanRules.lateMealDefault(p, now: Date())) { picked in
                let now = Date()
                actions.onEat(nil, MealPlanRules.ateAtToSend(
                    picked: MealPlanRules.earlierMealTime(picked: picked, now: now),
                    lower: MealPlanRules.ateAtLowerBound(p, now: now), now: now))
            }
        }
        .sheet(item: $question) { ConfirmSheet(question: $0) }
    }

    /// Every button that acts at once asks first; the others open a window that has its own confirm.
    private func ask(_ text: String, confirm: String, _ action: @escaping () -> Void) {
        hideKeyboard()
        question = CardQuestion(text: text, confirm: confirm, action: action)
    }

    private var plan: BackendAPI.MealPlan { card.plan }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let p = card.payload
        let amber = MealPlanRules.isOverdue(p, now: now)
        VStack(alignment: .leading, spacing: 10) {
            switch p.phase {
            case _ where actions.isReplaced: replacedSection
            case .took: tookSection(now: now, overdue: amber)
            case .eaten: eatenSection
            case .skipped: skippedSection
            default: plannedSection(now: now)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((amber ? Color.orange : DashboardTheme.bubble).opacity(amber ? 0.14 : 1),
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(amber ? Color.orange.opacity(0.6) : DashboardTheme.border, lineWidth: 1.5))
        .accessibilityElement(children: .contain)
    }

    // MARK: Analysis

    /// What the meal is: before the dose and, at the weight chosen since, while the pause runs.
    @ViewBuilder
    private var analysisSection: some View {
        Label("AI Nutrition Analysis", systemImage: "sparkles")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 2) {
            if let title = foodTitle {
                Text(title.prefix(1).uppercased() + title.dropFirst()).font(.title3.weight(.bold))
            }
            if let summary = summaryLine {
                Text(summary).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        macroGrid
        if let note = card.payload.labelNote {
            Text(note).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Planned

    @ViewBuilder
    private func plannedSection(now: Date) -> some View {
        let dose = AppFlavor.advice ? MealPlanRules.advisedDose(card, now: now) : nil
        let expired = MealPlanRules.isExpired(card, now: now)
        analysisSection
        if let dose {
            HStack(alignment: .firstTextBaseline) {
                Text(MealPlanRules.doseText(dose))
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                if dose > 0 {
                    Button("Change") {
                        doseText = ChatFormatting.backendNumber(dose)
                        showDoseEntry = true
                    }
                    .font(.footnote)
                    .disabled(actions.isBusy)
                }
            }
            planForecast
        } else if AppFlavor.advice, let why = MealPlanRules.noDoseExplanation(card, now: now, unit: unit) {
            // Still learning is information; every other reason for no dose is a warning.
            notice(why, learning: !plan.stale && plan.refusalCode == "FORECAST_UNRELIABLE")
        }
        if let iob = actions.activeInsulinUnits, iob >= 0.05 {
            Label(String(format: "Active insulin: %.1f U. Count it before you add a dose.", iob),
                  systemImage: "syringe")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color(red: 0.58, green: 0.8, blue: 1))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if let dose, dose > 0 {
                    actionButton("Took it", icon: "checkmark.circle.fill", style: .primary) {
                        let pause = MealPlanRules.advisedPause(card, now: now) ?? 0
                        ask("Did you take \(MealPlanRules.doseText(dose))?", confirm: "Took it") { actions.onTook(dose, pause) }
                    }
                } else if !AppFlavor.advice {
                    actionButton("Log Meal", icon: "checkmark.circle.fill", style: .primary) {
                        ask("Log this meal as eaten now?", confirm: "Log meal") { actions.onEat(nil, nil) }
                    }
                } else {
                    actionButton("Log Dose", icon: "plus.circle.fill", style: .primary) { hideKeyboard(); doseText = ""; showDoseEntry = true }
                }
                actionButton(expired ? "Re-plan" : "Edit Weight", icon: "pencil", style: .outline) { hideKeyboard(); showReplan = true }
            }
            HStack(spacing: 8) {
                actionButton("Ate earlier", icon: "clock.arrow.circlepath", style: .outline) { hideKeyboard(); showEarlier = true }
                actionButton((actions.activeInsulinUnits ?? 0) >= 0.05 ? "No extra insulin" : "Eat with no insulin",
                             icon: "fork.knife", style: .outline) {
                    ask("Log this meal as eaten now, with no insulin?", confirm: "Log meal") { actions.onEat(nil, nil) }
                }
            }
            actionButton("Not Eating", icon: nil, style: .muted) {
                ask("Cancel this meal plan?", confirm: "Not eating", actions.onSkip)
            }
        }
        .disabled(actions.isBusy)
    }

    private enum ActionStyle { case primary, outline, muted }

    private func actionButton(_ title: String, icon: String?, style: ActionStyle,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title).multilineTextAlignment(.center).minimumScaleFactor(0.8)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(style == .primary ? Color.black : DashboardTheme.line)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(style == .primary ? DashboardTheme.line : Color.secondary.opacity(style == .muted ? 0.18 : 0),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(style == .outline ? 0.4 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func notice(_ text: String, learning: Bool) -> some View {
        let color: Color = learning ? .blue : .orange
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: learning ? "info.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(color.opacity(learning ? 0 : 0.5), lineWidth: 1))
    }

    /// "139.2 g total · ~390 kcal"
    private var summaryLine: String? {
        let kcal = MacroKind.kcal(carbs: Int(plan.carbs.mid.rounded()), protein: Int(plan.protein.mid.rounded()),
                                  fat: Int(plan.fat.mid.rounded()))
        let parts = [totalMassText, kcal > 0 ? "~\(kcal) kcal" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    private var replacedSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(MealPlanRules.replacedTitle(card.payload), systemImage: "arrow.triangle.2.circlepath")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(MealPlanRules.midText(plan.carbs)) carbs \u{00B7} \(card.payload.description ?? "earlier plan")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The suggested dose's pause reason and forecast.
    @ViewBuilder
    private var planForecast: some View {
        if let reason = plan.pause?.reason, !reason.isEmpty {
            Text(reason)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let pause = plan.pause, !pause.curve.isEmpty {
            forecastChart(pause.curve, wait: pause.pauseMinutes, peak: pause.peak, low: pause.min)
        }
    }

    /// The dose the user takes instead, in a window over the chat so the keyboard does not move the plan:
    /// "Change" prefills the suggestion, "Log a dose…" starts empty. The backend records it as
    /// user-entered (doseSource) next to the advised dose.
    private var doseSheet: some View {
        let advised = AppFlavor.advice ? MealPlanRules.advisedDose(card, now: Date()) : nil
        // With a suggested dose, the edited dose keeps the plan's pause; without one it is logging only.
        let pause = (advised ?? 0) > 0 ? (MealPlanRules.advisedPause(card, now: Date()) ?? 0) : 0
        // With a suggested dose there is a forecast to show under the field, so the window is taller.
        let height: CGFloat = advised == nil ? 265 : 535
        return ScrollView {
            VStack(spacing: 14) {
                Text("Your dose").font(.headline)
                if let title = foodTitle {
                    Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    AutoFocusNumberField(text: $doseText)
                        .frame(width: 120, height: 50)
                    Text("U").foregroundStyle(.secondary)
                }
                MiniWindowButtons(confirm: "Log", icon: "plus.circle.fill", isEnabled: enteredDose != nil && !actions.isBusy,
                                  onCancel: { showDoseEntry = false }) {
                    guard let units = enteredDose else { return }
                    actions.onTook(units, pause)
                    showDoseEntry = false
                }
                if advised != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        if let units = previewUnits {
                            previewSection(units)
                        } else {
                            planForecast
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(DashboardTheme.background.ignoresSafeArea())
        .tint(DashboardTheme.line)
        .presentationDetents([.height(height)])
            // Re-forecast shortly after typing stops; a new value cancels the pending one.
            .task(id: previewUnits) {
                guard let units = previewUnits else { return }
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                let recheck = await actions.onPreviewDose(units)
                guard !Task.isCancelled else { return }
                preview = (units, recheck)
            }
        .interactiveDismissDisabled()
    }

    /// The typed dose when it differs from the suggested one on a card that shows a forecast.
    private var previewUnits: Double? {
        guard AppFlavor.advice, showDoseEntry, card.payload.phase != .took, let units = enteredDose,
              let advised = MealPlanRules.advisedDose(card, now: Date()), abs(units - advised) > 0.001 else { return nil }
        return units
    }

    @ViewBuilder
    private func previewSection(_ units: Double) -> some View {
        let dose = MealPlanRules.doseText(units)
        if let preview, preview.units == units {
            if let recheck = preview.recheck, let code = recheck.refusalCode {
                previewNote(HistoryBannerRules.refusalText(code, units: units), color: .orange)
            } else if let recheck = preview.recheck, !recheck.curve.isEmpty {
                switch HistoryBannerRules.level(recheck) {
                case .red: previewNote("With \(dose) the forecast goes low.", color: .red)
                case .amber: previewNote("With \(dose) the forecast gets close to low.", color: .orange)
                default: previewNote("Forecast with \(dose).", color: .secondary)
                }
                forecastChart(recheck.curve, wait: plan.pause?.pauseMinutes, peak: nil, low: recheck.min)
            } else {
                previewNote("Couldn't recalculate the forecast for \(dose).", color: .orange)
            }
        } else {
            HStack(spacing: 6) {
                ProgressView()
                Text("Recalculating for \(dose)\u{2026}").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 110)
        }
    }

    private func previewNote(_ text: String, color: Color) -> some View {
        Text(text).font(.footnote).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private var enteredDose: Double? {
        guard let v = Double(doseText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)),
              v > 0, v <= 100 else { return nil }
        return (v * 10).rounded() / 10
    }

    /// Food names without the gram amounts. The grams are the line under the name.
    private var foodTitle: String? {
        guard let raw = card.payload.description?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let stripped = raw.replacingOccurrences(
            of: #"\s*\d+(?:[.,]\d+)?\s*g\b"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: ",\u{00B7}"))
        return stripped.isEmpty ? nil : stripped
    }

    /// Sum of the stated portion weights, labelled so it is not read as carbohydrate grams.
    private var totalMassText: String? {
        guard let grams = totalGrams else { return nil }
        let shown = grams == grams.rounded() ? String(Int(grams.rounded())) : String(format: "%.1f", grams)
        return "\(shown) g total"
    }

    private var totalGrams: Double? {
        let grams: Double?
        if let items = card.payload.items, items.contains(where: { $0.grams != nil }) {
            grams = items.compactMap(\.grams).reduce(0, +)
        } else {
            grams = Self.grams(in: card.payload.description)
        }
        guard let grams, grams > 0 else { return nil }
        return grams
    }

    private static func grams(in text: String?) -> Double? {
        guard let text else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:[.,]\d+)?)\s*g\b"#, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        var sum = 0.0
        var any = false
        regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match, match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return }
            let token = text[r].replacingOccurrences(of: ",", with: ".")
            if let value = Double(token) {
                sum += value
                any = true
            }
        }
        return any ? sum : nil
    }

    /// Four tinted tiles, two by two; each bar is that macro's share of the macro grams.
    private var macroGrid: some View {
        let share = DashboardTheme.shares([plan.carbs.mid, plan.fat.mid, plan.protein.mid, plan.fiber.mid])
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                macroCell(.carbs, plan.carbs, share: share[0])
                macroCell(.fat, plan.fat, share: share[1])
            }
            HStack(spacing: 8) {
                macroCell(.protein, plan.protein, share: share[2])
                macroCell(.fiber, plan.fiber, share: share[3])
            }
        }
    }

    private func macroCell(_ kind: MacroKind, _ r: BackendAPI.NutritionRange, share: Double) -> some View {
        let tint = kind.color
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: kind == .protein ? "dumbbell.fill" : kind.icon)
                    .frame(height: 16)   // the symbols differ in height; tiles must not
                Text(kind.title)
                Spacer(minLength: 2)
                if let range = MealPlanRules.rangeText(r) {
                    Text("\(range)g")
                        .font(.caption2)
                        .monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(tint.opacity(0.18), in: Capsule())
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Text(MealPlanRules.midText(r)).font(.headline).monospacedDigit()
            ProgressView(value: share).tint(tint)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Took / Eaten / Skipped

    @ViewBuilder
    private func tookSection(now: Date, overdue: Bool) -> some View {
        let p = card.payload
        analysisSection
        Text(MealPlanRules.dosedLabel(p))
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
        if overdue {
            Text("Meal not logged \u{00B7} \(p.doseUnits.map(MealPlanRules.doseText) ?? "the dose") is active. If you ate, log the meal; if not, eat something or tell me.")
                .font(.subheadline)
            let due = MealPlanRules.lateMealDefault(p, now: now)
            HStack(spacing: 8) {
                Button("I ate at \(ChatFormatting.clock(due))") {
                    ask("Log this meal as eaten at \(ChatFormatting.clock(due))?", confirm: "Log meal") {
                        actions.onEat(nil, MealPlanRules.ateAtToSend(picked: due, lower: MealPlanRules.ateAtLowerBound(p), now: Date()))
                    }
                }
                .buttonStyle(CardButtonStyle(isPrimary: true, color: .orange))
                Button("Other time\u{2026}") { showLateTime = true }.buttonStyle(.cardOutline)
                Button("Didn't eat") { ask("You didn't eat this meal?", confirm: "Didn't eat", actions.onSkip) }
                    .buttonStyle(.cardOutline)
            }
            .disabled(actions.isBusy)
            if totalGrams != nil {
                actionButton("Edit weight", icon: "pencil", style: .outline) { showPortion = true }
                    .disabled(actions.isBusy)
            }
        } else {
            VStack(spacing: 2) {
                if let countdown = MealPlanRules.countdown(p, now: now) {
                    Text(countdown).font(.system(size: 28, weight: .bold)).monospacedDigit()
                    Text("until you eat").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Time to eat").font(.title3.weight(.bold))
                }
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                Button("Eating now") { ask("Log this meal as eaten now?", confirm: "Eating now") { actions.onEat(nil, nil) } }
                    .buttonStyle(.cardPrimary)
                if totalGrams != nil {
                    Button("Edit weight") { showPortion = true }.buttonStyle(.cardOutline)
                }
                Button("Not eating") {
                    ask("Skip this meal? The \(p.doseUnits.map(MealPlanRules.doseText) ?? "dose") stays logged.",
                        confirm: "Not eating", actions.onSkip)
                }
                .buttonStyle(.cardOutline)
            }
            .disabled(actions.isBusy)
        }
    }

    private var eatenSection: some View {
        let p = card.payload
        let m = p.eatenMeal ?? p.meal
        var text = "Meal \(fmt(m?.carbs)) g"
        if let m { text += " (fat \(fmt(m.fat)), protein \(fmt(m.protein)), fiber \(fmt(m.fiber)))" }
        if let at = p.eatenAt { text += " at \(ChatFormatting.clock(at))" }
        if let dose = MealPlanRules.eatenDoseText(p) { text += " \u{00B7} \(dose)" }
        return VStack(alignment: .leading, spacing: 4) {
            if p.isVoid {
                // The logged notes were deleted: keep the line as history, not as a live log.
                Label { Text(text).strikethrough() } icon: { Image(systemName: "xmark.circle") }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(p.notesDeleted == true || p.doseUnits == nil
                     ? "Deleted \u{2014} nothing logged" : "Meal deleted \u{2014} the dose stays logged")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label(text, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                if let topUps = MealPlanRules.topUpsLabel(p) {
                    Text(topUps)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var skippedSection: some View {
        let dosed = card.payload.tookAt != nil
        return Label(dosed ? "Not eating \u{2014} the dose stays logged" : "Not eating \u{2014} nothing logged",
                     systemImage: "xmark.circle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private func fmt(_ v: Double?) -> String { v.map { String(Int($0.rounded())) } ?? "--" }

    // MARK: Forecast

    private struct Sample: Identifiable { let id: Int; let time: Date; let value: Double; let lower: Double?; let upper: Double? }

    @ViewBuilder
    private func forecastChart(_ curve: [BackendAPI.PredictionPathPoint], wait: Int?, peak: Double?, low: Double?) -> some View {
        let samples = curve.enumerated().compactMap { i, p -> Sample? in
            guard let g = p.predictedGlucose else { return nil }
            return Sample(id: i, time: p.timestamp, value: GlucoseUnit.fromMmol(g, displayUnit: unit),
                          lower: p.predictedGlucoseLower.map { GlucoseUnit.fromMmol($0, displayUnit: unit) },
                          upper: p.predictedGlucoseUpper.map { GlucoseUnit.fromMmol($0, displayUnit: unit) })
        }
        if samples.count >= 2, let first = samples.first, let last = samples.last {
            let values = samples.map(\.value)
            let domain = MealPlanCardView.yDomain(values, unit: unit)
            // The 3.9-10 band, clipped to the curve's own range: the band no longer stretches the axis.
            let lo = max(GlucoseUnit.fromMmol(3.9, displayUnit: unit), domain.lowerBound)
            let hi = min(GlucoseUnit.fromMmol(10, displayUnit: unit), domain.upperBound)
            let hours = MealPlanCardView.hourMarks(from: first.time, to: last.time)
            Chart {
                if lo < hi {
                    RectangleMark(yStart: .value("Low", lo), yEnd: .value("High", hi))
                        .foregroundStyle(Color.green.opacity(0.10))
                }
                ForEach(samples) { s in
                    LineMark(x: .value("Time", s.time), y: .value("Glucose", s.value))
                        .foregroundStyle(Color.blue)
                }
                // When the meal is eaten: the pause is the gap between "now" and this line.
                if let wait, wait > 0 {
                    RuleMark(x: .value("Eat", first.time.addingTimeInterval(TimeInterval(wait * 60))))
                        .foregroundStyle(Color.orange.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text("eat").font(.caption2).foregroundStyle(.orange)
                        }
                }
            }
            .chartYScale(domain: domain)
            .chartXScale(domain: first.time...last.time)
            .chartXAxis {
                AxisMarks(values: hours) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let d = value.as(Date.self) {
                            Text(MealPlanCardView.relativeLabel(d, from: first.time))
                        }
                    }
                }
            }
            .frame(height: 110)
            .accessibilityLabel("Forecast after this dose and pause")
            // Peak = the backend's meal spike (highest point within 2 h after eating), as in the reason text.
            Text(MealPlanCardView.forecastSummary(
                start: first.value, end: last.value,
                peak: peak.map { GlucoseUnit.fromMmol($0, displayUnit: unit) } ?? (values.max() ?? last.value),
                low: low.map { GlucoseUnit.fromMmol($0, displayUnit: unit) } ?? (values.min() ?? last.value),
                from: first.time, to: last.time, unit: unit))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    /// The curve's own range padded by 1 mmol/L (18 mg/dL) each side, so a flat-looking forecast still shows
    /// its shape instead of being squeezed under a fixed 2-10 axis.
    static func yDomain(_ values: [Double], unit: String) -> ClosedRange<Double> {
        let pad = GlucoseUnit.fromMmol(1.0, displayUnit: unit)
        let lo = (values.min() ?? 0) - pad, hi = (values.max() ?? 0) + pad
        return max(0, lo)...max(hi, max(0, lo) + pad)
    }

    /// Whole hours after the start ("now"), so the axis reads +1 h, +2 h... whatever the clock time.
    static func hourMarks(from start: Date, to end: Date) -> [Date] {
        var marks: [Date] = [start]
        var t = start.addingTimeInterval(3600)
        while t <= end.addingTimeInterval(60) {
            marks.append(t)
            t = t.addingTimeInterval(3600)
        }
        return marks
    }

    static func relativeLabel(_ date: Date, from start: Date) -> String {
        let h = Int((date.timeIntervalSince(start) / 3600).rounded())
        return h == 0 ? "now" : "+\(h) h"
    }

    /// "8.8 → 9.1 mmol/L at +4 h · meal peak 9.7, low 8.8".
    static func forecastSummary(start: Double, end: Double, peak: Double, low: Double,
                                from: Date, to: Date, unit: String) -> String {
        let mgdl = GlucoseUnit.isMgdl(unit)
        let f: (Double) -> String = { mgdl ? String(Int($0.rounded())) : String(format: "%.1f", $0) }
        let h = Int((to.timeIntervalSince(from) / 3600).rounded())
        return "\(f(start)) \u{2192} \(f(end)) \(mgdl ? "mg/dL" : "mmol/L") at +\(h) h \u{00B7} meal peak \(f(peak)), low \(f(low))"
    }

    // MARK: Edit seeds

    private var replanSeed: [BackendAPI.MealPlanItem] {
        if let items = card.payload.items, !items.isEmpty { return items }
        return [.init(name: card.payload.description ?? "", grams: nil)]
    }
}

// MARK: - Edit: re-plan at a new weight

/// Edit on a PLANNED card: change the total weight, then ask for a fresh plan through the chat.
struct MealWeightSheet: View {
    let items: [BackendAPI.MealPlanItem]
    let grams: Double?
    var confirm = "Recalculate"
    /// Set once the dose is in: the window then says what it was taken for.
    var dose: Double?
    var dosedGrams: Double?
    let onReplan: ([BackendAPI.MealPlanItem]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    private var total: Double? {
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), (1...2000).contains(value) else { return nil }
        return value
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("Total weight").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                AutoFocusNumberField(text: $text)
                    .frame(width: 140, height: 50)
                Text("g").foregroundStyle(.secondary)
            }
            if let dose, let dosedGrams {
                Text("\(MealPlanRules.doseText(dose)) was taken for \(ChatFormatting.backendNumber(dosedGrams)) g.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let total, total < dosedGrams {
                    Text("Less food than that: watch for a low.").font(.subheadline).foregroundStyle(.orange)
                }
            }
            MiniWindowButtons(confirm: confirm, icon: dose == nil ? "arrow.clockwise" : "checkmark.circle.fill",
                              isEnabled: total != nil,
                              onCancel: { dismiss() }) {
                guard let total else { return }
                onReplan(MealPlanRules.rescaled(items, to: total))
                dismiss()
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DashboardTheme.background.ignoresSafeArea())
        .tint(DashboardTheme.line)
        .presentationDetents([.height(dose == nil ? 250 : 310)])
        .onAppear {
            if text.isEmpty, let grams { text = ChatFormatting.backendNumber(grams) }
        }
    }
}

// MARK: - Meal time and confirmations

/// A meal eaten earlier: only the time. The planned meal is logged as it is.
struct EarlierMealSheet: View {
    var initial = Date()
    let onLog: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var time = Date()

    var body: some View {
        VStack(spacing: 14) {
            Text("Ate at").font(.headline)
            DatePicker("Time", selection: $time, displayedComponents: [.hourAndMinute])
            MiniWindowButtons(confirm: "Log meal", icon: "checkmark.circle.fill", isEnabled: true,
                              onCancel: { dismiss() }) { onLog(time); dismiss() }
        }
        .miniWindow(height: 200)
        .onAppear { time = initial }
    }
}

struct CardQuestion: Identifiable {
    let id = UUID()
    let text: String
    let confirm: String
    let action: () -> Void
}

/// "Are you sure?" as a mini window of the app.
struct ConfirmSheet: View {
    let question: CardQuestion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Text(question.text).font(.headline).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            MiniWindowButtons(confirm: question.confirm, icon: "checkmark.circle.fill", isEnabled: true,
                              onCancel: { dismiss() }) { dismiss(); question.action() }
        }
        .miniWindow(height: 180)
    }
}
