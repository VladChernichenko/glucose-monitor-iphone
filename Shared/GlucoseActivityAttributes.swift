import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// The Lock Screen "live" glucose card. The app starts and updates it; the widget extension draws it.
@available(iOS 16.1, *)
struct GlucoseActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// When the sensor took the reading; the card's age counts from here.
        var readingTime: Date
        /// In `unit`; nil when there is no reading.
        var value: Double?
        var unit: String
        var arrow: String?
        /// Change since the previous reading, in `unit`.
        var delta: Double?
        /// A `GlucoseBand` status: "urgent_low", "low", "normal", "high", "very_high".
        var status: String?
        var cobGrams: Double?
        var iobUnits: Double?
        /// The app knows the data source is not delivering.
        var stale: Bool
        /// The last hours, oldest first: seconds before `readingTime`, and the glucose [mmol/L, one decimal].
        var secondsAgo: [Int]
        var mmol: [Double]
    }

    /// The account's initials, for the card's left panel.
    var initial: String
}

@available(iOS 16.1, *)
extension GlucoseActivityAttributes.ContentState {
    /// An update may carry 4 KB; this many points stay far below it.
    static let maxPoints = 60

    init(snapshot s: LockScreenWidgetSnapshot) {
        let sorted = s.chartPoints.sorted { $0.time < $1.time }
        let n = sorted.count
        let picked: [LockScreenWidgetSnapshot.ChartPoint] = n <= Self.maxPoints
            ? sorted
            : (0..<Self.maxPoints).map { sorted[$0 * (n - 1) / (Self.maxPoints - 1)] }
        self.init(
            readingTime: s.savedAt, value: s.glucoseValue, unit: s.glucoseUnit, arrow: s.trendArrow,
            delta: s.deltaValue, status: s.status, cobGrams: s.cobGrams, iobUnits: s.iobUnits,
            stale: s.dataStale == true,
            secondsAgo: picked.map { Int(s.savedAt.timeIntervalSince($0.time)) },
            mmol: picked.map { ($0.mmol * 10).rounded() / 10 })
    }
}
#endif
