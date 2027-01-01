import ActivityKit
import Charts
import SwiftUI
import WidgetKit

/// The Lock Screen live glucose card and its Dynamic Island forms.
struct GlucoseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GlucoseActivityAttributes.self) { context in
            GlucoseActivityRoot(state: context.state, initial: context.attributes.initial,
                                isStale: context.isStale || context.state.stale)
                .activityBackgroundTint(GlucoseActivityFormat.background)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let stale = context.isStale || state.stale
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    GlucoseActivityValue(state: state, isStale: stale, size: 34)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    GlucoseActivityMeta(state: state, isStale: stale).frame(maxWidth: .infinity, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    GlucoseActivityChart(state: state).frame(height: 64)
                }
            } compactLeading: {
                Text(GlucoseActivityFormat.value(state, stale: stale))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(GlucoseActivityFormat.color(state, stale: stale))
            } compactTrailing: {
                Text(GlucoseActivityFormat.arrow(state))
                    .foregroundStyle(GlucoseActivityFormat.color(state, stale: stale))
            } minimal: {
                Text(GlucoseActivityFormat.value(state, stale: stale))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(GlucoseActivityFormat.color(state, stale: stale))
            }
        }
        // The same card goes to the Apple Watch Smart Stack (watchOS 11), in its own small layout.
        .supplementalActivityFamilies([.small])
    }
}

enum GlucoseActivityFormat {
    /// The app's dashboard palette: deep navy card, glowing teal line, green in range.
    static let background = Color(red: 0.098, green: 0.129, blue: 0.188)
    static let good = Color(red: 0.18, green: 0.75, blue: 0.54)
    static let line = Color(red: 0.16, green: 0.85, blue: 0.70)
    static let cob = Color(red: 0.96, green: 0.88, blue: 0.48)
    static let iob = Color(red: 0.58, green: 0.8, blue: 1)

    private static func isMgdl(_ s: GlucoseActivityAttributes.ContentState) -> Bool { GlucoseUnit.isMgdl(s.unit) }

    static func value(_ s: GlucoseActivityAttributes.ContentState, stale: Bool) -> String {
        guard let v = s.value, !stale else { return "--" }
        return isMgdl(s) ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    static func arrow(_ s: GlucoseActivityAttributes.ContentState) -> String {
        guard let a = s.arrow, !a.isEmpty, a != "?" else { return "\u{2192}" }
        return a
    }

    static func delta(_ s: GlucoseActivityAttributes.ContentState) -> String? {
        s.delta.map { isMgdl(s) ? String(format: "%+.0f", $0) : String(format: "%+.1f", $0) }
    }

    static func color(_ s: GlucoseActivityAttributes.ContentState, stale: Bool) -> Color {
        if stale { return .gray }
        switch s.status ?? "" {
        case GlucoseBand.urgentLow, GlucoseBand.low: return Color(red: 1.0, green: 0.35, blue: 0.35)
        case GlucoseBand.high, GlucoseBand.veryHigh, "critical": return Color(red: 1.0, green: 0.65, blue: 0.25)
        default: return good
        }
    }
}

private struct GlucoseActivityValue: View {
    let state: GlucoseActivityAttributes.ContentState
    let isStale: Bool
    var size: CGFloat = 44

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(GlucoseActivityFormat.value(state, stale: isStale))
                .font(.system(size: size, weight: .semibold, design: .rounded))
            Text(GlucoseActivityFormat.arrow(state)).font(.system(size: size * 0.7, weight: .semibold))
        }
        .foregroundStyle(GlucoseActivityFormat.color(state, stale: isStale))
        .minimumScaleFactor(0.7)
        .lineLimit(1)
    }
}

/// Change since the last reading, and how long ago that reading was (counts up by itself).
private struct GlucoseActivityMeta: View {
    let state: GlucoseActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if isStale {
                Text("No new data").font(.caption.weight(.semibold)).foregroundStyle(.orange)
            } else if let delta = GlucoseActivityFormat.delta(state) {
                Text(delta).font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
            }
            Text(state.readingTime, style: .timer)
                .font(.system(size: 15).monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct GlucoseActivityChart: View {
    let state: GlucoseActivityAttributes.ContentState

    private struct Point: Identifiable { let id: Int; let time: Date; let value: Double }

    private var points: [Point] {
        zip(state.secondsAgo, state.mmol).enumerated().map { i, pair in
            Point(id: i, time: state.readingTime.addingTimeInterval(-Double(pair.0)),
                  value: GlucoseUnit.fromMmol(pair.1, displayUnit: state.unit))
        }
    }

    var body: some View {
        let pts = points
        let lowEdge = GlucoseUnit.fromMmol(3.9, displayUnit: state.unit)
        let highEdge = GlucoseUnit.fromMmol(10.0, displayUnit: state.unit)
        let lo = min(pts.map(\.value).min() ?? lowEdge, lowEdge) - GlucoseUnit.fromMmol(0.5, displayUnit: state.unit)
        let hi = max(pts.map(\.value).max() ?? highEdge, highEdge) + GlucoseUnit.fromMmol(0.5, displayUnit: state.unit)
        if let first = pts.first?.time, let last = pts.last?.time, pts.count >= 2 {
            Chart {
                RectangleMark(xStart: .value("from", first), xEnd: .value("to", last),
                              yStart: .value("low", lowEdge), yEnd: .value("high", highEdge))
                    .foregroundStyle(GlucoseActivityFormat.line.opacity(0.14))
                // The glow: the same line again, wide and faint, underneath.
                ForEach(pts) { p in
                    LineMark(x: .value("time", p.time), y: .value("glucose", p.value), series: .value("s", "glow"))
                        .foregroundStyle(GlucoseActivityFormat.line.opacity(0.28))
                        .lineStyle(StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
                ForEach(pts) { p in
                    LineMark(x: .value("time", p.time), y: .value("glucose", p.value), series: .value("s", "line"))
                        .foregroundStyle(GlucoseActivityFormat.line)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
            }
            .chartYScale(domain: lo...hi)
            .chartYAxis(.hidden)
            .chartPlotStyle { $0.padding(.trailing, 14) }
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour)) { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.12))
                    AxisValueLabel(format: .dateTime.hour(), anchor: .top)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        } else {
            Text("Waiting for readings").font(.footnote).foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The Lock Screen card, in the app's own look: a navy card, the reading and its age on top, the last hours as a
/// glowing line over the target band, and what is on board as small pills.
struct GlucoseActivityCard: View {
    let state: GlucoseActivityAttributes.ContentState
    let initial: String
    let isStale: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Text(initial.isEmpty ? "?" : initial)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.blue.gradient, in: Circle())
                GlucoseActivityValue(state: state, isStale: isStale)
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    GlucoseActivityMeta(state: state, isStale: isStale)
                    HStack(spacing: 6) {
                        // Always shown, so a zero reads as "nothing on board" and not as "missing".
                        pill(state.cobGrams.map { String(format: "%.0f g", $0) } ?? "-- g", "fork.knife",
                             GlucoseActivityFormat.cob)
                        pill(state.iobUnits.map { String(format: "%.1f U", $0) } ?? "-- U", "syringe",
                             GlucoseActivityFormat.iob)
                    }
                }
            }
            GlucoseActivityChart(state: state)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(height: 150)
    }

    private func pill(_ text: String, _ icon: String, _ color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// Picks the layout: the Lock Screen card, or the compact one for the Apple Watch.
struct GlucoseActivityRoot: View {
    let state: GlucoseActivityAttributes.ContentState
    let initial: String
    let isStale: Bool

    var body: some View {
        if family == .small {
            GlucoseActivityWatchCard(state: state, isStale: isStale)
        } else {
            GlucoseActivityCard(state: state, initial: initial, isStale: isStale)
        }
    }

    @Environment(\.activityFamily) private var family
}

/// The card for the Apple Watch Smart Stack: reading, age, the last hours and what is on board.
struct GlucoseActivityWatchCard: View {
    let state: GlucoseActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(GlucoseActivityFormat.value(state, stale: isStale))
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text(GlucoseActivityFormat.arrow(state)).font(.system(size: 18, weight: .semibold))
                Spacer(minLength: 2)
                Text(state.readingTime, style: .timer)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.trailing)
            }
            .foregroundStyle(GlucoseActivityFormat.color(state, stale: isStale))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            GlucoseActivityChart(state: state)
            HStack(spacing: 8) {
                Label(state.cobGrams.map { String(format: "%.0f g", $0) } ?? "-- g", systemImage: "fork.knife")
                    .foregroundStyle(GlucoseActivityFormat.cob)
                Label(state.iobUnits.map { String(format: "%.1f U", $0) } ?? "-- U", systemImage: "syringe")
                    .foregroundStyle(GlucoseActivityFormat.iob)
            }
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
        }
        .padding(.horizontal, 2)
    }
}
