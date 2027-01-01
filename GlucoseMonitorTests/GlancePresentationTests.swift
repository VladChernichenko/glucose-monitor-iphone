import XCTest
@testable import GlucoseMonitor

/// What the Apple Watch screen and complication draw from a glance.
final class GlancePresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_795_512_143)

    // MARK: helpers

    private func stripJSON(state: String, reason: String, kind: String? = nil, units: String = "null",
                           low: (Double, Double)? = nil, landing: (Double, Double)? = nil,
                           nextCheckIn: TimeInterval = 15 * 60) -> String {
        let suggestion = kind.map {
            #"{"kind":"\#($0)","grams":15,"units":\#(units),"refusalCode":null,"targetMmol":6.0,"isf":2.0,"minWithCarbs":4.4}"#
        } ?? "null"
        func point(_ p: (Double, Double)?) -> String {
            p.map { #"{"at":"\#(BackendDate.format(now.addingTimeInterval($0.0)))","mmol":\#($0.1)}"# } ?? "null"
        }
        return """
        {"state":"\(state)","reason":"\(reason)","suggestion":\(suggestion),"low":\(point(low)),"landing":\(point(landing)),
         "iob":1.2,"cob":30,"nextCheckAt":"\(BackendDate.format(now.addingTimeInterval(nextCheckIn)))","activityEstimate":"LEARNED"}
        """
    }

    private func glance(mmol: Double = 6.8, readingAge: TimeInterval = 120, trend: Int? = 3, libre: Bool = true,
                        stale: String = "NONE", prediction: String = "6.2", strip: String = "null") throws -> WatchGlance {
        let at = Int64(now.addingTimeInterval(-readingAge).timeIntervalSince1970 * 1000)
        let json = """
        {"reading":{"mmol":\(mmol),"at":\(at),"trend":\(trend.map(String.init) ?? "null"),"direction":null,"libre":\(libre)},
         "staleCause":"\(stale)","twoHourPredictionMmol":\(prediction),"watch":\(strip)}
        """
        return try JSONDecoder().decode(WatchGlance.self, from: Data(json.utf8))
    }

    private func present(_ g: WatchGlance, unit: String = "mmol/L", fetchedAgo: TimeInterval = 60,
                         lastAttemptFailed: Bool = false) -> GlancePresentation {
        GlancePresentation(glance: g, now: now, fetchedAt: now.addingTimeInterval(-fetchedAgo),
                           lastAttemptFailed: lastAttemptFailed, unit: unit)
    }

    // MARK: tests

    func testFreshMmolReading() throws {
        let p = present(try glance())
        XCTAssertEqual(p.valueText, "6.8")
        XCTAssertEqual(p.arrow, "→")
        XCTAssertEqual(p.unitLabel, "mmol/L")
        XCTAssertEqual(p.predictionText, "6.2")
        XCTAssertFalse(p.isStale)
        XCTAssertEqual(p.rangeColor, .inRange)
        XCTAssertNil(p.stale)
        XCTAssertNil(p.strip)
    }

    func testOldReadingIsStaleAndHidesPredictionAndStrip() throws {
        let p = present(try glance(mmol: 3.2, readingAge: 16 * 60,
                                   strip: stripJSON(state: "URGENT_LOW", reason: "LOW_NOW", kind: "CARBS")))
        XCTAssertTrue(p.isStale)
        XCTAssertNil(p.predictionText)
        XCTAssertNil(p.strip)
        XCTAssertEqual(p.rangeColor, .none)
    }

    func testUpstreamDownShowsStaleBanner() throws {
        let p = present(try glance(stale: "UPSTREAM_DOWN"))
        XCTAssertTrue(p.isStale)
        XCTAssertEqual(p.stale?.title, "LibreLinkUp isn't responding")
        XCTAssertEqual(p.stale?.detail, LibreStaleCause.upstreamDown.detail(lastReading: now.addingTimeInterval(-120), now: now))
        XCTAssertEqual(p.stale?.urgent, false)
    }

    func testExpiredDoseSuggestionHidesStrip() throws {
        let p = present(try glance(mmol: 13, strip: stripJSON(state: "URGENT_HIGH", reason: "HIGH_FORECAST", kind: "INSULIN",
                                                              units: "1.5", landing: (14_400, 14.2), nextCheckIn: -60)))
        XCTAssertNil(p.strip)
    }

    func testOldFetchHidesStrip() throws {
        // The phone hides a strip whose calculation is over 10 min old; a cached complication must too.
        let p = present(try glance(strip: stripJSON(state: "CALM", reason: "WATCHING", landing: (3_600, 7.0))),
                        fetchedAgo: 11 * 60)
        XCTAssertNil(p.strip)
    }

    func testFailedRefreshHidesStrip() throws {
        // The phone hides the strip as soon as a refresh fails (calculationsStale); so must the watch.
        let p = present(try glance(mmol: 13, strip: stripJSON(state: "URGENT_HIGH", reason: "HIGH_FORECAST", kind: "INSULIN",
                                                              units: "1.5", landing: (14_400, 14.2))),
                        lastAttemptFailed: true)
        XCTAssertNil(p.strip)
        XCTAssertEqual(p.valueText, "13.0", "the reading itself is still shown")
    }

    func testStripTextMatchesPhone() throws {
        let g = try glance(mmol: 3.2, strip: stripJSON(state: "URGENT_LOW", reason: "LOW_NOW", kind: "CARBS"))
        let p = present(g)
        let strip = try XCTUnwrap(g.watch)
        XCTAssertEqual(p.strip?.title, WatchStripText.headline(strip, unit: "mmol/L"))
        XCTAssertEqual(p.strip?.detail, WatchStripText.detail(strip, unit: "mmol/L"))
        XCTAssertEqual(p.strip?.urgent, true)
        XCTAssertEqual(p.rangeColor, .urgent)
    }

    func testCalmStripIsNotUrgent() throws {
        let p = present(try glance(strip: stripJSON(state: "CALM", reason: "WATCHING", landing: (3_600, 7.0))))
        XCTAssertEqual(p.strip?.urgent, false)
    }

    func testMgdlUserSeesMgdlEverywhere() throws {
        let p = present(try glance(strip: stripJSON(state: "URGENT_LOW", reason: "FORECAST_LOW", kind: "CARBS",
                                                    low: (1_800, 3.6))), unit: "mg/dL")
        XCTAssertEqual(p.valueText, "123")
        XCTAssertEqual(p.predictionText, "112")
        XCTAssertEqual(p.unitLabel, "mg/dL")
        XCTAssertTrue(p.strip?.title.contains("mg/dL") ?? false, p.strip?.title ?? "no strip")
    }

    func testRangeColors() throws {
        XCTAssertEqual(present(try glance(mmol: 3.4)).rangeColor, .urgent)
        XCTAssertEqual(present(try glance(mmol: 3.8)).rangeColor, .low)
        XCTAssertEqual(present(try glance(mmol: 10.0)).rangeColor, .high)
        XCTAssertEqual(present(try glance(mmol: 14.0)).rangeColor, .urgent)
    }

    func testUnknownArrowShowsFlat() throws {
        XCTAssertEqual(present(try glance(trend: nil)).arrow, "→")
    }

    func testNoReading() throws {
        let json = #"{"reading":null,"staleCause":"NONE","twoHourPredictionMmol":null,"watch":null}"#
        let p = present(try JSONDecoder().decode(WatchGlance.self, from: Data(json.utf8)))
        XCTAssertEqual(p.valueText, "--")
        XCTAssertNil(p.readingAt)
        XCTAssertTrue(p.isStale)
    }

    func testHistoryIobCobAndStatusComeFromTheServer() throws {
        var g = try glance()
        g.history = [WatchGlance.Point(mmol: 6.1, at: 1), WatchGlance.Point(mmol: 6.8, at: 2)]
        g.iob = 0.94
        g.cob = 0
        let p = present(g)
        XCTAssertEqual(p.history.count, 2)
        XCTAssertEqual(p.iobText, "0.94 u")
        XCTAssertEqual(p.cobText, "0 g")
        XCTAssertEqual(p.status, "normal")
    }

    func testIobAndCobAreHiddenWhenTheLastRefreshFailedOrTheFetchIsOld() throws {
        var g = try glance()
        g.iob = 1
        g.cob = 10
        XCTAssertEqual(present(g, lastAttemptFailed: true).iobText, "--")
        XCTAssertEqual(present(g, fetchedAgo: 601).cobText, "--")
    }

    func testAServerWithoutTheNewFieldsStillShows() throws {
        let p = present(try glance())
        XCTAssertTrue(p.history.isEmpty)
        XCTAssertEqual(p.iobText, "--")
    }

    func testWidgetTakesTheServersNewerReading() throws {
        let json = """
        {"reading":{"mmol":7.2,"at":2000000,"trend":3,"direction":null,"libre":true},"staleCause":"NONE",
         "twoHourPredictionMmol":null,"history":[{"mmol":6.9,"at":1000000},{"mmol":7.2,"at":2000000}],"iob":0.4,"cob":0}
        """
        let glance = try JSONDecoder().decode(LockScreenWidgetSnapshot.Glance.self, from: Data(json.utf8))
        var old = LockScreenWidgetSnapshot.empty
        old.savedAt = Date(timeIntervalSince1970: 1000)

        let new = old.applying(glance)

        XCTAssertEqual(new.glucoseValue, 7.2)
        XCTAssertEqual(new.savedAt, Date(timeIntervalSince1970: 2000))
        XCTAssertEqual(new.trendArrow, "→")
        XCTAssertEqual(new.status, "normal")
        XCTAssertEqual(new.iobUnits, 0.4)
        XCTAssertEqual(new.chartPoints.count, 2)

        var newer = new
        newer.savedAt = Date(timeIntervalSince1970: 3000)
        newer.glucoseValue = 5
        XCTAssertEqual(newer.applying(glance).glucoseValue, 5)
    }

    func testSignOutRenewsAnExpiredSessionAndThenRevokesTheNewPair() async {
        var calls: [(String, [String: String])] = []
        await SessionRevoker.revoke(accessToken: "old-a", refreshToken: "old-r", baseURL: "https://x") { request in
            let body = (try? JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())) ?? [:]
            calls.append((request.url!.path, body))
            if request.url!.path == "/api/auth/refresh" {
                return (Data(#"{"accessToken":"new-a","refreshToken":"new-r"}"#.utf8), 200)
            }
            return (Data(), body["accessToken"] == "old-a" ? 400 : 200)
        }
        XCTAssertEqual(calls.map(\.0), ["/api/auth/logout", "/api/auth/refresh", "/api/auth/logout"])
        XCTAssertEqual(calls.last?.1, ["accessToken": "new-a", "refreshToken": "new-r"])
    }
}

/// One set of bands on every screen: "critical" used to mean an urgent low on the phone's
/// Nightscout path and a high on the watch, the widgets and the backend's Libre status.
final class GlucoseBandTests: XCTestCase {

    func test_bandEdges_mmol() {
        XCTAssertEqual(GlucoseBand.status(mmol: 2.9), "urgent_low")
        XCTAssertEqual(GlucoseBand.status(mmol: 3.0), "low")
        XCTAssertEqual(GlucoseBand.status(mmol: 3.8), "low")
        XCTAssertEqual(GlucoseBand.status(mmol: 3.9), "normal")
        XCTAssertEqual(GlucoseBand.status(mmol: 9.9), "normal")
        XCTAssertEqual(GlucoseBand.status(mmol: 10.0), "high")
        XCTAssertEqual(GlucoseBand.status(mmol: 13.9), "very_high")
    }

    func test_phoneWatchAndWidgetAgree() {
        for mmol in stride(from: 2.05, through: 19.95, by: 0.1) { // halfway between band edges
            let mgdl = GlucoseUnit.mmolToMgdl(mmol)
            let expected = GlucoseBand.status(mmol: mmol)
            XCTAssertEqual(GlancePresentation.status(mmol), expected, "watch at \(mmol)")
            XCTAssertEqual(BackendAPI.glucoseStatus(mgdl, unit: "mg/dL"), expected, "phone at \(mmol)")
        }
    }

    func test_readingBandIgnoresBackendCritical() {
        // The backend's Libre status calls 15 mmol/L "critical"; the badge goes by the value.
        let high = GlucoseMonitorAPI.LibreGlucoseCurrent(timestamp: nil, value: 15, trend: nil, trendArrow: nil,
                                                         status: "critical", unit: "mmol/L")
        XCTAssertEqual(high.band, "very_high")
        let low = GlucoseMonitorAPI.LibreGlucoseCurrent(timestamp: nil, value: 50, trend: nil, trendArrow: nil,
                                                        status: "critical", unit: "mg/dL")
        XCTAssertEqual(low.band, "urgent_low")
    }

    func test_labels() {
        XCTAssertEqual(GlucoseBand.label("urgent_low"), "Urgent low")
        XCTAssertEqual(GlucoseBand.label("very_high"), "Very high")
        XCTAssertNil(GlucoseBand.label("unknown"))
    }
}
