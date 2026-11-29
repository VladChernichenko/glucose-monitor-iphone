import XCTest
@testable import GlucoseMonitor

/// Where "now" comes from (CGM or a logged glucometer value), and the widget snapshot (and so Siri)
/// dating a glucose value by when THAT value was measured, not by the CGM sample time when the value
/// actually came from a logged fingerstick.
@MainActor
final class WidgetValueTimeTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    // MARK: - glucoseSource

    func testFreshCgmWinsOverNewerManual() {
        let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(10), manualMmol: 9.0, manualTime: ago(5), now: now)
        XCTAssertEqual(s, .cgm(mmol: 7.0, time: ago(10)))
    }

    func testSilentCgmAndNewerManualUsesManual() {
        let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(40), manualMmol: 9.0, manualTime: ago(5), now: now)
        XCTAssertEqual(s, .manual(mmol: 9.0, time: ago(5)))
    }

    func testCgmSilentJustOver15MinUsesManual() {
        let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(16), manualMmol: 9.0, manualTime: ago(1), now: now)
        XCTAssertEqual(s, .manual(mmol: 9.0, time: ago(1)))
    }

    /// Sensor silent, but the glucometer value is older than the last CGM reading: keep the CGM.
    func testManualOlderThanLastCgmKeepsCgm() {
        let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(40), manualMmol: 9.0, manualTime: ago(60), now: now)
        XCTAssertEqual(s, .cgm(mmol: 7.0, time: ago(40)))
    }

    func testNoCgmUsesManual() {
        let s = AppState.glucoseSource(cgmMmol: nil, cgmTime: nil, manualMmol: 9.0, manualTime: ago(90), now: now)
        XCTAssertEqual(s, .manual(mmol: 9.0, time: ago(90)))
    }

    func testManualOutsideFourHoursIsIgnored() {
        let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(300), manualMmol: 9.0, manualTime: ago(241), now: now)
        XCTAssertEqual(s, .cgm(mmol: 7.0, time: ago(300)))
        XCTAssertNil(AppState.glucoseSource(cgmMmol: nil, cgmTime: nil, manualMmol: 9.0, manualTime: ago(241), now: now))
    }

    /// Fingerstick 30 min ago while the sensor was down; the sensor now sends a 2-min-old reading.
    func testCgmReturnsAfterManual() {
        let s = AppState.glucoseSource(cgmMmol: 6.5, cgmTime: ago(2), manualMmol: 9.0, manualTime: ago(30), now: now)
        XCTAssertEqual(s, .cgm(mmol: 6.5, time: ago(2)))
    }

    // MARK: - glucoseValueTime

    func testManualSourceDatesTheValueByTheNote() {
        let t = AppState.glucoseValueTime(source: .manual(mmol: 9.0, time: ago(20)), cgmTimestamp: ago(25),
                                          newestHistoryTime: ago(25), now: now)
        XCTAssertEqual(t, ago(20))
    }

    func testCgmSourceDatesTheValueByTheCgmSample() {
        let t = AppState.glucoseValueTime(source: .cgm(mmol: 7.0, time: ago(10)), cgmTimestamp: ago(10),
                                          newestHistoryTime: ago(10), now: now)
        XCTAssertEqual(t, ago(10))
    }

    func testStaleCgmWithoutFingerstickKeepsTheCgmSample() {
        let t = AppState.glucoseValueTime(source: .cgm(mmol: 7.0, time: ago(45)), cgmTimestamp: ago(45),
                                          newestHistoryTime: ago(45), now: now)
        XCTAssertEqual(t, ago(45))
    }

    func testNothingAtAllFallsBackToHistoryThenNow() {
        XCTAssertEqual(AppState.glucoseValueTime(source: nil, cgmTimestamp: nil, newestHistoryTime: ago(7), now: now), ago(7))
        XCTAssertEqual(AppState.glucoseValueTime(source: nil, cgmTimestamp: nil, newestHistoryTime: nil, now: now), now)
    }
}
