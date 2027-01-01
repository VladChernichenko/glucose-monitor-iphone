import XCTest
@testable import GlucoseMonitor

@available(iOS 16.1, *)
final class LiveActivityStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(points: Int, step: TimeInterval = 300, stale: Bool? = nil) -> LockScreenWidgetSnapshot {
        let pts = (0..<points).map { i in
            LockScreenWidgetSnapshot.ChartPoint(time: now.addingTimeInterval(-Double(points - 1 - i) * step),
                                                mmol: 6.04 + Double(i % 7) * 0.31)
        }
        return LockScreenWidgetSnapshot(savedAt: now, glucoseValue: 6.8, glucoseUnit: "mmol/L", trendArrow: "\u{2192}",
                                        deltaValue: 0.6, cobGrams: 12, iobUnits: 1.5, chartPoints: pts,
                                        dataStale: stale, status: "normal")
    }

    func testCopiesTheHeadlineFields() {
        let s = GlucoseActivityAttributes.ContentState(snapshot: snapshot(points: 10, stale: true))
        XCTAssertEqual(s.value, 6.8)
        XCTAssertEqual(s.unit, "mmol/L")
        XCTAssertEqual(s.arrow, "\u{2192}")
        XCTAssertEqual(s.delta, 0.6)
        XCTAssertEqual(s.status, "normal")
        XCTAssertEqual(s.cobGrams, 12)
        XCTAssertEqual(s.iobUnits, 1.5)
        XCTAssertTrue(s.stale)
        XCTAssertEqual(s.readingTime, now)
    }

    func testPointsAreOldestFirstAndMeasuredBackFromTheReading() {
        let s = GlucoseActivityAttributes.ContentState(snapshot: snapshot(points: 5))
        XCTAssertEqual(s.secondsAgo, [1200, 900, 600, 300, 0])
        XCTAssertEqual(s.mmol.count, 5)
    }

    func testValuesAreRoundedToOneDecimal() {
        let s = GlucoseActivityAttributes.ContentState(snapshot: snapshot(points: 3))
        for v in s.mmol { XCTAssertEqual(v * 10, (v * 10).rounded(), accuracy: 1e-9) }
    }

    func testLongHistoryIsThinnedKeepingBothEnds() {
        let s = GlucoseActivityAttributes.ContentState(snapshot: snapshot(points: 288))
        XCTAssertEqual(s.mmol.count, GlucoseActivityAttributes.ContentState.maxPoints)
        XCTAssertEqual(s.secondsAgo.first, 287 * 300)
        XCTAssertEqual(s.secondsAgo.last, 0)
        XCTAssertEqual(s.secondsAgo, s.secondsAgo.sorted(by: >))
    }

    func testUpdateStaysWellUnderTheFourKilobyteLimit() throws {
        let s = GlucoseActivityAttributes.ContentState(snapshot: snapshot(points: 288))
        XCTAssertLessThan(try JSONEncoder().encode(s).count, 2_000)
    }

    func testNoHistoryGivesEmptySeries() {
        let s = GlucoseActivityAttributes.ContentState(snapshot: snapshot(points: 0))
        XCTAssertTrue(s.mmol.isEmpty)
        XCTAssertTrue(s.secondsAgo.isEmpty)
    }
}
