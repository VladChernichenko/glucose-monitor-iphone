import Charts
import SwiftUI
import UIKit

// MARK: - Chart model

struct GlucoseChartPoint: Identifiable, Equatable {
    let time: Date
    let mmol: Double
    var id: String { String(format: "%.3f_%.2f", time.timeIntervalSince1970, mmol) }

    /// A reading older than this no longer says what the glucose is now.
    static let currentFor: TimeInterval = 15 * 60

    /// The "now" dot: the current value at this moment, or nil when the last reading is too old.
    static func now(_ now: Date, current: Double?, lastReading: GlucoseChartPoint?) -> GlucoseChartPoint? {
        guard let lastReading, now.timeIntervalSince(lastReading.time) <= currentFor else { return nil }
        return GlucoseChartPoint(time: now, mmol: current ?? lastReading.mmol)
    }
}

struct PredictionChartPoint: Identifiable, Equatable {
    let time: Date
    let mmol: Double
    /// Confidence-band edges [mmol/L]; nil when the backend emits no uncertainty band.
    var lower: Double? = nil
    var upper: Double? = nil
    var id: String { String(format: "p_%.3f", time.timeIntervalSince1970) }
}

/// Anchoring for the dashed forecast series.
///
/// The backend emits its path at `anchorTime + step, +2·step, …`, where `anchorTime` is the
/// moment the calculation ran - not the moment the chart draws. Pinning the dashed line to
/// `Date()` therefore squeezes the model's entire first step into whatever time is left
/// between "now" and the first emitted point. Just before a refresh that remainder is only
/// seconds wide, so a normal 5-minute move renders as a vertical step at the solid/dashed
/// join. Anchoring on the path's own origin gives that first segment its true width.
enum ForecastAnchoring {
    /// Emit interval assumed when the path is too short to measure one.
    static let defaultStep: TimeInterval = 5 * 60

    /// The instant the backend anchored the path on: first emitted point minus one interval.
    static func origin(of path: [PredictionChartPoint]) -> Date? {
        guard let first = path.first else { return nil }
        let measured = path.count >= 2 ? path[1].time.timeIntervalSince(first.time) : defaultStep
        return first.time.addingTimeInterval(-(measured > 0 ? measured : defaultStep))
    }

    /// The dashed series: the path capped to `horizonEnd`, prefixed with an anchor at the
    /// path's own origin carrying the reading the backend started from.
    ///
    /// Points already in the past are deliberately kept: when a response is stale the dashed
    /// line visibly reaches back to where the model started, which is honest about its age
    /// instead of disguising it as a jump.
    static func series(path: [PredictionChartPoint],
                       anchorMmol: Double,
                       horizonEnd: Date) -> [PredictionChartPoint] {
        let capped = path.filter { $0.time <= horizonEnd }
        guard let origin = origin(of: capped) else { return [] }
        return [PredictionChartPoint(time: origin, mmol: anchorMmol,
                                     lower: anchorMmol, upper: anchorMmol)] + capped
    }
}

/// Colours and card look of the dashboard: deep navy with a glowing cyan line in dark mode.
enum DashboardTheme {
    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    static let background = adaptive(light: .systemGroupedBackground,
                                     dark: UIColor(red: 0.055, green: 0.078, blue: 0.125, alpha: 1))
    static let card = adaptive(light: .systemBackground,
                               dark: UIColor(red: 0.098, green: 0.129, blue: 0.188, alpha: 1))
    static let border = adaptive(light: UIColor.black.withAlphaComponent(0.06),
                                 dark: UIColor.white.withAlphaComponent(0.09))
    /// Chat bubbles and cards; a plain card colour would vanish on the light background.
    static let bubble = adaptive(light: .systemBackground,
                                 dark: UIColor(red: 0.098, green: 0.129, blue: 0.188, alpha: 1))
    static let userBubble = adaptive(light: .systemBlue,
                                     dark: UIColor(red: 0.21, green: 0.26, blue: 0.35, alpha: 1))
    static let line = adaptive(light: UIColor(red: 0.0, green: 0.55, blue: 0.75, alpha: 1),
                               dark: UIColor(red: 0.27, green: 0.85, blue: 0.95, alpha: 1))
    static let band = Color(red: 0.12, green: 0.75, blue: 0.55)
    static let good = Color(red: 0.18, green: 0.75, blue: 0.54)

    /// The share of what was eaten or injected that is still active; nil when there is nothing to compare with.
    static func remaining(_ onBoard: Double?, of total: Double) -> Double? {
        guard let onBoard, total > 0 else { return nil }
        return min(1, max(0, onBoard / total))
    }

    /// Each value's share of the total, for the macro bars.
    static func shares(_ grams: [Double]) -> [Double] {
        let total = grams.reduce(0, +)
        return grams.map { total > 0 ? $0 / total : 0 }
    }

    static func trendWord(_ arrow: String) -> String? {
        switch arrow {
        case "→": return "Stable"
        case "↗": return "Rising"
        case "↘": return "Falling"
        case "↑", "⇈": return "Rising fast"
        case "↓", "⇊": return "Falling fast"
        default: return nil
        }
    }
}

extension View {
    func dashboardCard(radius: CGFloat = 18) -> some View {
        background(DashboardTheme.card)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(DashboardTheme.border, lineWidth: 1))
    }
}

extension ChartContent {
    /// A coloured glow; marks stay plain before iOS 16.4, which cannot shadow them.
    @ChartContentBuilder
    func glow(_ color: Color, radius: CGFloat) -> some ChartContent {
        if #available(iOS 16.4, *) {
            shadow(color: color, radius: radius)
        } else {
            self
        }
    }
}

/// The look the user picked in Settings.
enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "appTheme"
    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Set on the windows rather than with `preferredColorScheme`, which does not reliably go back to the
    /// system look and does not reach sheets already open.
    func apply() {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach { $0.overrideUserInterfaceStyle = interfaceStyle }
        }
    }
}

extension View {
    /// The app's look for a form or list: navy background and cyan accents. Rows take the card colour
    /// with `listRowBackground` on their section or group.
    func dashboardList() -> some View {
        scrollContentBackground(.hidden)
            .background(DashboardTheme.background.ignoresSafeArea())
            .tint(DashboardTheme.line)
    }
}

struct PickerOption<Value: Hashable> {
    let value: Value
    let label: String
    var icon: String? = nil

    static func label(for value: Value, in options: [PickerOption]) -> String {
        options.first { $0.value == value }?.label ?? "—"
    }
}

/// A drop-down in the app's look. The system menu cannot be restyled, so the choices open as a list.
struct StyledPicker<Value: Hashable, RowLabel: View>: View {
    let title: String
    @Binding var selection: Value
    let options: [PickerOption<Value>]
    let rowLabel: (String) -> RowLabel
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            rowLabel(PickerOption.label(for: selection, in: options))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isOpen) {
            NavigationStack {
                List {
                    ForEach(options, id: \.value) { option in
                        Button {
                            selection = option.value
                            isOpen = false
                        } label: {
                            HStack(spacing: 12) {
                                if let icon = option.icon {
                                    Image(systemName: icon).frame(width: 24)
                                }
                                Text(option.label).foregroundStyle(Color.primary)
                                Spacer(minLength: 8)
                                if option.value == selection {
                                    Image(systemName: "checkmark").font(.body.weight(.semibold))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .listRowBackground(DashboardTheme.card)
                        .accessibilityAddTraits(option.value == selection ? .isSelected : [])
                    }
                }
                .dashboardList()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { isOpen = false } }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

/// The usual row: title on the left, the choice and a chevron on the right.
struct PickerRowLabel: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(Color.primary)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(DashboardTheme.line)
                .multilineTextAlignment(.trailing)
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote)
                .foregroundStyle(DashboardTheme.line)
        }
    }
}

extension StyledPicker where RowLabel == PickerRowLabel {
    init(_ title: String, selection: Binding<Value>, options: [PickerOption<Value>]) {
        self.init(title: title, selection: selection, options: options) { PickerRowLabel(title: title, value: $0) }
    }
}

/// Vertical scale of the dashboard chart, LibreLink-like: it starts at 0 and reaches at least 14 mmol/L,
/// which puts the 4-10 target band in the middle.
enum GlucoseChartScale {
    static let usualTop: Double = 14

    /// The upper edge: the usual one, or one unit above the highest value when that is higher.
    static func top(for values: [Double]) -> Double {
        max(usualTop, (values.max() ?? 0).rounded(.up) + 1)
    }
}

/// Time window for dashboard glucose charts.
struct GlucoseChartWindow {
    let historyLookback: TimeInterval?
    let forecastHorizon: TimeInterval
    let fixedXDomain: Bool

    static let standard = GlucoseChartWindow(
        historyLookback: 2 * 3600,
        forecastHorizon: 4 * 3600,
        fixedXDomain: true
    )
    static let extended = GlucoseChartWindow(
        historyLookback: 4 * 3600,
        forecastHorizon: 8 * 3600,
        fixedXDomain: true
    )

    /// With no forecast to draw, the same history spread over the full width: the axis ends just after
    /// "now" instead of leaving the forecast hours empty. The short margin keeps the now line on screen.
    var historyOnly: GlucoseChartWindow {
        GlucoseChartWindow(historyLookback: historyLookback, forecastHorizon: Self.historyOnlyMargin,
                           fixedXDomain: fixedXDomain)
    }

    static let historyOnlyMargin: TimeInterval = 5 * 60
}

// MARK: - Pre-bolus timer (matches web `EnhancedDashboard` logic)

enum PreBolusTimer {
    static func state(notes: [BackendAPI.GlucoseNote], now: Date) -> (visible: Bool, label: String) {
        let sorted = notes
            .filter { $0.timestamp != nil }
            .sorted { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }

        let preBolusNotes = sorted
            .filter { $0.insulin > 0 }
            .filter {
                let m = $0.meal.lowercased()
                return m == "pre-bolus" || m == "prebolus"
            }
            .sorted { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }

        guard let latest = preBolusNotes.first, let bolusTime = latest.timestamp else {
            return (false, "--")
        }

        let mealAfter = sorted.first { note in
            guard let nt = note.timestamp else { return false }
            if nt < bolusTime { return false }
            if note.carbs <= 0 { return false }
            let mt = note.meal.lowercased()
            return mt != "correction" && mt != "pre-bolus" && mt != "prebolus"
        }

        if mealAfter != nil {
            return (false, "--")
        }

        let elapsed = max(0, Int(now.timeIntervalSince(bolusTime)))
        if elapsed >= 2 * 3600 { return (false, "--") }
        let minutes = elapsed / 60
        let seconds = elapsed % 60
        return (true, String(format: "%d:%02d", minutes, seconds))
    }

    /// Whether the dashboard still runs its timer for this very pre-bolus: it is the latest one, no meal
    /// followed it and under 2 h have passed. A closed pre-bolus shows no timer anywhere.
    static func isRunning(_ note: BackendAPI.GlucoseNote, in notes: [BackendAPI.GlucoseNote], now: Date) -> Bool {
        guard let at = note.timestamp else { return false }
        let newerPreBolus = notes.contains {
            guard let t = $0.timestamp, t > at, $0.insulin > 0 else { return false }
            let m = $0.meal.lowercased()
            return m == "pre-bolus" || m == "prebolus"
        }
        return !newerPreBolus && state(notes: notes, now: now).visible
    }

    /// Remaining pre-bolus wait as "mm:ss" (the chat plan card's countdown); nil once `until` is reached.
    static func countdownLabel(until: Date, now: Date) -> String? {
        let remaining = Int(until.timeIntervalSince(now).rounded(.up))
        guard remaining > 0 else { return nil }
        return String(format: "%02d:%02d", remaining / 60, remaining % 60)
    }
}

// MARK: - Glucose chart + prediction + notes

struct GlucoseHistoryChart: View {
    let history: [GlucoseChartPoint]
    let prediction: [PredictionChartPoint]
    let notes: [BackendAPI.GlucoseNote]
    var window: GlucoseChartWindow = .standard
    /// Actual current sensor reading (raw, not smoothed). Used to anchor the prediction line so
    /// it starts from the same value the backend used, eliminating the step at "now".
    var currentGlucose: Double? = nil
    /// Detected glycemic events to mark on the chart (bands + onset rules + pills).
    var events: [BackendAPI.GlycemicEvent] = []
    /// Called when the user taps an event's band or pill.
    var onSelectEvent: ((BackendAPI.GlycemicEvent) -> Void)? = nil

    private var eventsOnChart: [BackendAPI.GlycemicEvent] {
        guard let domain = xDomain else { return [] }
        return GlycemicEventMarkerLayout.visible(events, in: domain)
    }

    /// mmol/L band matching common target range (shown like Libre-style charts).
    private static let targetLowMmol: Double = 4
    private static let targetHighMmol: Double = 10

    /// 0...1: how much of the chart is drawn, left to right. A backfill (many points arriving at once) or the
    /// first load draws the line in instead of letting it jump.
    @State private var revealed: CGFloat = 1
    @State private var seenCount = 0

    /// Changes whenever a point is added or the newest one moves; drives the smooth glide of the line.
    private var dataKey: Int {
        history.count &* 1_000_003 &+ Int(history.last?.time.timeIntervalSince1970 ?? 0)
    }

    private func historyChanged(to count: Int) {
        let added = count - seenCount
        seenCount = count
        guard added > 3 else { return }
        revealed = 0.02
        withAnimation(.easeOut(duration: 1.1)) { revealed = 1 }
    }

    private var filteredHistory: [GlucoseChartPoint] {
        guard let lookback = window.historyLookback else { return history }
        let cutoff = Date().addingTimeInterval(-lookback)
        return history.filter { $0.time >= cutoff }
    }

    /// Display history is the raw CGM data, unsmoothed (no averaging).
    /// The most-recent point is snapped to `currentGlucose` (the raw sensor reading) so the
    /// history ends at the same value the backend used as its prediction base, preventing any
    /// visual step at the solid/dashed boundary.
    private var displayHistory: [GlucoseChartPoint] {
        var raw = filteredHistory.sorted { $0.time < $1.time }
        if let cg = currentGlucose, !raw.isEmpty {
            let i = raw.count - 1
            raw[i] = GlucoseChartPoint(time: raw[i].time, mmol: cg)
        }
        return raw
    }

    /// History extended to meet the prediction anchor so the solid line runs continuously into
    /// the dashed one. The bridge endpoint uses the raw current glucose (the value the backend
    /// started from) so both lines share a y-value where they meet. No bridge is needed when
    /// the anchor already sits at or before the last reading.
    private var bridgedHistory: [GlucoseChartPoint] {
        let base = displayHistory
        guard let anchor = futurePrediction.first else { return base }
        guard let last = base.last else { return base }
        if anchor.time <= last.time { return base }
        let bridgeMmol = currentGlucose ?? last.mmol
        return base + [GlucoseChartPoint(time: anchor.time, mmol: bridgeMmol)]
    }

    private var xDomain: ClosedRange<Date>? {
        let now = Date()
        if window.fixedXDomain, let lookback = window.historyLookback {
            let lower = now.addingTimeInterval(-lookback)
            let upper = now.addingTimeInterval(window.forecastHorizon)
            return lower...upper
        }
        let t1 = filteredHistory.map(\.time)
        let t2 = prediction.map(\.time)
        let all = t1 + t2
        guard let mn = all.min(), let mx = all.max(), mn <= mx else { return nil }
        if mn == mx {
            return mn.addingTimeInterval(-1800)...mx.addingTimeInterval(1800)
        }
        let cap = now.addingTimeInterval(window.forecastHorizon)
        return mn...(mx < cap ? mx : cap)
    }

    /// Prediction series capped to the forecast horizon and anchored on the path's own
    /// origin - the moment the backend ran the calculation - rather than on `Date()`.
    /// See `ForecastAnchoring` for why anchoring at "now" produced a step at the join.
    private var futurePrediction: [PredictionChartPoint] {
        let horizonEnd = Date().addingTimeInterval(window.forecastHorizon)
        guard let anchorMmol = currentGlucose ?? displayHistory.last?.mmol ?? prediction.first?.mmol
        else { return [] }
        return ForecastAnchoring.series(path: prediction,
                                        anchorMmol: anchorMmol,
                                        horizonEnd: horizonEnd)
    }

    private var notesOnChart: [BackendAPI.GlucoseNote] {
        guard let domain = xDomain else { return [] }
        return notes
            .filter { note in
                guard let t = note.timestamp else { return false }
                return t >= domain.lowerBound && t <= domain.upperBound
            }
            .sorted { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }
    }

    var body: some View {
        Group {
            if filteredHistory.isEmpty && futurePrediction.isEmpty {
                Text("No chart data yet")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ZStack {
                    Group {
                        if let domain = xDomain {
                            chartCore.chartXScale(domain: domain)
                        } else {
                            chartCore
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic) { _ in
                            AxisGridLine()
                            AxisTick()
                            AxisValueLabel(format: .dateTime.hour().minute())
                        }
                    }
                    .chartYScale(domain: 0...yTop)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: Array(stride(from: 3.0, through: yTop, by: 3.0)))
                    }
                    .modifier(ChartNoteMarkersOverlay(notes: notesOnChart))
                    .modifier(GlycemicEventPillsOverlay(events: eventsOnChart, domain: xDomain,
                                                        onSelect: { onSelectEvent?($0) }))
                }
                .animation(.smooth(duration: 0.7), value: dataKey)
                .mask(alignment: .leading) {
                    GeometryReader { geo in
                        Rectangle().frame(width: geo.size.width * revealed)
                    }
                }
                .onAppear { seenCount = history.count }
                .onChange(of: history.count) { historyChanged(to: $0) }
                .frame(height: 220)
            }
        }
    }

    private var yTop: Double {
        GlucoseChartScale.top(for: displayHistory.map(\.mmol) + futurePrediction.map { $0.upper ?? $0.mmol }
            + notesOnChart.compactMap(\.glucoseValue))
    }

    private var chartCore: some View {
        Chart {
            if let domain = xDomain {
                RectangleMark(
                    xStart: .value("rangeStart", domain.lowerBound),
                    xEnd: .value("rangeEnd", domain.upperBound),
                    yStart: .value("targetLow", Self.targetLowMmol),
                    yEnd: .value("targetHigh", Self.targetHighMmol)
                )
                .foregroundStyle(LinearGradient(colors: [DashboardTheme.band.opacity(0.24), DashboardTheme.band.opacity(0.13)],
                                                startPoint: .top, endPoint: .bottom))
            }

            ForEach(bridgedHistory) { p in
                LineMark(
                    x: .value("Time", p.time),
                    y: .value("mmol/L", p.mmol),
                    series: .value("Series", "history")
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(DashboardTheme.line)
                .lineStyle(StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .glow(DashboardTheme.line.opacity(0.85), radius: 7)
            }

            ForEach(futurePrediction) { p in
                LineMark(
                    x: .value("Time", p.time),
                    y: .value("Pred", p.mmol),
                    series: .value("Series", "prediction")
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(DashboardTheme.line)
                .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }

            ForEach(notesOnChart) { note in
                if let t = note.timestamp {
                    RuleMark(x: .value("noteTime", t))
                        .foregroundStyle(Color.green.opacity(0.95))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
            }

            // Glycemic events: a band over the unexplained move and a rule at its onset (dashed while provisional).
            ForEach(eventsOnChart) { e in
                if let domain = xDomain, let span = GlycemicEventMarkerLayout.clampedSpan(e, domain: domain) {
                    RectangleMark(xStart: .value("eventStart", span.lowerBound), xEnd: .value("eventEnd", span.upperBound))
                        .foregroundStyle(GlycemicEventStyle.color(for: e).opacity(e.suppressed ? 0.05 : 0.14))
                    if !e.isChild {
                        RuleMark(x: .value("eventOnset", span.lowerBound))
                            .foregroundStyle(GlycemicEventStyle.color(for: e).opacity(e.suppressed ? 0.3 : 0.9))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: e.isProvisional ? [4, 3] : []))
                    }
                }
            }

            // Manual glucose readings from notes (orange dots)
            ForEach(notesOnChart.filter { $0.glucoseValue != nil }) { note in
                if let t = note.timestamp, let gv = note.glucoseValue {
                    PointMark(
                        x: .value("Time", t),
                        y: .value("mmol/L", gv)
                    )
                    .symbolSize(80)
                    .foregroundStyle(Color.orange)
                    .annotation(position: .top, spacing: 4) {
                        Text(String(format: "%.1f", gv))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.orange)
                    }
                }
            }

            // Vertical "now" line - black in light mode, white in dark mode
            RuleMark(x: .value("Now", Date()))
                .foregroundStyle(Color.primary.opacity(0.75))
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

            // The current value on that line: a dot with a ring so it stands out on both themes.
            if let p = GlucoseChartPoint.now(Date(), current: currentGlucose, lastReading: displayHistory.last) {
                PointMark(x: .value("Time", p.time), y: .value("mmol/L", p.mmol))
                    .symbolSize(170)
                    .foregroundStyle(Color.white)
                    .glow(DashboardTheme.line, radius: 9)
                PointMark(x: .value("Time", p.time), y: .value("mmol/L", p.mmol))
                    .symbolSize(80)
                    .foregroundStyle(DashboardTheme.line)
            }
        }
    }
}

// MARK: - Carbs / insulin markers (overlay; iOS 17+)

private struct ChartNoteMarkersOverlay: ViewModifier {
    let notes: [BackendAPI.GlucoseNote]

    /// Max pixel gap between two notes before their carb labels are rendered separately.
    private static let groupingThreshold: CGFloat = 32

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.chartOverlay { proxy in
                GeometryReader { geometry in
                    let plotFrame = proxy.plotFrame.map { geometry[$0] } ?? .zero

                    // Resolve every note to its pixel x position inside the plot.
                    let positioned: [(note: BackendAPI.GlucoseNote, x: CGFloat)] = notes
                        .compactMap { note in
                            guard let t = note.timestamp,
                                  let xInPlot = proxy.position(forX: t) else { return nil }
                            return (note, plotFrame.minX + xInPlot)
                        }
                        .sorted { $0.x < $1.x }

                    // -- Carb labels: grouped & summed --------------------------
                    let carbItems = positioned.filter { $0.note.carbs > 0 }
                    let carbGroups = Self.groupByProximity(carbItems,
                                                          threshold: Self.groupingThreshold)
                    ForEach(Array(carbGroups.enumerated()), id: \.offset) { _, group in
                        let totalCarbs = group.map(\.note.carbs).reduce(0, +)
                        let centerX    = group.map(\.x).reduce(0, +) / CGFloat(group.count)
                        CarbGroupLabel(carbs: totalCarbs, x: centerX, y: plotFrame.minY + 18)
                    }

                    // -- Insulin bars: grouped per insulin type ----------------
                    let insulinMarkers = InsulinMarkerLayout.markers(
                        positioned.map { (isLongActing: $0.note.isLongActing, units: $0.note.insulin, x: $0.x) })
                    ForEach(Array(insulinMarkers.enumerated()), id: \.offset) { _, marker in
                        InsulinBarLabel(insulin: marker.units,
                                        color: marker.kind == .longActing ? .purple : .blue,
                                        x: marker.x, y: plotFrame.maxY - 18)
                    }
                }
            }
        } else {
            content
        }
    }

    /// Greedy left-to-right grouping: a new group starts whenever the gap
    /// to the previous item exceeds `threshold` pixels.
    private static func groupByProximity(
        _ items: [(note: BackendAPI.GlucoseNote, x: CGFloat)],
        threshold: CGFloat
    ) -> [[(note: BackendAPI.GlucoseNote, x: CGFloat)]] {
        guard !items.isEmpty else { return [] }
        var groups: [[(note: BackendAPI.GlucoseNote, x: CGFloat)]] = []
        var current: [(note: BackendAPI.GlucoseNote, x: CGFloat)] = [items[0]]
        for item in items.dropFirst() {
            if item.x - current.last!.x <= threshold {
                current.append(item)
            } else {
                groups.append(current)
                current = [item]
            }
        }
        groups.append(current)
        return groups
    }
}

/// Insulin bars for the chart. Rapid and long-acting doses are grouped separately - summing across
/// types would misstate the bolus (18 u basal + 2 u correction is not a 20 u dose) - and when a
/// rapid bar and a long-acting bar collide they are drawn side by side, rapid on the left.
enum InsulinMarkerLayout {
    enum Kind: Equatable { case rapid, longActing }

    struct Marker: Equatable {
        let kind: Kind
        let units: Double
        let x: CGFloat
    }

    /// Max pixel gap between two same-type doses before they are drawn as separate bars.
    static let groupingThreshold: CGFloat = 32
    /// Horizontal shift applied to each bar of a colliding rapid/long-acting pair.
    static let sideBySideOffset: CGFloat = 12

    static func markers(_ items: [(isLongActing: Bool, units: Double, x: CGFloat)]) -> [Marker] {
        let doses = items.filter { $0.units > 0 }
        var rapid = grouped(doses.filter { !$0.isLongActing }, kind: .rapid)
        var long = grouped(doses.filter { $0.isLongActing }, kind: .longActing)

        // Pair each long-acting bar with the nearest unpaired rapid bar it collides with.
        var pairedRapid = Set<Int>()
        for li in long.indices {
            let candidates = rapid.indices.filter {
                !pairedRapid.contains($0) && abs(rapid[$0].x - long[li].x) <= groupingThreshold
            }
            guard let ri = candidates.min(by: { abs(rapid[$0].x - long[li].x) < abs(rapid[$1].x - long[li].x) })
            else { continue }
            pairedRapid.insert(ri)
            let mid = (rapid[ri].x + long[li].x) / 2
            rapid[ri] = Marker(kind: .rapid, units: rapid[ri].units, x: mid - sideBySideOffset)
            long[li] = Marker(kind: .longActing, units: long[li].units, x: mid + sideBySideOffset)
        }
        return rapid + long
    }

    /// Greedy left-to-right grouping of one insulin type; each group becomes one summed bar.
    private static func grouped(_ items: [(isLongActing: Bool, units: Double, x: CGFloat)],
                                kind: Kind) -> [Marker] {
        var markers: [Marker] = []
        var current: [(units: Double, x: CGFloat)] = []
        func flush() {
            guard !current.isEmpty else { return }
            markers.append(Marker(kind: kind,
                                  units: current.map(\.units).reduce(0, +),
                                  x: current.map(\.x).reduce(0, +) / CGFloat(current.count)))
            current = []
        }
        for item in items.sorted(by: { $0.x < $1.x }) {
            if let last = current.last, item.x - last.x > groupingThreshold { flush() }
            current.append((item.units, item.x))
        }
        flush()
        return markers
    }
}

// Carb chip shown once per proximity group, displaying the summed value.
private struct CarbGroupLabel: View {
    let carbs: Double
    let x: CGFloat
    let y: CGFloat

    private var label: String {
        carbs.truncatingRemainder(dividingBy: 1) < 0.05
            ? String(format: "%.0fg", carbs)
            : String(format: "%.1fg", carbs)
    }

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 1, green: 0.92, blue: 0.35))
            )
            .overlay(alignment: .bottom) {
                TrianglePointer()
                    .fill(Color(red: 1, green: 0.92, blue: 0.35))
                    .frame(width: 10, height: 5)
                    .offset(y: 4)
            }
            .position(x: x, y: y)
    }
}

// Insulin bar shown once per proximity group, displaying the summed value.
private struct InsulinBarLabel: View {
    let insulin: Double
    let color: Color
    let x: CGFloat
    let y: CGFloat

    private var label: String {
        abs(insulin - round(insulin)) < 0.05
            ? String(format: "%.0f", insulin)
            : String(format: "%.1f", insulin)
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.primary)
            RoundedRectangle(cornerRadius: 2)
                .fill(color.opacity(0.4))
                .frame(width: 7, height: 16)
        }
        .position(x: x, y: y)
    }
}

/// Small downward triangle under the carb chip (Libre-style callout).
private struct TrianglePointer: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Glucometer reading

/// The current reading typed from a glucometer, for when the sensor is silent.
enum GlucometerEntry {
    /// The comment a glucometer note is saved with; it is how such a note is told from food.
    static let comment = "Glucometer"

    /// A reading as shown to the user: whole mg/dL or one-decimal mmol/L, with the unit.
    static func display(mmol: Double, unit: String) -> String {
        GlucoseUnit.isMgdl(unit)
            ? String(format: "%.0f mg/dL", GlucoseUnit.fromMmol(mmol, displayUnit: unit))
            : String(format: "%.1f mmol/L", mmol)
    }

    /// The reading as typed into the field, without the unit.
    static func fieldText(mmol: Double, unit: String) -> String {
        GlucoseUnit.isMgdl(unit)
            ? String(format: "%.0f", GlucoseUnit.fromMmol(mmol, displayUnit: unit))
            : String(format: "%.1f", mmol)
    }

    /// The typed value in mmol/L, or nil when it is not a plausible reading (1–25 mmol/L).
    static func mmol(from text: String, unit: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let typed = Double(cleaned) else { return nil }
        let value = GlucoseUnit.toMmol(typed, unit: unit)
        let rounded = (value * 10).rounded() / 10
        return (1...25).contains(rounded) ? rounded : nil
    }

    static func note(mmol: Double, at date: Date) -> BackendAPI.NoteInput {
        BackendAPI.NoteInput(timestamp: BackendAPI.formatNoteTimestampForRequest(date), carbs: 0, insulin: 0,
                             meal: "Other", comment: comment, glucoseValue: mmol,
                             absorptionMode: nil, nutritionProfile: nil)
    }
}

extension BackendAPI.GlucoseNote {
    /// A reading typed from a glucometer: a glucose value and nothing eaten or dosed. It is not a meal,
    /// so it gets no food editor.
    var isGlucometerReading: Bool {
        guard !isActivity, !isLongActing, carbs <= 0, insulin <= 0, glucoseValue != nil else { return false }
        let text = comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.caseInsensitiveCompare(GlucometerEntry.comment) == .orderedSame
    }
}

/// Edits a saved glucometer reading: the value, or delete it. There is nothing else to a reading.
struct GlucometerEditSheet: View {
    let note: BackendAPI.GlucoseNote
    let unit: String
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var isSaving = false
    @State private var confirmDelete = false
    private let editable: Bool

    init(note: BackendAPI.GlucoseNote, unit: String) {
        self.note = note
        self.unit = unit
        _text = State(initialValue: GlucometerEntry.fieldText(mmol: note.glucoseValue ?? 0, unit: unit))
        editable = NoteEditPolicy.canEdit(note, now: Date())
    }

    private var reading: Double? { GlucometerEntry.mmol(from: text, unit: unit) }
    private var changed: Bool { reading.map { abs($0 - (note.glucoseValue ?? 0)) > 0.04 } ?? false }

    var body: some View {
        VStack(spacing: 14) {
            Text("Glucometer reading").font(.headline)
            if let ts = note.timestamp {
                Text(ts, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if editable {
                    AutoFocusNumberField(text: $text).frame(width: 120, height: 50)
                } else {
                    Text(text).font(.system(size: 40, weight: .semibold, design: .rounded))
                }
                Text(unit).foregroundStyle(.secondary)
            }
            MiniWindowButtons(confirm: "Save", icon: "checkmark.circle.fill",
                              isEnabled: editable && changed && !isSaving, onCancel: { dismiss() }) {
                guard let value = reading else { return }
                isSaving = true
                Task {
                    await appState.updateNote(id: note.id, body: BackendAPI.UpdateNoteBody(glucoseValue: value))
                    isSaving = false
                    dismiss()
                }
            }
            Button("Delete reading", role: .destructive) { confirmDelete = true }
                .font(.subheadline)
                .deleteConfirmation("Delete this reading?", isPresented: $confirmDelete) {
                    Task { await appState.deleteNote(id: note.id); dismiss() }
                }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DashboardTheme.background.ignoresSafeArea())
        .tint(DashboardTheme.line)
        .presentationDetents([.height(330)])
    }
}

struct GlucometerSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSaving = false

    /// The unit chosen in Settings. This read a "glucoseUnit" key that nothing writes, so mg/dL
    /// users were shown mmol/L and a typed 120 was refused as out of range.
    private var unit: String { appState.preferredGlucoseUnit }
    private var reading: Double? { GlucometerEntry.mmol(from: text, unit: unit) }

    var body: some View {
        VStack(spacing: 14) {
            Text("Glucometer reading").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                AutoFocusNumberField(text: $text)
                    .frame(width: 120, height: 50)
                Text(unit).foregroundStyle(.secondary)
            }
            MiniWindowButtons(confirm: "Save", icon: "checkmark.circle.fill", isEnabled: reading != nil && !isSaving,
                              onCancel: { dismiss() }) {
                guard let value = reading else { return }
                isSaving = true
                Task {
                    let saved = await appState.createNote(GlucometerEntry.note(mmol: value, at: Date()))
                    isSaving = false
                    if saved { dismiss() } else { BannerCenter.shared.show(.error, "Could not save the reading. Try again.") }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DashboardTheme.background.ignoresSafeArea())
        .tint(DashboardTheme.line)
        .presentationDetents([.height(250)])
        .bannerHost()
    }
}

// MARK: - Mini window number field

/// The large number field of a mini window. UIKit, so the numeric keyboard is set before the field
/// takes focus and no letter keyboard can show first.
struct AutoFocusNumberField: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextField {
        let field = FocusingTextField()
        field.keyboardType = .decimalPad
        field.placeholder = "0"
        field.textAlignment = .right
        let base = UIFont.systemFont(ofSize: 40, weight: .semibold)
        field.font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 40) } ?? base
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func changed(_ field: UITextField) { text.wrappedValue = field.text ?? "" }
    }

    private final class FocusingTextField: UITextField {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            // Focus asked for while the sheet is still sliding up is ignored.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in _ = self?.becomeFirstResponder() }
        }
    }
}

/// Cancel and confirm of a mini window, sized like the buttons of the meal card.
struct MiniWindowButtons: View {
    let confirm: String
    let icon: String
    let isEnabled: Bool
    var confirmColor: Color?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                label("Cancel", icon: "xmark")
                    .foregroundStyle(DashboardTheme.line)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4)))
            }
            Button(action: onConfirm) {
                label(confirm, icon: icon)
                    .foregroundStyle(!isEnabled ? Color.secondary : confirmColor == nil ? Color.black : .white)
                    .background(isEnabled ? confirmColor ?? DashboardTheme.line : Color.secondary.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(!isEnabled)
        }
        .buttonStyle(.plain)
    }

    private func label(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
    }
}

// MARK: - Buttons

/// The app's buttons, looking like those of the meal card: a filled main action and outlined others.
struct CardButtonStyle: ButtonStyle {
    var isPrimary = false
    /// Replaces the accent for a button that means something else (red, orange, ...).
    var color: Color?
    var expands = false

    func makeBody(configuration: Configuration) -> some View {
        Content(style: self, configuration: configuration)
    }

    private struct Content: View {
        let style: CardButtonStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize

        var body: some View {
            let accent = style.color ?? (configuration.role == .destructive ? .red : DashboardTheme.line)
            let isDefaultAccent = style.color == nil && configuration.role != .destructive
            let text: Color = !isEnabled ? .secondary : style.isPrimary ? (isDefaultAccent ? .black : .white) : accent
            let fill: Color = !isEnabled ? Color.secondary.opacity(0.18) : style.isPrimary ? accent : .clear
            configuration.label
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, controlSize == .small ? 10 : 14)
                .frame(maxWidth: style.expands ? .infinity : nil, minHeight: controlSize == .small ? 34 : 44)
                .foregroundStyle(text)
                .background(fill, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(style.isPrimary || !isEnabled ? 0 : 0.4)))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

extension ButtonStyle where Self == CardButtonStyle {
    static var cardPrimary: CardButtonStyle { CardButtonStyle(isPrimary: true) }
    static var cardOutline: CardButtonStyle { CardButtonStyle() }
}

// MARK: - Delete confirmation

extension View {
    /// "Delete this …?" as a mini window.
    func deleteConfirmation(_ title: String, isPresented: Binding<Bool>, onDelete: @escaping () -> Void) -> some View {
        modifier(DeleteConfirmation(title: title, isPresented: isPresented, onDelete: onDelete))
    }
}

private struct DeleteConfirmation: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    let onDelete: () -> Void
    @State private var confirmed = false

    func body(content: Content) -> some View {
        // The action runs once the window has closed: it may close the screen underneath.
        content.sheet(isPresented: $isPresented, onDismiss: {
            guard confirmed else { return }
            confirmed = false
            onDelete()
        }) {
            DeleteConfirmationSheet(title: title,
                                    onCancel: { isPresented = false },
                                    onDelete: { confirmed = true; isPresented = false })
        }
    }
}

struct DeleteConfirmationSheet: View {
    let title: String
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text(title).font(.headline)
                Text("This can't be undone.").font(.subheadline).foregroundStyle(.secondary)
            }
            MiniWindowButtons(confirm: "Delete", icon: "trash.fill", isEnabled: true, confirmColor: .red,
                              onCancel: onCancel, onConfirm: onDelete)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DashboardTheme.background.ignoresSafeArea())
        .presentationDetents([.height(190)])
    }
}

// MARK: - Forecast training

/// Progress towards the first forecast.
struct ForecastTraining: Equatable {
    let done: Int
    let needed: Int

    init(done: Int, needed: Int) {
        self.needed = max(needed, 1)
        self.done = min(max(done, 0), self.needed)
    }

    var fraction: Double { Double(done) / Double(needed) }
    var percent: String { "\(Int((fraction * 100).rounded()))%" }
    /// What is counted is meals forecast correctly, not meals logged.
    var caption: String { "No forecast yet: learning from your meals." }
}

/// The percentage, its bar and one line saying what they are.
struct ForecastTrainingCard: View {
    let training: ForecastTraining

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(training.percent).font(.subheadline.weight(.semibold)).foregroundStyle(DashboardTheme.line)
                ProgressView(value: training.fraction).tint(DashboardTheme.line)
            }
            Text(training.caption).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DashboardTheme.border))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(training.caption)
        .accessibilityValue(training.percent)
    }
}
