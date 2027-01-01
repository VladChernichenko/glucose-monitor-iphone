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

    /// `verifiedUntil` is server time without a zone, so on a phone in another zone it can look past.
    func testRunningVerificationTrustsTheServer() throws {
        let running = #","coefficientsVerification":{"active":%@,"acceptedAt":"2026-12-27T10:15:00","verifiedUntil":"2026-12-30T10:15:00","status":"RUNNING"}"#
        let v = try XCTUnwrap(try calculations(running.replacingOccurrences(of: "%@", with: "true")).coefficientsVerification)
        XCTAssertTrue(v.isActive(at: date("2026-12-30T14:00:00")))
        XCTAssertEqual(v.cardText(at: date("2026-12-30T14:00:00")),
                       "Applied 3 days ago. The forecast is shown with this note for 1 more day.")
        let ended = try XCTUnwrap(try calculations(running.replacingOccurrences(of: "%@", with: "false")).coefficientsVerification)
        XCTAssertFalse(ended.isActive(at: date("2026-12-28T10:00:00")))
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

    // MARK: Uncalibrated dosing inputs

    func testUncalibratedDosingInputsDecode() throws {
        let r = try calculations(#","uncalibratedDosingInputs":["insulin sensitivity","carb ratio"]"#)
        XCTAssertEqual(r.uncalibratedDosingInputs, ["insulin sensitivity", "carb ratio"])
        XCTAssertEqual(r.uncalibratedDosingNote, "Forecast uses default ISF and carb ratio. Set yours in Settings.")
        XCTAssertNil(try calculations(#","uncalibratedDosingInputs":[]"#).uncalibratedDosingNote)
        XCTAssertNil(try calculations(#","uncalibratedDosingInputs":null"#).uncalibratedDosingInputs)
        XCTAssertNil(try calculations("").uncalibratedDosingNote)
        // A malformed value drops only this field.
        let bad = try calculations(#","uncalibratedDosingInputs":"carb ratio""#)
        XCTAssertNil(bad.uncalibratedDosingInputs)
        XCTAssertEqual(bad.twoHourPrediction, 6)
    }

    func testUncalibratedDosingText() {
        typealias R = BackendAPI.GlucoseCalculationsResponse
        XCTAssertEqual(R.uncalibratedDosingText(["insulin sensitivity"]),
                       "Forecast uses default ISF. Set yours in Settings.")
        XCTAssertEqual(R.uncalibratedDosingText(["carb ratio"]),
                       "Forecast uses default carb ratio. Set yours in Settings.")
        XCTAssertEqual(R.uncalibratedDosingText(["insulin sensitivity", "carb ratio", "basal rate"]),
                       "Forecast uses default ISF, carb ratio and other dosing settings. Set yours in Settings.")
        XCTAssertEqual(R.uncalibratedDosingText(["basal rate"]),
                       "Forecast uses default dosing settings. Set yours in Settings.")
        XCTAssertEqual(R.uncalibratedDosingText([" Carb Ratio ", "carb ratio"]),
                       "Forecast uses default carb ratio. Set yours in Settings.")
        XCTAssertNil(R.uncalibratedDosingText([]))
        XCTAssertNil(R.uncalibratedDosingText([""]))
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
        let model = TwinCoefficientsModel(fetch: { blocked }, accept: { _ in accepts += 1 })
        await model.load()
        XCTAssertFalse(model.canApply)
        let outcome = await model.apply()
        XCTAssertEqual(outcome, .ignored)
        XCTAssertEqual(accepts, 0)
    }

    func testBlockedReasonText() throws {
        XCTAssertEqual(try blockedSuggestion("verification").applyBlockedText, "Apply is available after the current check ends.")
        XCTAssertEqual(try blockedSuggestion("decision").applyBlockedText, "Decide on the previous change first.")
        XCTAssertEqual(try blockedSuggestion("basal_first").applyBlockedText, "Check your long-acting insulin first.")
        XCTAssertEqual(try blockedSuggestion("something_new").applyBlockedText, "Apply is not available right now.")
        XCTAssertNil(try suggestion(changed).applyBlockedText)
    }

    // MARK: Proposal token

    private func tokenSuggestion(_ token: String) throws -> BackendAPI.IsfMealWindowSuggestion {
        try decoder.decode(BackendAPI.IsfMealWindowSuggestion.self,
                           from: Data(#"{"show": true, "source": "TWIN", "proposalToken": "\#(token)", "windows": [\#(changed)]}"#.utf8))
    }

    private func conflict(_ message: String) -> Error {
        GlucoseMonitorAPI.APIError.httpStatus(409, #"{"status":409,"message":"\#(message)"}"#)
    }

    @MainActor
    func testApplySendsBackTheTokenOfTheShownSuggestion() async throws {
        let shown = try tokenSuggestion("abc")
        var sent: [String?] = []
        let model = TwinCoefficientsModel(fetch: { shown }, accept: { sent.append($0) })
        await model.load()
        _ = await model.apply()
        XCTAssertEqual(sent, ["abc"])
    }

    func testAcceptBodyCarriesTheTokenOnlyWhenThereIsOne() throws {
        func body(_ token: String?) throws -> NSDictionary {
            let data = try JSONEncoder().encode(BackendAPI.AcceptSuggestionBody(includeRatios: true, proposalToken: token))
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
        }
        XCTAssertEqual(try body("abc"), ["includeRatios": true, "proposalToken": "abc"])
        XCTAssertEqual(try body(nil), ["includeRatios": true])
        XCTAssertNil(try suggestion(changed).proposalToken)
    }

    @MainActor
    func testConflictReloadsAndGivesTheServersReason() async throws {
        var next = [try tokenSuggestion("old"), try tokenSuggestion("new")]
        let error = conflict("The suggestion has changed, please review it again")
        var sent: [String?] = []
        let model = TwinCoefficientsModel(fetch: { next.removeFirst() }, accept: { sent.append($0); throw error })
        await model.load()
        let outcome = await model.apply()
        XCTAssertEqual(outcome, .refused("The suggestion has changed, please review it again"))
        XCTAssertEqual(model.suggestion?.proposalToken, "new")
        XCTAssertEqual(sent, ["old"], "the new proposal is not applied by itself")
    }

    func testConflictReason() {
        XCTAssertEqual(BackendAPI.conflictReason(conflict("Nothing to apply")), "Nothing to apply")
        XCTAssertEqual(BackendAPI.conflictReason(GlucoseMonitorAPI.APIError.httpStatus(409, nil)),
                       "This suggestion has changed. Please check it again.")
        XCTAssertNil(BackendAPI.conflictReason(GlucoseMonitorAPI.APIError.httpStatus(500, #"{"message":"x"}"#)))
    }

    @MainActor
    func testCarbOnlyWindowIsShownAndCanBeApplied() async throws {
        let carbOnly = try suggestion(#"{"mealWindow":"DINNER","currentIsf":2.0,"hasData":false,"currentCsf":2.0,"proposedCsf":2.2,"ratioHasData":true,"currentGramsPerUnit":10.0,"impliedGramsPerUnit":9.1}"#)
        let model = TwinCoefficientsModel(fetch: { carbOnly }, accept: { _ in })
        await model.load()
        XCTAssertTrue(model.canApply)
        let w = try XCTUnwrap(carbOnly.windows.first)
        XCTAssertEqual(w.isfCell, CoefficientCell(text: "2.00", kind: .same))
        XCTAssertEqual(w.carbCoefficientCell, CoefficientCell(text: "2.00 → 2.20", kind: .changed))
        XCTAssertEqual(w.carbRatioCell, CoefficientCell(text: "10.0 → 9.1", kind: .changed))
    }

    // MARK: Long-acting insulin

    private func basal(_ verdict: String?, current: String = "20.0", proposed: String = "null", show: Bool = true,
                       cleanNights: Int = 3, blockers: String = "", stage: String = "BASAL",
                       nights: String = #"{"date":"2026-12-19","verdict":"RISING","startMmol":6.0,"endMmol":10.0,"hours":11.0}"#) throws -> BackendAPI.BasalSuggestion {
        let json = """
        {"show":\(show),"stage":"\(stage)","cleanNights":\(cleanNights),"blockers":[\(blockers)],
         "verdict":\(verdict.map { "\"\($0)\"" } ?? "null"),"currentUnits":\(current),"proposedUnits":\(proposed),
         "nights":[\(nights)]}
        """
        return try decoder.decode(BackendAPI.BasalSuggestion.self, from: Data(json.utf8))
    }

    func testBasalPayloadDecodes() throws {
        let s = try basal("RISING", proposed: "22")
        XCTAssertTrue(s.show)
        XCTAssertEqual(s.cleanNights, 3)
        XCTAssertEqual(s.currentUnits, 20)
        XCTAssertEqual(s.proposedUnits, 22)
        let night = try XCTUnwrap(s.nights?.first)
        XCTAssertEqual(night.dateText, "Dec 19")
        XCTAssertEqual(night.changeText(unit: "mmol/L"), "6.0 → 10.0 mmol/L in 11 h")
        XCTAssertEqual(night.changeText(unit: "mg/dL"), "108 → 180 mg/dL in 11 h")
        XCTAssertEqual(night.verdictText, "Rose")
    }

    func testBasalStageShowsProgressAndBlockers() throws {
        let s = try basal(nil, current: "null", cleanNights: 1,
                          blockers: #""late_meal_or_dose","activity","sensor_gap","sick","no_basal_dose","something_new""#)
        let card = try XCTUnwrap(s.card)
        XCTAssertEqual(card.text, "First, let's check your long-acting insulin. Clean nights: 1 of 3.")
        XCTAssertEqual(card.blockers, [
            "Finish eating and correcting at least 5 hours before morning.",
            "No activity in the evening.",
            "Keep the sensor on all night.",
            "Nights when you are sick don't count.",
            "Log your long-acting dose.",
        ])
        XCTAssertFalse(card.canAccept)
        XCTAssertFalse(card.isAboutDose)
    }

    func testBasalProposalTexts() throws {
        let up = try XCTUnwrap(try basal("RISING", proposed: "22").card)
        XCTAssertEqual(up.text, "Your night glucose rose on 3 clean nights. Consider 22 U of long-acting insulin instead of 20 U.")
        XCTAssertTrue(up.canAccept)
        XCTAssertTrue(up.isAboutDose)
        let down = try XCTUnwrap(try basal("FALLING", current: "7.5", proposed: "6").card)
        XCTAssertEqual(down.text, "Your night glucose fell on 3 clean nights. Consider 6 U of long-acting insulin instead of 7.5 U.")
        XCTAssertTrue(down.canAccept)
    }

    func testBasalWithoutProposedUnitsCannotBeAccepted() throws {
        let low = try XCTUnwrap(try basal("RISING").card)
        XCTAssertEqual(low.text, "Your night glucose rose on 3 clean nights. You had a low recently, so a higher dose is not suggested.")
        let minimum = try XCTUnwrap(try basal("FALLING", current: "1.0").card)
        XCTAssertEqual(minimum.text, "Your night glucose fell on 3 clean nights. Your dose is already at the minimum, so a lower one can't be suggested.")
        let split = "Your long-acting dose is logged as several injections, so no number can be suggested."
        let splitUp = try XCTUnwrap(try basal("RISING", current: "null").card)
        XCTAssertEqual(splitUp.text, "Your night glucose rose on 3 clean nights. " + split)
        let splitDown = try XCTUnwrap(try basal("FALLING", current: "null").card)
        XCTAssertEqual(splitDown.text, "Your night glucose fell on 3 clean nights. " + split)
        for card in [low, minimum, splitUp, splitDown] {
            XCTAssertFalse(card.canAccept)
            XCTAssertTrue(card.isAboutDose)
        }
    }

    func testBasalCardIsHidden() throws {
        XCTAssertNil(try basal("RISING", proposed: "22", show: false).card)
        XCTAssertNil(try basal(nil, show: false, cleanNights: 1).card)
        XCTAssertNil(try basal("FLAT").card, "a flat verdict is only on the Twin screen")
        XCTAssertNil(try basal("SOMETHING_NEW").card)
    }

    func testTwinScreenFlatNights() throws {
        let card = try XCTUnwrap(try basal("FLAT", show: false, stage: "COEFFICIENTS").twinCard)
        XCTAssertEqual(card.text, "Long-acting dose looks right (3 flat nights).")
        XCTAssertFalse(card.isAboutDose)
    }

    func testTwinScreenShowsProgressAfterTheCardWasDismissed() throws {
        let card = try XCTUnwrap(try basal(nil, show: false, cleanNights: 1, blockers: #""activity""#).twinCard)
        XCTAssertEqual(card.text, "First, let's check your long-acting insulin. Clean nights: 1 of 3.")
        XCTAssertEqual(card.blockers, ["No activity in the evening."])
        let working = try XCTUnwrap(try basal(nil, show: false, cleanNights: 2, stage: "COEFFICIENTS").twinCard)
        XCTAssertEqual(working.text, "Clean nights: 2 of 3.", "the long-acting dose does not come first here")
    }

    /// In the 3 days after an answer `proposedUnits` is null for every reason, so no reason may be named.
    func testTwinScreenDoseTextAfterAnAnswer() throws {
        let up = try XCTUnwrap(try basal("RISING", show: false).twinCard)
        XCTAssertEqual(up.text, "Your night glucose rose on 3 clean nights. You have answered this suggestion. It can come back 3 days after your answer.")
        XCTAssertFalse(up.canAccept)
        XCTAssertTrue(up.isAboutDose)
        let down = try XCTUnwrap(try basal("FALLING", show: false).twinCard)
        XCTAssertTrue(down.text.hasPrefix("Your night glucose fell on 3 clean nights. You have answered"))
        let shown = try basal("RISING", proposed: "22")
        XCTAssertEqual(shown.twinCard, shown.card)
        XCTAssertNil(try basal("SOMETHING_NEW", show: false).twinCard)
    }

    func testNoNightsAndNoBlockersSayWhatACleanNightNeeds() throws {
        let needs = ["Finish eating and correcting at least 5 hours before morning.", "No activity in the evening.",
                     "Keep the sensor on all night.", "Log your long-acting dose."]
        XCTAssertEqual(try basal(nil, show: false, cleanNights: 0, nights: "").twinCard?.blockers, needs)
        XCTAssertEqual(try basal(nil, cleanNights: 0, blockers: #""something_new""#, nights: "").card?.blockers, needs)
        XCTAssertEqual(try basal(nil, cleanNights: 1).card?.blockers, [])
    }

    @MainActor
    func testRefusedApplyAlsoReloadsTheLongActingAdvice() async throws {
        let shown = try suggestion(changed)
        let error = conflict("The long-acting insulin dose has to be checked first")
        var reloads = 0
        let refused = TwinCoefficientsModel(fetch: { shown }, accept: { _ in throw error })
        await refused.load()
        _ = await refused.apply(onRefused: { reloads += 1 })
        XCTAssertEqual(reloads, 1)
        let accepted = TwinCoefficientsModel(fetch: { shown }, accept: { _ in })
        await accepted.load()
        _ = await accepted.apply(onRefused: { reloads += 1 })
        XCTAssertEqual(reloads, 1)
    }

    @MainActor
    func testBasalNotFoundOldBackendAndOfflineShowNothing() async throws {
        let errors: [Error] = [GlucoseMonitorAPI.APIError.httpStatus(404, nil), GlucoseMonitorAPI.APIError.httpStatus(500, nil),
                               URLError(.notConnectedToInternet)]
        for error in errors {
            let model = BasalSuggestionModel(fetch: { throw error }, accept: {}, dismiss: {})
            await model.load()
            XCTAssertNil(model.suggestion)
            XCTAssertTrue(model.loadFailed)
        }
    }

    @MainActor
    func testFailedReloadTakesTheOldAdviceAway() async throws {
        var answers: [BackendAPI.BasalSuggestion] = [try basal("RISING", proposed: "22")]
        let model = BasalSuggestionModel(fetch: {
            guard !answers.isEmpty else { throw URLError(.timedOut) }
            return answers.removeFirst()
        }, accept: {}, dismiss: {})
        await model.load()
        XCTAssertNotNil(model.suggestion)
        await model.load()
        XCTAssertNil(model.suggestion)
    }

    /// Signing out while the request is on its way must not bring the old user's dose back.
    @MainActor
    func testClearedWhileLoadingStaysEmpty() async throws {
        let s = try basal("RISING", proposed: "22")
        var clear: () -> Void = {}
        let model = BasalSuggestionModel(fetch: { clear(); return s }, accept: {}, dismiss: {})
        clear = { model.clear() }
        await model.load()
        XCTAssertNil(model.suggestion)
    }

    @MainActor
    func testBasalButtonsAreBusyWhileAnswering() async throws {
        let shown = try basal("RISING", proposed: "22"), hidden = try basal("RISING", show: false)
        var calls: [String] = [], busy: [Bool] = []
        var second: BasalSuggestionModel.Outcome?
        var tapAgain: () async -> Void = {}
        let model = BasalSuggestionModel(fetch: { calls.contains("accept") ? hidden : shown },
                                         accept: { calls.append("accept"); await tapAgain() },
                                         dismiss: { calls.append("dismiss") })
        tapAgain = { busy.append(model.isBusy); second = await model.answer(.dismiss) }
        await model.load()
        let outcome = await model.answer(.accept)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(busy, [true])
        XCTAssertEqual(second, .ignored)
        XCTAssertEqual(calls, ["accept"])
        XCTAssertFalse(model.isBusy)
        XCTAssertNil(model.suggestion?.card, "hidden after the answer")
    }

    @MainActor
    func testBasalAcceptNeedsProposedUnits() async throws {
        let low = try basal("RISING")
        var calls: [String] = []
        let model = BasalSuggestionModel(fetch: { low }, accept: { calls.append("accept") }, dismiss: { calls.append("dismiss") })
        await model.load()
        let accepted = await model.answer(.accept)
        let dismissed = await model.answer(.dismiss)
        XCTAssertEqual(accepted, .ignored)
        XCTAssertEqual(dismissed, .done)
        XCTAssertEqual(calls, ["dismiss"])
    }

    @MainActor
    func testBasalConflictReloadsWithTheReasonAndFailureKeepsTheCard() async throws {
        let shown = try basal("RISING", proposed: "22"), low = try basal("RISING")
        let reason = conflict("A recent low glucose at night rules out an increase")
        var fetches = 0
        let refused = BasalSuggestionModel(fetch: { fetches += 1; return fetches == 1 ? shown : low },
                                           accept: { throw reason }, dismiss: {})
        await refused.load()
        let outcome = await refused.answer(.accept)
        XCTAssertEqual(outcome, .refused("A recent low glucose at night rules out an increase"))
        XCTAssertEqual(refused.suggestion?.card?.canAccept, false)

        let failing = BasalSuggestionModel(fetch: { shown }, accept: { throw URLError(.timedOut) }, dismiss: {})
        await failing.load()
        let failed = await failing.answer(.accept)
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(failing.suggestion?.card?.canAccept, true)
        XCTAssertFalse(failing.isBusy)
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
        let model = TwinCoefficientsModel(fetch: { nothing }, accept: { _ in accepts += 1 })
        XCTAssertFalse(model.canApply, "nothing loaded yet")
        await model.load()
        XCTAssertFalse(model.canApply)
        let outcome = await model.apply()
        XCTAssertEqual(outcome, .ignored)
        XCTAssertEqual(accepts, 0)
    }

    @MainActor
    func testApplyAcceptsAndReloads() async throws {
        let proposals = try suggestion(changed)
        var fetches = 0, accepts = 0
        let model = TwinCoefficientsModel(fetch: { fetches += 1; return proposals }, accept: { _ in accepts += 1 })
        await model.load()
        XCTAssertTrue(model.canApply, "shown even though the banner's `show` is false")
        let outcome = await model.apply()
        XCTAssertEqual(outcome, .applied)
        XCTAssertEqual(accepts, 1)
        XCTAssertEqual(fetches, 2)
        XCTAssertFalse(model.isBusy)
    }

    @MainActor
    func testFailuresAreReported() async throws {
        struct Failed: Error {}
        let proposals = try suggestion(changed)
        let offline = TwinCoefficientsModel(fetch: { throw Failed() }, accept: { _ in })
        await offline.load()
        XCTAssertTrue(offline.loadFailed)
        XCTAssertFalse(offline.canApply)
        let refused = TwinCoefficientsModel(fetch: { proposals }, accept: { _ in throw Failed() })
        await refused.load()
        let outcome = await refused.apply()
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(refused.canApply, "the proposal stays for another try")
    }

    // MARK: Verdict card

    private typealias Verification = BackendAPI.GlucoseCalculationsResponse.CoefficientsVerification

    private let resultId = "6F9619FF-8B86-D011-B42D-00C04FC964FF"

    private func result(_ status: String, _ fields: String = "") throws -> Verification {
        let json = #","coefficientsVerification":{"active":false,"status":"\#(status)","id":"\#(resultId)"\#(fields)}"#
        return try XCTUnwrap(try calculations(json).coefficientsVerification)
    }

    private func emptyDefaults() -> UserDefaults {
        let name = "CoefficientsTests.verdict"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testWorseForecastText() throws {
        let v = try result("AWAITING_DECISION", #","verdict":"WORSE","hypoTriggered":false,"comparedPairs":11,"errorOldMmol":1.3,"errorNewMmol":1.9,"hypoBefore":0,"hypoAfter":0"#)
        XCTAssertEqual(v.verdictText, "The forecast got less accurate: 1.9 vs 1.3 mmol/L over 11 meals and doses.")
        XCTAssertTrue(v.awaitsDecision)
    }

    func testMoreLowsText() throws {
        let v = try result("AWAITING_DECISION", #","hypoTriggered":true,"hypoBefore":1,"hypoAfter":3"#)
        XCTAssertEqual(v.verdictText, "More lows since the change: 3, against 1 before.")
    }

    func testGuardTextWinsOverAccuracy() throws {
        let v = try result("AWAITING_DECISION", #","verdict":"WORSE","hypoTriggered":true,"comparedPairs":11,"errorOldMmol":1.3,"errorNewMmol":1.9,"hypoBefore":1,"hypoAfter":3"#)
        XCTAssertEqual(v.verdictText, "More lows since the change: 3, against 1 before.")
    }

    func testMissingNumbersAreLeftOut() throws {
        let worse = try result("AWAITING_DECISION", #","verdict":"WORSE","comparedPairs":null,"errorOldMmol":null,"errorNewMmol":null"#)
        XCTAssertEqual(worse.verdictText, "The forecast got less accurate.")
        let lows = try result("AWAITING_DECISION", #","hypoTriggered":true,"hypoBefore":null,"hypoAfter":null"#)
        XCTAssertEqual(lows.verdictText, "More lows since the change.")
    }

    func testBetterText() throws {
        let v = try result("CLOSED_KEPT", #","verdict":"BETTER","hypoTriggered":false"#)
        XCTAssertEqual(v.verdictText, "New coefficients checked: the forecast got more accurate.")
        XCTAssertFalse(v.awaitsDecision)
    }

    func testNoDifferenceText() throws {
        XCTAssertEqual(try result("CLOSED_KEPT", #","verdict":"SAME""#).verdictText,
                       "New coefficients checked: no noticeable difference.")
    }

    func testNotEnoughDataText() throws {
        XCTAssertEqual(try result("CLOSED_KEPT", #","verdict":"NOT_ENOUGH_DATA""#).verdictText,
                       "Not enough data to check. New coefficients are kept.")
    }

    func testNoVerdictTextForOtherStates() throws {
        for status in ["RUNNING", "CLOSED_RESTORED", "CANCELLED"] {
            XCTAssertNil(try result(status, #","verdict":"BETTER""#).verdictText, status)
        }
        // Kept by the user after a bad result: nothing left to say.
        XCTAssertNil(try result("CLOSED_KEPT", #","verdict":"WORSE""#).verdictText)
        XCTAssertNil(try result("CLOSED_KEPT", #","hypoTriggered":true"#).verdictText)
        XCTAssertNil(try XCTUnwrap(try calculations(active).coefficientsVerification).verdictText)
    }

    func testNoRunningNoteWhileAwaitingDecision() throws {
        let v = try result("AWAITING_DECISION", #","acceptedAt":"2026-12-25T10:15:00","verifiedUntil":"2026-12-28T10:15:00""#)
        XCTAssertNil(v.cardText(at: date("2026-12-26T10:00:00")))
    }

    func testClosedResultShownOnce() throws {
        let defaults = emptyDefaults()
        let v = try result("CLOSED_KEPT", #","verdict":"BETTER""#)
        XCTAssertTrue(v.shouldShowVerdict(in: defaults))
        v.markVerdictShown(in: defaults)
        XCTAssertFalse(v.shouldShowVerdict(in: defaults))
    }

    func testDecisionStaysUntilAnswered() throws {
        let defaults = emptyDefaults()
        let v = try result("AWAITING_DECISION", #","verdict":"WORSE""#)
        v.markVerdictShown(in: defaults)
        XCTAssertTrue(v.shouldShowVerdict(in: defaults))
        // The same record, kept later with a good verdict, has not been announced yet.
        XCTAssertTrue(try result("CLOSED_KEPT", #","verdict":"SAME""#).shouldShowVerdict(in: defaults))
    }

    /// A refresh that fails after the answer leaves the answered result in `calculations`.
    func testAnsweredDecisionIsNotShownAgain() throws {
        let defaults = emptyDefaults()
        let v = try result("AWAITING_DECISION", #","verdict":"WORSE""#)
        XCTAssertTrue(v.isVerdictVisible(onScreenId: v.id, in: defaults))
        v.markAnswered(in: defaults)
        XCTAssertFalse(v.shouldShowVerdict(in: defaults))
        XCTAssertFalse(v.isVerdictVisible(onScreenId: v.id, in: defaults), "it was on screen when answered")
        let next = try XCTUnwrap(try calculations(#","coefficientsVerification":{"active":false,"status":"AWAITING_DECISION","verdict":"WORSE","id":"00000000-0000-0000-0000-000000000001"}"#).coefficientsVerification)
        XCTAssertTrue(next.isVerdictVisible(onScreenId: v.id, in: defaults), "a later check asks again")
    }

    func testClosedResultStaysWhileItsCardIsOnScreen() throws {
        let defaults = emptyDefaults()
        let v = try result("CLOSED_KEPT", #","verdict":"BETTER""#)
        v.markVerdictShown(in: defaults)
        XCTAssertTrue(v.isVerdictVisible(onScreenId: v.id, in: defaults))
        XCTAssertFalse(v.isVerdictVisible(onScreenId: nil, in: defaults))
    }

    // MARK: Restore / keep

    @MainActor
    func testAnswerCallsTheChosenEndpointThenReloads() async throws {
        let v = try result("AWAITING_DECISION")
        var calls: [String] = []
        let model = VerificationDecisionModel(restore: { calls.append("restore") }, keep: { calls.append("keep") }, defaults: emptyDefaults())
        let restored = await model.answer(.restore, to: v) { calls.append("reload") }
        let kept = await model.answer(.keep, to: v) { calls.append("reload") }
        XCTAssertEqual(restored, .restored)
        XCTAssertEqual(kept, .kept)
        XCTAssertEqual(calls, ["restore", "reload", "keep", "reload"])
        XCTAssertFalse(model.isBusy)
    }

    @MainActor
    func testButtonsStayBusyUntilTheReloadEnds() async throws {
        let v = try result("AWAITING_DECISION")
        let model = VerificationDecisionModel(restore: {}, keep: {}, defaults: emptyDefaults())
        var busy: [Bool] = []
        var second: VerificationDecisionModel.Outcome?
        _ = await model.answer(.keep, to: v) {
            busy.append(model.isBusy)
            second = await model.answer(.restore, to: v) {}
        }
        XCTAssertEqual(busy, [true])
        XCTAssertEqual(second, .ignored, "a second tap is ignored")
    }

    @MainActor
    func testAlreadyClosedIsNotReportedAsSuccess() async throws {
        let v = try result("AWAITING_DECISION")
        let defaults = emptyDefaults()
        let conflict = { throw GlucoseMonitorAPI.APIError.httpStatus(409, nil) }
        for choice in [VerificationDecisionModel.Choice.restore, .keep] {
            var reloads = 0
            let model = VerificationDecisionModel(restore: conflict, keep: conflict, defaults: defaults)
            let outcome = await model.answer(choice, to: v) { reloads += 1 }
            XCTAssertEqual(outcome, .alreadyClosed)
            XCTAssertEqual(reloads, 1)
        }
        XCTAssertFalse(v.shouldShowVerdict(in: defaults))
    }

    @MainActor
    func testAnsweredButtonsAreGoneBeforeTheReload() async throws {
        let v = try result("AWAITING_DECISION")
        let defaults = emptyDefaults()
        let model = VerificationDecisionModel(restore: {}, keep: {}, defaults: defaults)
        var visible: Bool?
        _ = await model.answer(.restore, to: v) { visible = v.isVerdictVisible(onScreenId: v.id, in: defaults) }
        XCTAssertEqual(visible, false)
    }

    @MainActor
    func testFailedAnswerIsReportedAndNothingReloads() async throws {
        let v = try result("AWAITING_DECISION")
        let defaults = emptyDefaults()
        var reloads = 0
        let model = VerificationDecisionModel(restore: {}, keep: { throw GlucoseMonitorAPI.APIError.httpStatus(500, nil) }, defaults: defaults)
        let outcome = await model.answer(.keep, to: v) { reloads += 1 }
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(reloads, 0)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(v.shouldShowVerdict(in: defaults), "it can be answered again")
    }

    func testOutcomeBanners() {
        typealias Outcome = VerificationDecisionModel.Outcome
        XCTAssertEqual(Outcome.restored.banner?.text, "Previous coefficients restored.")
        XCTAssertEqual(Outcome.restored.banner?.kind, .success)
        XCTAssertEqual(Outcome.alreadyClosed.banner?.text, "This was already closed. Check your coefficients in Settings.")
        XCTAssertEqual(Outcome.alreadyClosed.banner?.kind, .warning)
        XCTAssertEqual(Outcome.failed.banner?.text, "Could not save your choice.")
        XCTAssertEqual(Outcome.failed.banner?.kind, .error)
        XCTAssertNil(Outcome.kept.banner)
        XCTAssertNil(Outcome.ignored.banner)
    }
}
