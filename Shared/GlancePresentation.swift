import Foundation
import SwiftUI

/// What the Apple Watch screen and complication draw from a glance, with the phone's rules:
/// an old or flagged reading is greyed and loses its forecast and strip; an expired dose and a strip
/// from a calculation over 10 min old are never shown.
struct GlancePresentation: Equatable {

    struct Banner: Equatable {
        let title: String
        let detail: String
        /// Red (urgent) or green (calm) for a strip; stale banners are orange and never urgent.
        let urgent: Bool
    }

    enum RangeColor: Equatable { case low, inRange, high, urgent, none }

    /// A reading older than this is not shown as current (`CgmFreshnessService.MAX_AGE`, `LockScreenWidgetSnapshot.staleAfter`).
    static let staleAfter: TimeInterval = 15 * 60
    /// A strip from a calculation older than this is not shown (`AppState.watchStripMaxAge`).
    static let stripMaxAge: TimeInterval = 600

    let valueText: String
    let arrow: String
    let unitLabel: String
    let readingAt: Date?
    let isStale: Bool
    let predictionText: String?
    let rangeColor: RangeColor
    let stale: Banner?
    let strip: Banner?
    /// The dashboard badge's name for the value ("low", "normal", "high", "critical"). Nil when stale.
    let status: String?
    /// "--" when the server's numbers can't be shown as current.
    let cobText: String
    let iobText: String
    let history: [WatchGlance.Point]
    /// The 2 h forecast in mmol/L, for the chart's dashed step.
    let forecastMmol: Double?

    /// - Parameter lastAttemptFailed: the latest refresh failed; the phone then hides its strip (`calculationsStale`).
    init(glance: WatchGlance, now: Date, fetchedAt: Date, lastAttemptFailed: Bool, unit: String) {
        let reading = glance.reading
        unitLabel = GlucoseText.unitLabel(unit)
        readingAt = reading?.at
        valueText = reading.map { GlucoseText.glucose(mmol: $0.mmol, unit: unit) } ?? "--"
        arrow = reading.map { TrendArrow.display($0.arrow) } ?? ""

        let tooOld = reading.map { now.timeIntervalSince($0.at) > Self.staleAfter } ?? true
        isStale = tooOld || glance.staleCause != .none

        stale = LibreStaleCause(glance.staleCause).map {
            Banner(title: $0.title, detail: $0.detail(lastReading: reading?.at, now: now), urgent: false)
        }

        history = glance.history ?? []
        // COB and IOB age like the strip: they come from the same calculation.
        let current = !isStale && !lastAttemptFailed && now.timeIntervalSince(fetchedAt) <= Self.stripMaxAge
        cobText = (current ? glance.cob : nil).map { String(format: "%.0f g", $0) } ?? "--"
        iobText = (current ? glance.iob : nil).map { String(format: "%.2f u", $0) } ?? "--"

        if isStale {
            status = nil
            forecastMmol = nil
            predictionText = nil
            rangeColor = .none
            strip = nil
            return
        }
        status = reading.map { Self.status($0.mmol) }
        forecastMmol = glance.twoHourPredictionMmol
        predictionText = glance.twoHourPredictionMmol.map { GlucoseText.glucose(mmol: $0, unit: unit) }
        rangeColor = reading.map { Self.color($0.mmol) } ?? .none
        if !lastAttemptFailed, let s = glance.watch, s.isKnown, !s.suggestionExpired(at: now),
           now.timeIntervalSince(fetchedAt) <= Self.stripMaxAge {
            strip = Banner(title: WatchStripText.headline(s, unit: unit), detail: WatchStripText.detail(s, unit: unit),
                           urgent: s.state != .calm)
        } else {
            strip = nil
        }
    }

    /// The backend's `glucoseStatus` thresholds, which the phone's badge shows.
    static func status(_ mmol: Double) -> String {
        if mmol < 3.9 { return "low" }
        if mmol < 10.0 { return "normal" }
        if mmol < 13.9 { return "high" }
        return "critical"
    }

    /// "→ Stable" as on the phone; nil for no or unknown arrow.
    var trendText: String? {
        let words = ["\u{2191}\u{2191}": "Rising fast", "\u{2191}": "Rising", "\u{2197}": "Rising slowly",
                     "\u{2192}": "Stable", "\u{2198}": "Falling slowly", "\u{2193}": "Falling",
                     "\u{2193}\u{2193}": "Falling fast"]
        return words[arrow].map { "\(arrow) \($0)" }
    }

    private static func color(_ mmol: Double) -> RangeColor {
        if mmol < 3.5 || mmol >= 14 { return .urgent }
        if mmol < 4.0 { return .low }
        if mmol >= 10.0 { return .high }
        return .inRange
    }
}

/// The home widget's chart on the wrist: the last hours over the 4-10 mmol/L band, a dot at the latest
/// reading and, only when there is a forecast, a dashed step to it.
struct GlanceChart: View {
    static let line = Color(red: 0.16, green: 0.85, blue: 0.70)

    let history: [WatchGlance.Point]
    let forecastMmol: Double?

    var body: some View {
        Canvas { ctx, size in
            guard history.count >= 2, let start = history.first?.at, let end = history.last?.at else { return }
            let values = history.map(\.mmol) + [forecastMmol].compactMap { $0 }
            let low = min(3.5, (values.min() ?? 4) - 0.3)
            let high = max(10.5, (values.max() ?? 10) + 0.3)
            func y(_ mmol: Double) -> CGFloat { size.height * CGFloat(1 - (mmol - low) / (high - low)) }
            let nowX = size.width * (forecastMmol == nil ? 0.95 : 0.8)
            func x(_ at: Double) -> CGFloat { nowX * CGFloat((at - start) / max(end - start, 1)) }

            let band = CGRect(x: 0, y: y(10), width: size.width, height: y(4) - y(10))
            ctx.fill(Path(roundedRect: band, cornerRadius: 4), with: .color(Self.line.opacity(0.14)))

            var path = Path()
            path.addLines(history.map { CGPoint(x: x($0.at), y: y($0.mmol)) })
            ctx.stroke(path, with: .color(Self.line), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            let dot = CGPoint(x: nowX, y: y(history[history.count - 1].mmol))
            if let forecastMmol {
                var ahead = Path()
                ahead.addLines([dot, CGPoint(x: size.width, y: y(forecastMmol))])
                ctx.stroke(ahead, with: .color(.white.opacity(0.5)),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 4]))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: dot.x - 3, y: dot.y - 3, width: 6, height: 6)), with: .color(Self.line))
        }
    }
}
