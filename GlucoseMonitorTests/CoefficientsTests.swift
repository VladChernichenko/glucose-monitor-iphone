import XCTest
@testable import GlucoseMonitor

final class CoefficientsTests: XCTestCase {
    private let decoder = GlucoseMonitorAPI.jsonDecoder()
    private typealias Window = BackendAPI.IsfMealWindowSuggestion.WindowProposal

    private func suggestion(_ windows: String) throws -> BackendAPI.IsfMealWindowSuggestion {
        try decoder.decode(BackendAPI.IsfMealWindowSuggestion.self,
                           from: Data(#"{"show": false, "windows": [\#(windows)]}"#.utf8))
    }

    private func window(_ fields: String) throws -> Window {
        try XCTUnwrap(try suggestion(#"{"mealWindow":"BREAKFAST",\#(fields)}"#).windows.first)
    }

    private let changed = """
    {"mealWindow":"BREAKFAST","proposedIsf":2.2,"currentIsf":2.0,"hasData":true,"currentCsf":2.0,"proposedCsf":2.5,
     "ratioHasData":true,"currentGramsPerUnit":10.0,"impliedGramsPerUnit":8.8}
    """

    // MARK: Grid cells

    func testCellsShowCurrentToProposedWhenChanged() throws {
        let w = try XCTUnwrap(try suggestion(changed).windows.first)
        XCTAssertEqual(w.isfCell, CoefficientCell(text: "2.00 → 2.20", kind: .changed))
        XCTAssertEqual(w.carbCoefficientCell, CoefficientCell(text: "2.00 → 2.50", kind: .changed))
        XCTAssertEqual(w.carbRatioCell, CoefficientCell(text: "10.0 → 8.8", kind: .changed))
    }

    func testCellsShowTheCurrentValueWhenUnchanged() throws {
        let w = try window(#""proposedIsf":null,"currentIsf":2.0,"hasData":false,"currentCsf":2.0,"currentGramsPerUnit":10.0,"impliedGramsPerUnit":10.04"#)
        XCTAssertEqual(w.isfCell, CoefficientCell(text: "2.00", kind: .same))
        XCTAssertEqual(w.carbCoefficientCell, CoefficientCell(text: "2.00", kind: .same))
        XCTAssertEqual(w.carbRatioCell, CoefficientCell(text: "10.0", kind: .same))
    }

    func testCellsSayNoDataWhenNothingIsKnown() throws {
        let w = try window(#""hasData":false"#)
        XCTAssertEqual(w.isfCell, .noData)
        XCTAssertEqual(w.carbCoefficientCell, .noData)
        XCTAssertEqual(w.carbRatioCell, .noData)
        XCTAssertEqual(CoefficientCell.noData.text, "no data")
    }

    func testCellsWithoutCurrentValueShowTheProposal() throws {
        let w = try window(#""proposedIsf":2.1,"hasData":true,"proposedCsf":1.5,"ratioHasData":true,"impliedGramsPerUnit":14.0"#)
        XCTAssertEqual(w.isfCell, CoefficientCell(text: "— → 2.10", kind: .changed))
        XCTAssertEqual(w.carbCoefficientCell, CoefficientCell(text: "— → 1.50", kind: .changed))
        XCTAssertEqual(w.carbRatioCell, CoefficientCell(text: "— → 14.0", kind: .changed))
    }

    // MARK: Verification field

    private func calculations(_ extra: String) throws -> BackendAPI.GlucoseCalculationsResponse {
        try decoder.decode(BackendAPI.GlucoseCalculationsResponse.self,
                           from: Data(#"{"activeCarbsOnBoard":0,"activeInsulinOnBoard":0,"twoHourPrediction":6\#(extra)}"#.utf8))
    }

    private func date(_ s: String) -> Date { BackendAPI.parseBackendDate(s)! }

    private let active = #","coefficientsVerification":{"active":true,"acceptedAt":"2026-12-27T10:15:00","verifiedUntil":"2026-12-30T10:15:00"}"#

    func testVerificationActive() throws {
        let v = try XCTUnwrap(try calculations(active).coefficientsVerification)
        XCTAssertEqual(v.acceptedAt, date("2026-12-27T10:15:00"))
        XCTAssertEqual(v.verifiedUntil, date("2026-12-30T10:15:00"))
        XCTAssertTrue(v.isActive(at: date("2026-12-28T10:00:00")))
        // A response cached on the device outlives its window.
        XCTAssertFalse(v.isActive(at: date("2026-12-30T10:15:00")))
    }

    func testVerificationExpiredAndNeverAccepted() throws {
        let expired = try XCTUnwrap(try calculations(#","coefficientsVerification":{"active":false,"acceptedAt":"2026-12-20T10:15:00","verifiedUntil":"2026-12-23T10:15:00"}"#).coefficientsVerification)
        XCTAssertFalse(expired.isActive(at: date("2026-12-21T10:00:00")))
        let never = try XCTUnwrap(try calculations(#","coefficientsVerification":{"active":false,"acceptedAt":null,"verifiedUntil":null}"#).coefficientsVerification)
        XCTAssertFalse(never.isActive(at: Date()))
    }

    func testVerificationNullOrAbsent() throws {
        XCTAssertNil(try calculations(#","coefficientsVerification":null"#).coefficientsVerification)
        XCTAssertNil(try calculations("").coefficientsVerification)
    }

    func testVerificationCardText() throws {
        let v = try XCTUnwrap(try calculations(active).coefficientsVerification)
        XCTAssertEqual(v.cardText(at: date("2026-12-27T11:00:00")),
                       "Applied today. The forecast is shown with this note for 3 more days.")
        XCTAssertEqual(v.cardText(at: date("2026-12-28T11:00:00")),
                       "Applied 1 day ago. The forecast is shown with this note for 2 more days.")
        XCTAssertEqual(v.cardText(at: date("2026-12-30T09:00:00")),
                       "Applied 2 days ago. The forecast is shown with this note for 1 more day.")
        XCTAssertNil(v.cardText(at: date("2026-12-31T09:00:00")))
    }

    func testOldBackendPayloadStillDecodes() throws {
        let v = try XCTUnwrap(try calculations(active).coefficientsVerification)
        XCTAssertTrue(v.active)
        XCTAssertNil(v.status)
        XCTAssertNil(v.verdict)
        XCTAssertNil(v.hypoTriggered)
        XCTAssertNil(v.comparedPairs)
        XCTAssertNil(v.errorOldMmol)
        XCTAssertNil(v.errorNewMmol)
        XCTAssertNil(v.hypoBefore)
        XCTAssertNil(v.hypoAfter)
        XCTAssertNil(v.id)
        XCTAssertNil(try suggestion(changed).applyBlockedReason)
    }

    func testVerificationResultFieldsDecode() throws {
        let v = try XCTUnwrap(try calculations(#","coefficientsVerification":{"active":false,"acceptedAt":"2026-12-25T12:00:00.123456","verifiedUntil":"2026-12-28T12:00:00.123456","status":"AWAITING_DECISION","verdict":"WORSE","hypoTriggered":false,"comparedPairs":42,"errorOldMmol":1.2,"errorNewMmol":1.6,"hypoBefore":1,"hypoAfter":2,"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF"}"#).coefficientsVerification)
        XCTAssertNotNil(v.verifiedUntil)
        XCTAssertEqual(v.status, "AWAITING_DECISION")
        XCTAssertEqual(v.verdict, "WORSE")
        XCTAssertEqual(v.hypoTriggered, false)
        XCTAssertEqual(v.comparedPairs, 42)
        XCTAssertEqual(v.errorOldMmol, 1.2)
        XCTAssertEqual(v.errorNewMmol, 1.6)
        XCTAssertEqual(v.hypoBefore, 1)
        XCTAssertEqual(v.hypoAfter, 2)
        XCTAssertEqual(v.id, UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
    }

    // MARK: Blocked Apply

    private func blockedSuggestion(_ reason: String) throws -> BackendAPI.IsfMealWindowSuggestion {
        try decoder.decode(BackendAPI.IsfMealWindowSuggestion.self,
                           from: Data(#"{"show": false, "applyBlockedReason": "\#(reason)", "windows": [\#(changed)]}"#.utf8))
    }

    @MainActor
    func testBlockedSuggestionCannotApply() async throws {
        let blocked = try blockedSuggestion("verification")
        var accepts = 0
        let model = TwinCoefficientsModel(fetch: { blocked }, accept: { accepts += 1 })
        await model.load()
        XCTAssertFalse(model.canApply)
        let applied = await model.apply()
        XCTAssertFalse(applied)
        XCTAssertEqual(accepts, 0)
    }

    func testBlockedReasonText() throws {
        XCTAssertEqual(try blockedSuggestion("verification").applyBlockedText, "Apply is available after the current check ends.")
        XCTAssertEqual(try blockedSuggestion("decision").applyBlockedText, "Decide on the previous change first.")
        XCTAssertEqual(try blockedSuggestion("something_new").applyBlockedText, "Apply is not available right now.")
        XCTAssertNil(try suggestion(changed).applyBlockedText)
    }

    // MARK: Accuracy row

    func testAccuracyText() {
        typealias Rate = BackendAPI.AssistantHitRate
        XCTAssertEqual(TwinCoefficientsText.accuracy(Rate(hits: 23, checks: 31, percent: 74.2)), "74% · 31 checks")
        XCTAssertEqual(TwinCoefficientsText.accuracy(Rate(hits: 4, checks: 5, percent: nil, minChecks: 20)), "Learning · 5 of 20 checks")
        XCTAssertEqual(TwinCoefficientsText.accuracy(nil), "—")
    }

    // MARK: Screen logic

    @MainActor
    func testApplyIsDisabledWhenThereIsNothingToApply() async throws {
        let nothing = try suggestion(#"{"mealWindow":"BREAKFAST","currentIsf":2.0,"hasData":false}"#)
        var accepts = 0
        let model = TwinCoefficientsModel(fetch: { nothing }, accept: { accepts += 1 })
        XCTAssertFalse(model.canApply, "nothing loaded yet")
        await model.load()
        XCTAssertFalse(model.canApply)
        let applied = await model.apply()
        XCTAssertFalse(applied)
        XCTAssertEqual(accepts, 0)
    }

    @MainActor
    func testApplyAcceptsAndReloads() async throws {
        let proposals = try suggestion(changed)
        var fetches = 0, accepts = 0
        let model = TwinCoefficientsModel(fetch: { fetches += 1; return proposals }, accept: { accepts += 1 })
        await model.load()
        XCTAssertTrue(model.canApply, "shown even though the banner's `show` is false")
        let applied = await model.apply()
        XCTAssertTrue(applied)
        XCTAssertEqual(accepts, 1)
        XCTAssertEqual(fetches, 2)
        XCTAssertFalse(model.isBusy)
    }

    @MainActor
    func testFailuresAreReported() async throws {
        struct Failed: Error {}
        let proposals = try suggestion(changed)
        let offline = TwinCoefficientsModel(fetch: { throw Failed() }, accept: {})
        await offline.load()
        XCTAssertTrue(offline.loadFailed)
        XCTAssertFalse(offline.canApply)
        let refused = TwinCoefficientsModel(fetch: { proposals }, accept: { throw Failed() })
        await refused.load()
        let applied = await refused.apply()
        XCTAssertFalse(applied)
        XCTAssertTrue(refused.canApply, "the proposal stays for another try")
    }
}
