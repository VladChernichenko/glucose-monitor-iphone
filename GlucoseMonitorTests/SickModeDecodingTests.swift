import XCTest
@testable import GlucoseMonitor

/// Pins the sick-mode status JSON the backend sends, and that a bad `sickMode` never fails the dashboard.
final class SickModeDecodingTests: XCTestCase {

    private let status = """
    {"active":true,"severity":"MODERATE","since":"2026-11-15T07:30:00","dayNumber":2,"isfPercent":-30,
     "basalNeedPercent":15,"confirmationDue":true,
     "stepUp":{"noteId":"7B1E5A52-3C11-4E4B-8F0A-0A8C5C1D2E3F","toSeverity":"SEVERE","showHelpLine":false}}
    """

    private func calculations(sickMode: String?) -> Data {
        let extra = sickMode.map { ",\"sickMode\":\($0)" } ?? ""
        return Data("""
        {"backendMode":true,"data":{"activeCarbsOnBoard":0,"activeInsulinOnBoard":0,"twoHourPrediction":6.0,
         "fourHourPrediction":6.0,"predictionTrend":"stable","confidence":0.5\(extra)}}
        """.utf8)
    }

    func testDecodesActiveStatusWithStepUp() throws {
        let s = try GlucoseMonitorAPI.jsonDecoder().decode(SickModeStatus.self, from: Data(status.utf8))
        XCTAssertTrue(s.active)
        XCTAssertEqual(s.severity, .moderate)
        XCTAssertEqual(s.dayNumber, 2)
        XCTAssertEqual(s.isfPercent, -30)
        XCTAssertEqual(s.basalNeedPercent, 15)
        XCTAssertTrue(s.confirmationDue)
        XCTAssertEqual(s.stepUp?.toSeverity, .severe)
        XCTAssertEqual(s.stepUp?.noteId, UUID(uuidString: "7B1E5A52-3C11-4E4B-8F0A-0A8C5C1D2E3F"))
        XCTAssertEqual(s.stepUp?.showHelpLine, false)
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: try XCTUnwrap(s.since))
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute], [2026, 11, 15, 7, 30], "wall-clock time, no zone shift")
    }

    func testDecodesInactiveStatusWithNulls() throws {
        let json = #"{"active":false,"severity":null,"since":null,"dayNumber":null,"isfPercent":null,"basalNeedPercent":null,"confirmationDue":false,"stepUp":null}"#
        let s = try GlucoseMonitorAPI.jsonDecoder().decode(SickModeStatus.self, from: Data(json.utf8))
        XCTAssertFalse(s.active)
        XCTAssertNil(s.severity)
        XCTAssertNil(s.since)
        XCTAssertNil(s.stepUp)
    }

    func testUnknownSeverityKeepsTheStatus() throws {
        let newer = status.replacingOccurrences(of: "\"MODERATE\"", with: "\"EXTREME\"")
        let r = try XCTUnwrap(BackendAPI.decodeGlucoseCalculationsResponse(from: calculations(sickMode: newer)))
        XCTAssertEqual(r.sickMode?.active, true)
        XCTAssertEqual(r.sickMode?.severity, .unknown)
        XCTAssertEqual(r.twoHourPrediction, 6.0)
        let s = try XCTUnwrap(r.sickMode)
        XCTAssertEqual(SickModeText.title(s), "Sick · day 2")
    }

    func testUnknownSeverityDecodesAsUnknown() throws {
        let decoder = GlucoseMonitorAPI.jsonDecoder()
        XCTAssertEqual(try decoder.decode([SickSeverity].self, from: Data(#"["MILD","EXTREME","SEVERE_UNRESPONSIVE"]"#.utf8)),
                       [.mild, .unknown, .severeUnresponsive])
        let stepUp = status.replacingOccurrences(of: "\"SEVERE\"", with: "\"CRITICAL\"")
        let s = try decoder.decode(SickModeStatus.self, from: Data(stepUp.utf8))
        XCTAssertEqual(s.stepUp?.toSeverity, .unknown)
        XCTAssertEqual(SickModeText.stepUpQuestion(.unknown), "Treat this as more severe illness?")
        XCTAssertEqual(SickModeText.keepTitle(.unknown), "Keep current")
    }

    func testUnknownSeverityIsNeverOfferedOrSent() throws {
        XCTAssertFalse(SickSeverity.unknown.selectable)
        XCTAssertFalse(SickSeverity.allCases.contains(.unknown))
        XCTAssertFalse(SickModeText.pickerLevels.contains(.unknown))
        XCTAssertEqual(SickSeverityPicker.initialSelection(mode: .change, current: .unknown), .severe)
        XCTAssertThrowsError(try JSONEncoder().encode([SickSeverity.unknown]))
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([SickSeverity.moderate]), as: UTF8.self), #"["MODERATE"]"#)
    }

    func testDashboardCarriesSickModeWhenValid() throws {
        let r = try XCTUnwrap(BackendAPI.decodeGlucoseCalculationsResponse(from: calculations(sickMode: status)))
        XCTAssertEqual(r.sickMode?.severity, .moderate)
    }

    func testAbsentSickModeIsNil() throws {
        let r = try XCTUnwrap(BackendAPI.decodeGlucoseCalculationsResponse(from: calculations(sickMode: nil)))
        XCTAssertNil(r.sickMode)
    }

    func testSevereUnresponsiveIsNeverSelectable() {
        XCTAssertEqual(SickSeverity.allCases.filter(\.selectable), [.mild, .moderate, .severe])
    }
}
