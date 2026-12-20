import XCTest
@testable import GlucoseMonitor

/// Pins which banners open the treating-low sheet, what it says, and how it logs more fast carbs.
@MainActor
final class TreatingLowTests: XCTestCase {

    private func strip(reason: String, state: String = "URGENT_LOW", grams: Int? = nil) throws -> WatchStrip {
        let suggestion = grams.map {
            #"{"kind":"CARBS","grams":\#($0),"units":null,"refusalCode":null,"targetMmol":null,"isf":null,"minWithCarbs":null}"#
        } ?? "null"
        let json = """
        {"state":"\(state)","reason":"\(reason)","suggestion":\(suggestion),"low":null,"landing":null,
         "iob":0,"cob":30,"nextCheckAt":"2026-12-04T22:04:00","activityEstimate":"DEFAULT"}
        """
        return try JSONDecoder().decode(WatchStrip.self, from: Data(json.utf8))
    }

    private func note(type: String?, carbs: Double, at date: Date?) -> BackendAPI.GlucoseNote {
        BackendAPI.GlucoseNote(id: UUID().uuidString, timestamp: date, carbs: carbs, insulin: 0, meal: "Hypo treatment",
                               comment: nil, glucoseValue: nil, absorptionMode: nil, nutritionProfile: nil,
                               type: type, photoUrl: nil)
    }

    // MARK: which banners open it

    func testLowNowAndTreatingLowOpenTheSheet() throws {
        XCTAssertTrue(TreatingLow.opens(try strip(reason: "LOW_NOW", grams: 15)))
        XCTAssertTrue(TreatingLow.opens(try strip(reason: "TREATING_LOW")))
    }

    func testOtherBannersKeepScrollingToTheChart() throws {
        XCTAssertFalse(TreatingLow.opens(try strip(reason: "FORECAST_LOW", grams: 15)))
        XCTAssertFalse(TreatingLow.opens(try strip(reason: "CARBS_LANDING")))
        XCTAssertFalse(TreatingLow.opens(try strip(reason: "WATCHING", state: "CALM")))
        XCTAssertFalse(TreatingLow.opens(try strip(reason: "HIGH_FORECAST", state: "URGENT_HIGH")))
    }

    // MARK: what it says

    func testRescueNotes_lastHourHypoTreatmentOnly_oldestFirst() {
        let now = Date()
        let late = note(type: "hypo_treatment", carbs: 15, at: now.addingTimeInterval(-5 * 60))
        let early = note(type: "hypo_treatment", carbs: 30, at: now.addingTimeInterval(-20 * 60))
        let tooOld = note(type: "hypo_treatment", carbs: 20, at: now.addingTimeInterval(-61 * 60))
        let meal = note(type: "normal", carbs: 40, at: now.addingTimeInterval(-10 * 60))
        let undated = note(type: "hypo_treatment", carbs: 10, at: nil)
        let picked = TreatingLow.rescueNotes([late, tooOld, meal, early, undated], now: now)
        XCTAssertEqual(picked.map(\.id), [early.id, late.id])
    }

    func testTakenText() {
        let t1 = Date()
        let t2 = t1.addingTimeInterval(16 * 60)
        XCTAssertNil(TreatingLow.takenText([]))
        XCTAssertEqual(TreatingLow.takenText([note(type: "hypo_treatment", carbs: 30, at: t1)]),
                       "Took 30 g at \(GlucoseText.clock(t1))")
        XCTAssertEqual(TreatingLow.takenText([note(type: "hypo_treatment", carbs: 30, at: t1),
                                              note(type: "hypo_treatment", carbs: 15, at: t2)]),
                       "Took 30 g at \(GlucoseText.clock(t1)), 15 g at \(GlucoseText.clock(t2)) (45 g)")
    }

    func testInstruction() throws {
        XCTAssertEqual(TreatingLow.instruction(try strip(reason: "LOW_NOW", grams: 20), unit: "mmol/L"),
                       "Take 20 g fast carbs")
        XCTAssertEqual(TreatingLow.instruction(try strip(reason: "TREATING_LOW"), unit: "mmol/L"),
                       "Wait until 4.5 mmol/L and holding")
        XCTAssertEqual(TreatingLow.instruction(try strip(reason: "TREATING_LOW"), unit: "mg/dL"),
                       "Wait until 81 mg/dL and holding")
    }

    func testRecheckText() {
        let at = Date()
        XCTAssertEqual(TreatingLow.recheckText(at, now: at.addingTimeInterval(-11.5 * 60)),
                       "Recheck \(GlucoseText.clock(at)) \u{00B7} in 12 min")
        XCTAssertEqual(TreatingLow.recheckText(at, now: at), "Recheck now")
        XCTAssertEqual(TreatingLow.recheckText(at, now: at.addingTimeInterval(60)), "Recheck now")
    }

    func testRescueNoteMatchesTheConfirmNote() {
        let input = TreatingLow.rescueNote(grams: 15, at: Date(), glucoseMmol: 3.4)
        XCTAssertEqual(input.type, "hypo_treatment")
        XCTAssertEqual(input.meal, "Hypo treatment")
        XCTAssertEqual(input.carbs, 15)
        XCTAssertEqual(input.insulin, 0)
        XCTAssertEqual(input.glucoseValue, 3.4)
    }

    func testCustomGrams() {
        XCTAssertEqual(TreatingLow.customGrams("15"), 15)
        XCTAssertEqual(TreatingLow.customGrams("12,5"), 12.5)
        XCTAssertNil(TreatingLow.customGrams("0"))
        XCTAssertNil(TreatingLow.customGrams("101"))
        XCTAssertNil(TreatingLow.customGrams("abc"))
    }

    // MARK: logging more carbs

    /// Skipped where the Keychain can't hold the token (an unsigned `CODE_SIGNING_ALLOWED=NO` run): every
    /// request would then fail with `missingToken` before reaching the stub. Runs in a signed Xcode run.
    private func withStubs(_ body: () async throws -> Void) async throws {
        GlucoseMonitorAPI.storeSessionTokens(accessToken: "test-token", refreshToken: nil)
        try XCTSkipIf(GlucoseMonitorAPI.storedAccessToken() == nil, "Keychain unavailable in an unsigned test run")
        StubURLProtocol.reset()
        // AppState restores notes from the dashboard cache, so one test's logged note would leak into the next.
        DashboardCache.clear()
        URLProtocol.registerClass(StubURLProtocol.self)
        defer {
            URLProtocol.unregisterClass(StubURLProtocol.self)
            StubURLProtocol.reset()
            DashboardCache.clear()
            GlucoseMonitorAPI.clearSession()
        }
        try await body()
    }

    private let createdNote = Data("""
    {"id":"n-1","timestamp":"2026-12-04T22:05:00","carbs":15,"insulin":0,"meal":"Hypo treatment",
     "type":"hypo_treatment"}
    """.utf8)

    /// A plain note would leave the server's event open, and the prompt would then ask for the same carbs.
    func testOpenHypoEvent_isConfirmed_notLoggedAsASecondNote() async throws {
        try await withStubs {
            let open = """
            [{"id":"evt-1","triggerGlucoseMmol":3.4,"state":"OPEN","noteId":null,"detectedAt":null,"resolvedAt":null}]
            """
            let confirmed = """
            {"id":"evt-1","triggerGlucoseMmol":3.4,"state":"CONFIRMED","noteId":"n-1","detectedAt":null,"resolvedAt":null}
            """
            StubURLProtocol.enqueue(path: "/api/hypo-events", .init(status: 200, body: Data(open.utf8)))
            StubURLProtocol.enqueue(path: "/api/hypo-events/evt-1/confirm", .init(status: 200, body: Data(confirmed.utf8)))

            let app = AppState()
            let ok = await app.logRescueCarbs(grams: 15)

            // No note is stubbed: a POST /api/notes/ would get a 404 and turn this into a failure.
            XCTAssertTrue(ok)
            XCTAssertEqual(StubURLProtocol.hits(for: "/api/hypo-events/evt-1/confirm"), 1)
            XCTAssertNil(app.openHypoEvent)
            XCTAssertFalse(app.notes.contains { $0.id == "n-1" })
        }
    }

    func testNoOpenEvent_logsAHypoTreatmentNote() async throws {
        try await withStubs {
            StubURLProtocol.enqueue(path: "/api/hypo-events", .init(status: 200, body: Data("[]".utf8)))
            StubURLProtocol.enqueue(path: "/api/notes", .init(status: 200, body: createdNote))

            let app = AppState()
            let ok = await app.logRescueCarbs(grams: 15)

            XCTAssertTrue(ok)
            XCTAssertEqual(StubURLProtocol.hits(for: "/api/hypo-events/evt-1/confirm"), 0)
            XCTAssertTrue(app.notes.contains { $0.id == "n-1" && $0.type == "hypo_treatment" })
        }
    }

    func testFailedNote_returnsFalseSoTheSheetOffersARetry() async throws {
        try await withStubs {
            StubURLProtocol.enqueue(path: "/api/hypo-events", .init(status: 200, body: Data("[]".utf8)))
            StubURLProtocol.enqueue(path: "/api/notes", .jsonError(status: 500, message: "boom"))

            let ok = await AppState().logRescueCarbs(grams: 15)

            XCTAssertFalse(ok)
        }
    }
}
