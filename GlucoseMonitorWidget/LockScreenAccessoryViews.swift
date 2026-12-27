import SwiftUI
import UIKit
import WidgetKit

// MARK: - Formatting

private let widgetGlucoseArrowCharacter = "\u{2192}"

private let mmolRangeLow: Double = 4.0
private let mmolRangeHigh: Double = 10.0

private func formatGlucoseValue(_ snapshot: LockScreenWidgetSnapshot) -> String {
    guard let v = snapshot.glucoseValue else { return "--" }
    if snapshot.glucoseUnit.lowercased().contains("mg") {
        return String(format: "%.0f", v)
    }
    return String(format: "%.1f", v)
}

private func formatNumberInDisplayUnit(_ value: Double, unit: String) -> String {
    unit.lowercased().contains("mg")
        ? String(format: "%.0f", value)
        : String(format: "%.1f", value)
}

private func twoHourPredictionArrowLabel(_ snapshot: LockScreenWidgetSnapshot) -> String? {
    guard let predMmol = snapshot.twoHourPredictionMmol else { return nil }
    let u = snapshot.glucoseUnit
    let cur: String
    if let g = snapshot.glucoseValue {
        cur = formatNumberInDisplayUnit(g, unit: u)
    } else {
        cur = "--"
    }
    let predDisplay = GlucoseUnit.fromMmol(predMmol, displayUnit: u)
    let pred = formatNumberInDisplayUnit(predDisplay, unit: u)
    return "\(cur) \(widgetGlucoseArrowCharacter) \(pred)"
}

private func glucoseHeadline(_ snapshot: LockScreenWidgetSnapshot) -> String {
    twoHourPredictionArrowLabel(snapshot) ?? formatGlucoseValue(snapshot)
}

private func formatDeltaDisplay(_ snapshot: LockScreenWidgetSnapshot) -> String {
    guard let d = snapshot.deltaValue else { return "" }
    if snapshot.glucoseUnit.lowercased().contains("mg") {
        return String(format: "%+.0f", d)
    }
    return String(format: "%+.1f", d)
}

/// Live count-up since the CGM reading (system animates on Home Screen without per-second timeline entries).
private struct WidgetReadingAgeLabel: View {
    let savedAt: Date
    var font: Font = .system(size: 11, weight: .medium, design: .rounded)
    var color: Color = .white.opacity(0.55)

    var body: some View {
        Text(savedAt, style: .timer)
            .font(font)
            .foregroundStyle(color)
            .monospacedDigit()
    }
}

private func segmentColorMmol(_ mmol: Double) -> Color {
    if mmol < mmolRangeLow { return Color(red: 0.95, green: 0.35, blue: 0.35) }
    if mmol > mmolRangeHigh { return Color(red: 1, green: 0.58, blue: 0) }
    return Color(red: 0.2, green: 0.78, blue: 0.36)
}

/// Like reference layout: first tick `2p`, then `3`, `4`, `5` (meridian only on first).
private func chartAxisLabelsGluroo(_ points: [LockScreenWidgetSnapshot.ChartPoint]) -> [String] {
    guard points.count >= 2, let t0 = points.first?.time, let t1 = points.last?.time else { return [] }
    let span = t1.timeIntervalSince(t0)
    guard span > 120 else { return [] }
    return (0..<4).map { i in
        let t = t0.addingTimeInterval(span * Double(i) / 3.0)
        let h = Calendar.current.component(.hour, from: t)
        let h12 = h % 12 == 0 ? 12 : h % 12
        if i == 0 {
            return h >= 12 ? "\(h12)p" : "\(h12)a"
        }
        return "\(h12)"
    }
}

// MARK: - Simple sparkline (non-rectangular families)

private struct GlucoseSparkline: View {
    let points: [LockScreenWidgetSnapshot.ChartPoint]

    var body: some View {
        GeometryReader { _ in
            if points.count < 2 {
                Rectangle().fill(Color.white.opacity(0.12))
            } else {
                let mmols = points.map(\.mmol)
                let minY = (mmols.min() ?? 4) - 0.3
                let maxY = (mmols.max() ?? 10) + 0.3
                let span = max(maxY - minY, 0.5)
                Canvas { ctx, size in
                    let w = size.width
                    let h = size.height
                    for i in 1..<points.count {
                        let p0 = points[i - 1]
                        let p1 = points[i]
                        let x0 = CGFloat(i - 1) / CGFloat(points.count - 1) * w
                        let x1 = CGFloat(i) / CGFloat(points.count - 1) * w
                        let y0 = h - CGFloat((p0.mmol - minY) / span) * h
                        let y1 = h - CGFloat((p1.mmol - minY) / span) * h
                        let mid = (p0.mmol + p1.mmol) / 2
                        var line = Path()
                        line.move(to: CGPoint(x: x0, y: y0))
                        line.addLine(to: CGPoint(x: x1, y: y1))
                        ctx.stroke(line, with: .color(segmentColorMmol(mid)), lineWidth: 2)
                    }
                }
            }
        }
    }
}

// MARK: - Gluroo-style chart (grid + range-colored line + time axis)

private struct GlurooStyleChart: View {
    let points: [LockScreenWidgetSnapshot.ChartPoint]
    var chartHeight: CGFloat = 42
    var axisFontSize: CGFloat = 8

    private let gridDashStyle = StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 5])

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { _ in
                if points.count < 2 {
                    Rectangle().fill(Color.black)
                } else {
                    let mmols = points.map(\.mmol)
                    let minY = (mmols.min() ?? 4) - 0.35
                    let maxY = (mmols.max() ?? 10) + 0.35
                    let span = max(maxY - minY, 0.5)
                    Canvas { ctx, size in
                        let w = size.width
                        let h = size.height
                        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                        for g in 0..<5 {
                            let y = CGFloat(g) / 4 * h
                            var grid = Path()
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: w, y: y))
                            ctx.stroke(grid, with: .color(.white.opacity(0.14)), style: gridDashStyle)
                        }
                        for i in 1..<points.count {
                            let p0 = points[i - 1]
                            let p1 = points[i]
                            let x0 = CGFloat(i - 1) / CGFloat(points.count - 1) * w
                            let x1 = CGFloat(i) / CGFloat(points.count - 1) * w
                            let y0 = h - CGFloat((p0.mmol - minY) / span) * h
                            let y1 = h - CGFloat((p1.mmol - minY) / span) * h
                            let mid = (p0.mmol + p1.mmol) / 2
                            var line = Path()
                            line.move(to: CGPoint(x: x0, y: y0))
                            line.addLine(to: CGPoint(x: x1, y: y1))
                            ctx.stroke(line, with: .color(segmentColorMmol(mid)), lineWidth: 3)
                        }
                    }
                }
            }
            .frame(height: chartHeight)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            axisRow
        }
    }

    private var axisRow: some View {
        let labels = chartAxisLabelsGluroo(points)
        return HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { i, s in
                Text(s)
                    .font(.system(size: axisFontSize, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                if i < labels.count - 1 {
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - Entry view

struct GlucoseLockWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: GlucoseWidgetEntry

    private var snapshot: LockScreenWidgetSnapshot {
        entry.snapshot ?? .empty
    }

    /// System-style orange for primary glucose readout.
    private var glurooOrange: Color { Color(red: 1, green: 0.58, blue: 0) }
    /// Pale yellow fork/COB (reference sidebar).
    private var glurooCobColor: Color { Color(red: 0.96, green: 0.88, blue: 0.48) }
    /// Pale blue syringe/IOB.
    private var glurooIobColor: Color { Color(red: 0.58, green: 0.8, blue: 1) }
    private var glurooSidebarFill: Color { Color(red: 0.14, green: 0.14, blue: 0.15) }

    private var widgetBlack: Color { Color(uiColor: .black) }

    private var isHomeScreen: Bool {
        [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge].contains(family)
    }

    var body: some View {
        ZStack {
            widgetBlack
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Group {
                switch family {
                case .accessoryRectangular:
                    rectangularGlurooLayout
                case .accessoryCircular:
                    circularLayout
                case .accessoryInline:
                    inlineLayout
                case .systemSmall:
                    HomeGlucoseView(snapshot: snapshot, now: entry.date, size: .small)
                case .systemMedium:
                    HomeGlucoseView(snapshot: snapshot, now: entry.date, size: .medium)
                case .systemLarge, .systemExtraLarge:
                    HomeGlucoseView(snapshot: snapshot, now: entry.date, size: .large)
                default:
                    rectangularGlurooLayout
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(widgetBlack)
        .containerBackground(for: .widget) {
            isHomeScreen ? HomeGlucoseView.background : widgetBlack
        }
        // Fill the system widget slot edge-to-edge (no safe-area inset band inside the slot).
        .ignoresSafeArea()
        // Without fullColor, Lock Screen often uses vibrant mode and washes out solid black.
        .environment(\.widgetRenderingMode, .fullColor)
    }

    // MARK: Lock Screen rectangular (Gluroo-style)

    private var rectangularGlurooLayout: some View {
        ZStack {
            Color.black
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(alignment: .top, spacing: 0) {
                glurooSidebar(compact: true)
                VStack(alignment: .leading, spacing: 6) {
                    glurooHeaderRow(compact: true)
                    GlurooStyleChart(points: snapshot.chartPointsMmol(), chartHeight: 44, axisFontSize: 8)
                }
                .padding(.leading, 4)
                .padding(.trailing, 4)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.black)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .compositingGroup()
    }

    private func glurooSidebar(compact: Bool) -> some View {
        let iconSize: CGFloat = compact ? 10 : 12
        let valueFont: Font = compact ? .system(size: 10, weight: .semibold) : .system(size: 12, weight: .semibold)
        return VStack(spacing: compact ? 6 : 10) {
            Text("V")
                .font(.system(size: compact ? 11 : 13, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.4))
            Spacer(minLength: 0)
            if AppFlavor.advice {
                HStack(spacing: 4) {
                    Image(systemName: "fork.knife")
                        .font(.system(size: iconSize - 1, weight: .medium))
                    Text(cobText)
                }
                .font(valueFont)
                .foregroundStyle(glurooCobColor)
                HStack(spacing: 4) {
                    Image(systemName: "syringe.fill")
                        .font(.system(size: iconSize - 1, weight: .medium))
                    Text(iobShortText)
                }
                .font(valueFont)
                .foregroundStyle(glurooIobColor)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, compact ? 6 : 12)
        .padding(.horizontal, compact ? 6 : 9)
        .frame(width: compact ? 48 : 56)
        .frame(maxHeight: .infinity)
        .background(glurooSidebarFill)
    }

    private func glurooHeaderRow(compact: Bool) -> some View {
        let u = snapshot.glucoseUnit
        let curStr = snapshot.glucoseValue.map { formatNumberInDisplayUnit($0, unit: u) } ?? "--"
        let numberFont: Font = compact
            ? .system(size: 32, weight: .bold, design: .rounded)
            : .system(size: 42, weight: .bold, design: .rounded)
        let brandFont: Font = compact
            ? .system(size: 10, weight: .semibold, design: .default)
            : .system(size: 12, weight: .semibold, design: .default)
        let sideFont: Font = compact
            ? .system(size: 11, weight: .semibold, design: .rounded)
            : .system(size: 13, weight: .semibold, design: .rounded)
        let ageFont: Font = compact
            ? .system(size: 10, weight: .medium, design: .rounded)
            : .system(size: 12, weight: .medium, design: .rounded)

        let currentMmol: Double = {
            guard let v = snapshot.glucoseValue else { return 5.5 }
            return GlucoseUnit.toMmol(v, unit: u)
        }()
        let glucoseColor = segmentColorMmol(currentMmol)

        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("Glucose")
                .font(brandFont)
                .foregroundStyle(.white.opacity(0.72))
                .frame(width: compact ? 54 : 68, alignment: .leading)

            Group {
                if let predMmol = snapshot.twoHourPredictionMmol {
                    let predVal = GlucoseUnit.fromMmol(predMmol, displayUnit: u)
                    let predStr = formatNumberInDisplayUnit(predVal, unit: u)
                    HStack(alignment: .firstTextBaseline, spacing: compact ? 4 : 6) {
                        Text(curStr)
                            .lineLimit(1)
                            .minimumScaleFactor(0.35)
                        Text(widgetGlucoseArrowCharacter)
                        Text(predStr)
                            .lineLimit(1)
                            .minimumScaleFactor(0.35)
                    }
                    .font(numberFont)
                    .foregroundStyle(glucoseColor)
                } else {
                    Text(formatGlucoseValue(snapshot))
                        .font(numberFont)
                        .foregroundStyle(glucoseColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.35)
                }
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .trailing, spacing: 2) {
                if !formatDeltaDisplay(snapshot).isEmpty {
                    Text(formatDeltaDisplay(snapshot))
                        .font(sideFont)
                        .foregroundStyle(.white)
                }
                WidgetReadingAgeLabel(savedAt: snapshot.readingAgeStart, font: ageFont)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    // MARK: Other lock / home layouts

    private var circularLayout: some View {
        VStack(spacing: 1) {
            Text(glucoseHeadline(snapshot))
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.45)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            GlucoseSparkline(points: snapshot.chartPointsMmol())
                .frame(height: 12)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            if AppFlavor.advice {
                VStack(spacing: 0) {
                    Text(cobText)
                        .font(.system(size: 8, weight: .semibold))
                        .monospacedDigit()
                    Text(iobText)
                        .font(.system(size: 8, weight: .semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.9))
                .minimumScaleFactor(0.5)
            }
        }
    }

    private var inlineLayout: some View {
        HStack(spacing: 5) {
            Text(glucoseHeadline(snapshot))
                .font(.subheadline.weight(.bold))
            if AppFlavor.advice {
                Text(cobText)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                Text(iobText)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .foregroundStyle(.white)
        .minimumScaleFactor(0.7)
        .lineLimit(1)
    }

    private var cobText: String {
        guard let g = snapshot.cobGrams else { return "--" }
        return String(format: "%.0fg", g)
    }

    private var iobText: String {
        guard let u = snapshot.iobUnits else { return "--" }
        return String(format: "%.2f", u)
    }

    private var iobShortText: String {
        guard let u = snapshot.iobUnits else { return "--" }
        return String(format: "%.1fu", u)
    }
}

// MARK: - Home Screen (card)

/// Home Screen widgets: value and status, the last hours with the target band, then what is still active.
struct HomeGlucoseView: View {
    enum Size { case small, medium, large }

    static let background = Color(red: 0.098, green: 0.129, blue: 0.188)
    private static let line = Color(red: 0.16, green: 0.85, blue: 0.70)

    let snapshot: LockScreenWidgetSnapshot
    let now: Date
    let size: Size

    private var big: Bool { size == .large }
    private var stale: Bool { snapshot.glucoseValue == nil || snapshot.isStale(at: now) }

    var body: some View {
        content
            .padding(big ? 16 : 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Self.background)
            .monospacedDigit()
            .lineLimit(1)
    }

    @ViewBuilder private var content: some View {
        switch size {
        case .small:
            VStack(alignment: .leading, spacing: 5) {
                header
                reading
                chart
                tiles
            }
        case .medium:
            // Too short to stack everything: the numbers on the left, the history beside them.
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    header
                    Spacer(minLength: 0)
                    value
                    forecastLine
                    Spacer(minLength: 0)
                    statusRow
                }
                .frame(width: 128, alignment: .leading)
                VStack(spacing: 6) {
                    chart
                    tiles
                }
            }
        case .large:
            VStack(alignment: .leading, spacing: 10) {
                header
                reading
                forecastLine
                chart
                timeAxis
                tiles
            }
        }
    }

    /// Where "now" sits across the chart: the rest is room for the dot and, when there is one, the forecast.
    private func nowShare(hasForecast: Bool) -> CGFloat { hasForecast ? 0.82 : 0.96 }

    private var reading: some View {
        HStack(alignment: .center, spacing: 4) {
            value
            Spacer(minLength: 0)
            statusColumn
        }
    }

    @ViewBuilder private var tiles: some View {
        if AppFlavor.advice {
            HStack(spacing: big ? 10 : 6) {
                tile("COB", stale ? nil : snapshot.cobGrams.map { String(format: "%.0f g", $0) }, icon: "fork.knife",
                     color: .orange)
                tile("IOB", stale ? nil : snapshot.iobUnits.map { String(format: "%.2f u", $0) }, icon: "syringe.fill",
                     color: Color(red: 0.25, green: 0.6, blue: 1))
            }
        }
    }

    /// The 2 h number, on the sizes with room for it; nothing when the app sends no forecast.
    @ViewBuilder private var forecastLine: some View {
        if !stale, let mmol = snapshot.twoHourPredictionMmol {
            let shown = GlucoseUnit.fromMmol(mmol, displayUnit: snapshot.glucoseUnit)
            Text("In 2h: \(formatNumberInDisplayUnit(shown, unit: snapshot.glucoseUnit))")
                .font(.system(size: big ? 14 : 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    /// Times under the large chart: the start, the middle and the latest reading.
    @ViewBuilder private var timeAxis: some View {
        let points = snapshot.chartPointsMmol()
        if points.count >= 2, let start = points.first?.time, let end = points.last?.time {
            // Ends under the "now" dot, not at the right edge, where the forecast is.
            let share = nowShare(hasForecast: !stale && snapshot.twoHourPredictionMmol != nil)
            GeometryReader { geo in
              HStack {
                Text(start, style: .time)
                Spacer()
                Text(start.addingTimeInterval(end.timeIntervalSince(start) / 2), style: .time)
                Spacer()
                Text(end, style: .time)
              }
              .frame(width: geo.size.width * share)
            }
            .frame(height: 12)
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.5))
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: big ? 15 : 11, weight: .semibold))
                .foregroundStyle(Self.line)
                .frame(width: big ? 30 : 22, height: big ? 30 : 22)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 0) {
                Text("Glucose Monitor").font(.system(size: big ? 15 : 11, weight: .semibold)).foregroundStyle(.white)
                Text(ageText).font(.system(size: big ? 11 : 9)).foregroundStyle(.white.opacity(0.55))
            }
            .minimumScaleFactor(0.7)
        }
    }

    private var value: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(stale ? "--" : snapshot.glucoseValue.map { formatNumberInDisplayUnit($0, unit: snapshot.glucoseUnit) } ?? "--")
                .font(.system(size: big ? 48 : 31, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text(snapshot.glucoseUnit).font(.system(size: big ? 14 : 9, weight: .medium)).foregroundStyle(.white.opacity(0.55))
        }
        .minimumScaleFactor(0.6)
        .layoutPriority(1)
    }

    private var statusColumn: some View {
        VStack(alignment: .trailing, spacing: 2) { statusItems }.minimumScaleFactor(0.7)
    }

    private var statusRow: some View {
        HStack(spacing: 5) { statusItems }.minimumScaleFactor(0.6)
    }

    @ViewBuilder private var statusItems: some View {
        if stale {
            Text("No new data").font(.system(size: big ? 13 : 9, weight: .semibold)).foregroundStyle(.orange)
        } else {
            if let status = snapshot.status {
                let badge = Self.badge(status)
                Text("\u{25CF} \(badge.label)")
                    .font(.system(size: big ? 13 : 9, weight: .semibold))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badge.color.opacity(0.18), in: Capsule())
            }
            if let trend = Self.trend(snapshot.trendArrow) {
                Text(trend).font(.system(size: big ? 14 : 10, weight: .semibold)).foregroundStyle(.cyan)
            }
        }
    }

    /// The same names and colours as the dashboard badge.
    static func badge(_ status: String) -> (label: String, color: Color) {
        switch status.lowercased() {
        case "critical": return ("Critical", .red)
        case "low": return ("Low", .orange)
        case "high": return ("High", Color(red: 0.95, green: 0.65, blue: 0.1))
        default: return ("Normal", .green)
        }
    }

    static func trend(_ arrow: String?) -> String? {
        let words = ["\u{2191}\u{2191}": "Rising fast", "\u{2191}": "Rising", "\u{2197}": "Rising slowly",
                     "\u{2192}": "Stable", "\u{2198}": "Falling slowly", "\u{2193}": "Falling",
                     "\u{2193}\u{2193}": "Falling fast"]
        guard let arrow, let word = words[arrow] else { return nil }
        return "\(arrow) \(word)"
    }

    /// History over the 4-10 mmol/L band; a dashed step to the 2 h forecast only when the app sends one.
    private var chart: some View {
        Canvas { ctx, size in
            let points = snapshot.chartPointsMmol()
            guard points.count >= 2, let start = points.first?.time, let end = points.last?.time else { return }
            let forecast = stale ? nil : snapshot.twoHourPredictionMmol
            let values = points.map(\.mmol) + [forecast].compactMap { $0 }
            let low = min(3.5, (values.min() ?? 4) - 0.3)
            let high = max(10.5, (values.max() ?? 10) + 0.3)
            func y(_ mmol: Double) -> CGFloat { size.height * CGFloat(1 - (mmol - low) / (high - low)) }
            let span = max(end.timeIntervalSince(start), 1)
            // Room on the right for the dot and, when there is one, the forecast.
            let nowX = size.width * nowShare(hasForecast: forecast != nil)
            func x(_ time: Date) -> CGFloat { nowX * CGFloat(time.timeIntervalSince(start) / span) }

            let band = CGRect(x: 0, y: y(mmolRangeHigh), width: size.width, height: y(mmolRangeLow) - y(mmolRangeHigh))
            ctx.fill(Path(roundedRect: band, cornerRadius: 4), with: .color(Self.line.opacity(0.14)))

            var history = Path()
            history.addLines(points.map { CGPoint(x: x($0.time), y: y($0.mmol)) })
            ctx.stroke(history, with: .color(Self.line),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            let dot = CGPoint(x: nowX, y: y(points[points.count - 1].mmol))
            if let forecast {
                var marker = Path()
                marker.addLines([CGPoint(x: nowX, y: 0), CGPoint(x: nowX, y: size.height)])
                ctx.stroke(marker, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                var ahead = Path()
                ahead.addLines([dot, CGPoint(x: size.width, y: y(forecast))])
                ctx.stroke(ahead, with: .color(.white.opacity(0.5)),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 4]))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: dot.x - 3.5, y: dot.y - 3.5, width: 7, height: 7)),
                     with: .color(Self.line))
        }
    }

    private func tile(_ title: String, _ amount: String?, icon: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: big ? 17 : 11, weight: .semibold)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: big ? 11 : 8)).foregroundStyle(.white.opacity(0.6))
                Text(amount ?? "--").font(.system(size: big ? 17 : 11, weight: .bold)).foregroundStyle(.white)
            }
            .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, big ? 8 : 4)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.55)))
    }

    private var ageText: String {
        guard snapshot.glucoseValue != nil else { return "Open the app" }
        let minutes = max(0, Int(now.timeIntervalSince(snapshot.savedAt) / 60))
        if minutes < 1 { return "\u{2022} now" }
        if minutes < 60 { return "\u{2022} \(minutes)m ago" }
        return "\u{2022} \(minutes / 60)h ago"
    }
}

// MARK: - Previews

#Preview(as: .accessoryRectangular) {
    GlucoseLockScreenWidget()
} timeline: {
    GlucoseWidgetEntry(date: .now, snapshot: .preview)
}

#Preview(as: .systemMedium) {
    GlucoseLockScreenWidget()
} timeline: {
    GlucoseWidgetEntry(date: .now, snapshot: .preview)
}

#Preview(as: .accessoryCircular) {
    GlucoseLockScreenWidget()
} timeline: {
    GlucoseWidgetEntry(date: .now, snapshot: .preview)
}

#Preview(as: .systemLarge) {
    GlucoseLockScreenWidget()
} timeline: {
    GlucoseWidgetEntry(date: .now, snapshot: .preview)
}
