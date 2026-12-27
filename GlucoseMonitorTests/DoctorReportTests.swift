import XCTest
import PDFKit
@testable import GlucoseMonitor

final class DoctorReportTests: XCTestCase {
    private var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    private lazy var from = cal.date(from: DateComponents(year: 2026, month: 12, day: 1))!
    private lazy var to = cal.date(byAdding: .day, value: 2, to: from)!

    private func pts(_ values: [Double], every minutes: Double = 5, start: Date? = nil) -> [GlucoseChartPoint] {
        let s = start ?? from
        return values.enumerated().map { GlucoseChartPoint(time: s.addingTimeInterval(Double($0.offset) * minutes * 60), mmol: $0.element) }
    }

    private func note(_ json: [String: Any]) throws -> BackendAPI.GlucoseNote {
        var obj: [String: Any] = ["id": UUID().uuidString, "carbs": 0.0, "insulin": 0.0, "meal": "x"]
        obj.merge(json) { $1 }
        return try GlucoseMonitorAPI.jsonDecoder().decode(BackendAPI.GlucoseNote.self,
                                                          from: JSONSerialization.data(withJSONObject: obj))
    }

    func testRangesMeanAndGmi() {
        let s = DoctorReportStats.compute(points: pts([2.5, 3.5, 7.0, 7.0, 11.0, 15.0, 7.0, 7.0, 7.0, 7.0]),
                                          notes: [], from: from, to: to, calendar: cal)
        XCTAssertEqual(s.veryLowPct, 10, accuracy: 0.01)
        XCTAssertEqual(s.lowPct, 10, accuracy: 0.01)
        XCTAssertEqual(s.inRangePct, 60, accuracy: 0.01)
        XCTAssertEqual(s.highPct, 10, accuracy: 0.01)
        XCTAssertEqual(s.veryHighPct, 10, accuracy: 0.01)
        let m = s.meanMmol!
        XCTAssertEqual(s.gmiPct!, 3.31 + 0.02392 * m * GlucoseUnit.mgdlPerMmol, accuracy: 0.001)
    }

    func testReadingsOutsidePeriodIgnored() {
        let before = pts([5, 5], start: from.addingTimeInterval(-3600))
        let inside = pts([6, 6, 6])
        let s = DoctorReportStats.compute(points: before + inside, notes: [], from: from, to: to, calendar: cal)
        XCTAssertEqual(s.readings, 3)
    }

    func testLowEventNeedsFifteenMinutes() {
        // 3 readings over 10 min: not an event. 4 readings over 15 min: one event.
        let short = DoctorReportStats.episodes(pts([3.0, 3.2, 3.5, 6, 6]), below: 3.9)
        XCTAssertEqual(short.count, 0)
        let long = DoctorReportStats.episodes(pts([6, 3.0, 3.2, 3.5, 3.6, 6]), below: 3.9)
        XCTAssertEqual(long.count, 1)
    }

    func testGapOverTwentyMinutesSplitsLow() {
        var p = pts([3.0, 3.0, 3.0, 3.0], every: 5)
        p += pts([3.0, 3.0, 3.0, 3.0], every: 5, start: from.addingTimeInterval(3600))
        XCTAssertEqual(DoctorReportStats.episodes(p, below: 3.9).count, 2)
    }

    func testVeryLowIsCountedSeparately() {
        let p = pts([6, 3.5, 3.5, 3.5, 3.5, 6])
        let s = DoctorReportStats.compute(points: p, notes: [], from: from, to: to, calendar: cal)
        XCTAssertEqual(s.lowEpisodes.count, 1)
        XCTAssertEqual(s.veryLowEpisodes.count, 0)
    }

    func testCoverageCountsGapsAsMissing() {
        // One day of readings every 5 min covers all of it; one every 2 h with a day span covers little.
        let full = pts([Double](repeating: 6, count: 288))
        let sFull = DoctorReportStats.compute(points: full, notes: [], from: from, to: cal.date(byAdding: .day, value: 1, to: from)!, calendar: cal)
        XCTAssertEqual(sFull.coveragePct, 100, accuracy: 1)
        let sparse = pts([Double](repeating: 6, count: 12), every: 120)
        let sSparse = DoctorReportStats.compute(points: sparse, notes: [], from: from, to: cal.date(byAdding: .day, value: 1, to: from)!, calendar: cal)
        XCTAssertLessThan(sSparse.coveragePct, 20)
        XCTAssertTrue(sSparse.coverageIsLow)
        XCTAssertFalse(sFull.coverageIsLow)
    }

    func testProfilePercentilesByTimeOfDay() {
        // Ten days of one reading at 08:10: values 1...10 -> median 5.5.
        var p: [GlucoseChartPoint] = []
        for d in 0..<10 {
            let t = cal.date(byAdding: .minute, value: 8 * 60 + 10, to: cal.date(byAdding: .day, value: d, to: from)!)!
            p.append(GlucoseChartPoint(time: t, mmol: Double(d + 1)))
        }
        let s = DoctorReportStats.compute(points: p, notes: [], from: from, to: cal.date(byAdding: .day, value: 10, to: from)!, calendar: cal)
        let bin = s.profile[16]   // 08:00-08:30
        XCTAssertEqual(bin?.p50 ?? 0, 5.5, accuracy: 0.001)
        XCTAssertNil(s.profile[0])
    }

    func testDailyTotalsSeparateRapidBasalAndActivity() throws {
        let t = "2026-12-01T12:00:00"
        let notes = [
            try note(["timestamp": t, "carbs": 40.0, "insulin": 4.0]),
            try note(["timestamp": t, "carbs": 10.0, "insulin": 0.0, "type": "hypo_treatment"]),
            try note(["timestamp": t, "insulin": 18.0, "type": "long_acting"]),
            try note(["timestamp": t, "type": "activity", "carbs": 0.0, "insulin": 0.0])]
        let s = DoctorReportStats.compute(points: pts([6, 6]), notes: notes, from: from, to: to, calendar: cal)
        XCTAssertEqual(s.daily.count, 2)
        XCTAssertEqual(s.daily[0].carbsG, 50)
        XCTAssertEqual(s.daily[0].rapidU, 4)
        XCTAssertEqual(s.daily[0].basalU, 18)
        XCTAssertEqual(s.daily[1].carbsG, 0)
    }

    func testEmptyHistoryHasNoData() {
        let s = DoctorReportStats.compute(points: [], notes: [], from: from, to: to, calendar: cal)
        XCTAssertFalse(s.hasData)
        XCTAssertNil(s.meanMmol)
        XCTAssertEqual(s.inRangePct, 0)
    }

    func testPdfHasTwoPagesInBothUnits() {
        let s = DoctorReportStats.compute(points: pts((0..<200).map { 4 + Double($0 % 9) }), notes: [], from: from, to: to, calendar: cal)
        for unit in ["mmol/L", "mg/dL"] {
            let data = DoctorReportPDF.render(s, unit: unit)
            XCTAssertEqual(PDFDocument(data: data)?.pageCount, 2)
        }
        let empty = DoctorReportStats.compute(points: [], notes: [], from: from, to: to, calendar: cal)
        XCTAssertEqual(PDFDocument(data: DoctorReportPDF.render(empty, unit: "mmol/L"))?.pageCount, 2)
    }
}
