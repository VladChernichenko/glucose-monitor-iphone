import XCTest
@testable import GlucoseMonitor

/// Pins the `watch` JSON, its two lines of text, and when AppState shows it.
@MainActor
final class WatchStripTests: XCTestCase {

    private func response(watch: String?) throws -> BackendAPI.GlucoseCalculationsResponse {
        let w = watch.map { ",\"watch\":\($0)" } ?? ""
        let json = """
        {"activeCarbsOnBoard":0,"activeInsulinOnBoard":1.2,"twoHourPrediction":5.0,"predictionTrend":"falling",
         "confidence":0.8\(w)}
        """.data(using: .utf8)!
        return try JSONDecoder().decode(BackendAPI.GlucoseCalculationsResponse.self, from: json)
    }

    private func strip(state: String = "CALM", reason: String, suggestion: String = "null",
                       low: String = "null", landing: String = "null",
                       iob: String = "1.2", cob: String = "30", activity: String = "LEARNED") throws -> WatchStrip {
        let r = try response(watch: """
        {"state":"\(state)","reason":"\(reason)","suggestion":\(suggestion),"low":\(low),"landing":\(landing),
         "iob":\(iob),"cob":\(cob),"nextCheckAt":"2026-10-31T19:15:00","activityEstimate":"\(activity)"}
        """)
        return try XCTUnwrap(r.watch)
    }

    private let low = #"{"at":"2026-10-31T19:40:00","mmol":3.6}"#
    private let landing = #"{"at":"2026-10-31T23:00:00","mmol":10.4}"#

    private func at(_ s: String) -> String {
        ChatFormatting.clock(BackendAPI.parseBackendDate(s)!)
    }

    // MARK: decoding

    func testDecodesFullWatch() throws {
        let s = try strip(state: "URGENT_LOW", reason: "FORECAST_LOW",
                          suggestion: #"{"kind":"CARBS","grams":15,"units":null,"refusalCode":null,"targetMmol":null,"isf":null,"minWithCarbs":4.4}"#,
                          low: low, landing: landing, activity: "DEFAULT")
        XCTAssertEqual(s.state, .urgentLow)
        XCTAssertEqual(s.reason, .forecastLow)
        XCTAssertEqual(s.suggestion?.kind, .carbs)
        XCTAssertEqual(s.suggestion?.grams, 15)
        XCTAssertEqual(s.suggestion?.minWithCarbs ?? 0, 4.4, accuracy: 0.001)
        XCTAssertEqual(s.low?.mmol ?? 0, 3.6, accuracy: 0.001)
        XCTAssertEqual(s.landing?.mmol ?? 0, 10.4, accuracy: 0.001)
        XCTAssertEqual(s.iob ?? 0, 1.2, accuracy: 0.001)
        XCTAssertEqual(s.cob ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(s.activityEstimate, .default)
        XCTAssertEqual(s.nextCheckAt, BackendAPI.parseBackendDate("2026-10-31T19:15:00"))
        XCTAssertTrue(s.isKnown)
    }

    func testDecodesMissingWatchAsNil() throws {
        XCTAssertNil(try response(watch: nil).watch)
        XCTAssertNil(try response(watch: "null").watch)
    }

    func testUnknownStateHidden() throws {
        let s = try strip(state: "SOMETHING_NEW", reason: "WATCHING")
        XCTAssertEqual(s.state, .unknown)
        XCTAssertFalse(s.isKnown)
        let app = AppState()
        app.calculations = try response(watch: """
        {"state":"SOMETHING_NEW","reason":"WATCHING","nextCheckAt":"2026-10-31T19:15:00"}
        """)
        app.calculationsFetchedAt = Date()
        XCTAssertNotNil(app.calculations?.watch)
        XCTAssertNil(app.visibleWatchStrip)
    }

    // MARK: text

    private let carbs = #"{"kind":"CARBS","grams":15,"units":null,"refusalCode":null,"targetMmol":null,"isf":null,"minWithCarbs":4.4}"#

    func testForecastLowText_mmol() throws {
        let s = try strip(state: "URGENT_LOW", reason: "FORECAST_LOW", suggestion: carbs, low: low)
        XCTAssertEqual(WatchStripText.headline(s, unit: "mmol/L"), "Low likely ~\(at("2026-10-31T19:40:00")) (3.6 mmol/L)")
        XCTAssertEqual(WatchStripText.detail(s, unit: "mmol/L"),
                       "Take 15 g now \u{2192} min 4.4 mmol/L \u{00B7} recheck \(at("2026-10-31T19:15:00"))")
    }

    func testForecastLowText_mgdl() throws {
        let s = try strip(state: "URGENT_LOW", reason: "FORECAST_LOW", suggestion: carbs, low: low)
        XCTAssertEqual(WatchStripText.headline(s, unit: "mg/dL"), "Low likely ~\(at("2026-10-31T19:40:00")) (65 mg/dL)")
        XCTAssertTrue(WatchStripText.detail(s, unit: "mg/dL").contains("min 79 mg/dL"))
    }

    func testCorrectionText_showsTargetAndIsf() throws {
        let s = try strip(state: "URGENT_HIGH", reason: "HIGH_FORECAST",
                          suggestion: #"{"kind":"INSULIN","grams":null,"units":1.55,"refusalCode":null,"targetMmol":5.5,"isf":2.2,"minWithCarbs":null}"#,
                          landing: landing)
        XCTAssertEqual(WatchStripText.headline(s, unit: "mmol/L"), "High ahead: 10.4 mmol/L at \(at("2026-10-31T23:00:00"))")
        XCTAssertEqual(WatchStripText.detail(s, unit: "mmol/L"),
                       "Correction 1.6 U (target 5.5, ISF 2.2) \u{00B7} recheck \(at("2026-10-31T19:15:00"))")
    }

    func testCorrectionText_withRecentInsulin_showsSum() throws {
        let s = try strip(state: "URGENT_HIGH", reason: "HIGH_FORECAST",
                          suggestion: #"{"kind":"INSULIN","grams":null,"units":3.0,"refusalCode":null,"targetMmol":5.5,"isf":2.5,"minWithCarbs":null,"takenUnits":1.0}"#,
                          landing: landing)
        XCTAssertEqual(WatchStripText.detail(s, unit: "mmol/L"),
                       "Correction 3.0 U \u{00B7} with 1.0 U taken = 4.0 U (target 5.5, ISF 2.5) \u{00B7} recheck \(at("2026-10-31T19:15:00"))")
    }

    func testRefusalText_mapsCodes() throws {
        func detail(_ code: String, unit: String = "mmol/L") throws -> String {
            let s = try strip(state: "URGENT_HIGH", reason: "HIGH_FORECAST",
                              suggestion: #"{"kind":"REFUSED","refusalCode":"\#(code)"}"#, landing: landing)
            return WatchStripText.detail(s, unit: unit)
        }
        let tail = " \u{00B7} recheck \(at("2026-10-31T19:15:00"))"
        XCTAssertEqual(try detail("GLUCOSE_BELOW_SAFE_THRESHOLD"), "No dose: glucose under 3.9 mmol/L" + tail)
        XCTAssertEqual(try detail("GLUCOSE_BELOW_SAFE_THRESHOLD", unit: "mg/dL"), "No dose: glucose under 70 mg/dL" + tail)
        XCTAssertEqual(try detail("DOSE_EXCEEDS_MAX_BOLUS"), "No dose: over your safety limit" + tail)
        XCTAssertEqual(try detail("SETTINGS_INVALID"), "No dose: check your ISF settings" + tail)
        XCTAssertEqual(try detail("INSULIN_PARAMS_INCONSISTENT"), "No dose: check your ISF settings" + tail)
        XCTAssertEqual(try detail("WHATEVER"), "No dose: can't calculate" + tail)
    }

    func testRefusalText_readingMismatch() throws {
        let s = try strip(state: "URGENT_HIGH", reason: "HIGH_FORECAST",
                          suggestion: #"{"kind":"REFUSED","refusalCode":"READING_MISMATCH"}"#, landing: landing)
        XCTAssertEqual(WatchStripText.detail(s, unit: "mmol/L"),
                       "No dose: sensor and app readings disagree \u{00B7} recheck \(at("2026-10-31T19:15:00"))")
    }

    func testCorrectionText_mgdlConvertsTargetAndIsf() throws {
        let s = try strip(state: "URGENT_HIGH", reason: "HIGH_FORECAST",
                          suggestion: #"{"kind":"INSULIN","grams":null,"units":1.5,"refusalCode":null,"targetMmol":5.55,"isf":2.2,"minWithCarbs":null}"#,
                          landing: landing)
        XCTAssertEqual(WatchStripText.detail(s, unit: "mg/dL"),
                       "Correction 1.5 U (target 100, ISF 40) \u{00B7} recheck \(at("2026-10-31T19:15:00"))")
    }

    func testWatching_withCorrection_showsUnitsAndSum() throws {
        let s = try strip(reason: "WATCHING",
                          suggestion: #"{"kind":"INSULIN","units":1.5,"targetMmol":5.5,"isf":2.5,"takenUnits":2.6}"#,
                          landing: landing)
        XCTAssertEqual(WatchStripText.detail(s, unit: "mmol/L"),
                       "Lands 10.4 mmol/L by \(at("2026-10-31T23:00:00")) \u{00B7} correction 1.5 U (with 2.6 U taken = 4.1 U)")
        let noTaken = try strip(reason: "WATCHING",
                                suggestion: #"{"kind":"INSULIN","units":1.0,"targetMmol":5.5,"isf":2.5}"#,
                                landing: landing)
        XCTAssertEqual(WatchStripText.detail(noTaken, unit: "mmol/L"),
                       "Lands 10.4 mmol/L by \(at("2026-10-31T23:00:00")) \u{00B7} correction 1.0 U")
    }

    func testAboveTarget_headlineAndCorrection() throws {
        let s = try strip(reason: "ABOVE_TARGET",
                          suggestion: #"{"kind":"INSULIN","units":1.5,"targetMmol":5.5,"isf":2.5}"#,
                          landing: landing, iob: "0.1", cob: "0")
        XCTAssertEqual(s.reason, .aboveTarget)
        XCTAssertEqual(WatchStripText.headline(s, unit: "mmol/L"), "Above target 5.5 mmol/L")
        XCTAssertEqual(WatchStripText.detail(s, unit: "mmol/L"),
                       "Lands 10.4 mmol/L by \(at("2026-10-31T23:00:00")) \u{00B7} correction 1.5 U")
    }

    func testWatchingWithoutLanding_noDetailLine() throws {
        let learned = try strip(reason: "WATCHING", activity: "LEARNED")
        XCTAssertEqual(WatchStripText.detail(learned, unit: "mmol/L"), "")
        let rough = try strip(reason: "WATCHING", activity: "DEFAULT")
        XCTAssertEqual(WatchStripText.detail(rough, unit: "mmol/L"), "")
    }

    func testDipAndWatching_omitActivityEstimate() throws {
        let watching = try strip(reason: "WATCHING", landing: landing, activity: "DEFAULT")
        XCTAssertEqual(WatchStripText.headline(watching, unit: "mmol/L"), "Watching \u{00B7} 1.2 U, 30 g active")
        XCTAssertEqual(WatchStripText.detail(watching, unit: "mmol/L"),
                       "Lands 10.4 mmol/L by \(at("2026-10-31T23:00:00"))")
        let dip = try strip(reason: "DIP_AHEAD", low: low, activity: "DEFAULT")
        XCTAssertEqual(WatchStripText.detail(dip, unit: "mmol/L"),
                       "Dip to 3.6 mmol/L around \(at("2026-10-31T19:40:00")), have 10\u{2013}15 g ready")
        let learned = try strip(reason: "DIP_AHEAD", low: low, activity: "LEARNED")
        XCTAssertFalse(WatchStripText.detail(learned, unit: "mmol/L").contains("rough"))
    }

    // MARK: visibility

    private func app(watch: Bool = true) throws -> AppState {
        let a = AppState()
        a.calculations = try response(watch: watch ? """
        {"state":"CALM","reason":"WATCHING","nextCheckAt":"2026-10-31T19:15:00","activityEstimate":"LEARNED"}
        """ : nil)
        a.calculationsFetchedAt = Date()
        return a
    }

    /// An app whose strip has the given suggestion kind and nextCheckAt, fetched `fetchedAgo` before `now`.
    private func app(kind: String, state: String = "URGENT_HIGH", reason: String = "HIGH_FORECAST",
                     nextCheckAt: Date, fetchedAgo: TimeInterval, now: Date) throws -> AppState {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let a = AppState()
        a.calculations = try response(watch: """
        {"state":"\(state)","reason":"\(reason)","suggestion":{"kind":"\(kind)","units":1.0,"grams":15},
         "nextCheckAt":"\(f.string(from: nextCheckAt))","activityEstimate":"LEARNED"}
        """)
        a.calculationsFetchedAt = now.addingTimeInterval(-fetchedAgo)
        return a
    }

    func testHiddenWhenFetchedOverTenMinutesAgo() throws {
        let now = Date()
        let a = try app(kind: "NO_ACTION", nextCheckAt: now.addingTimeInterval(3600), fetchedAgo: 11 * 60, now: now)
        XCTAssertNil(a.watchStrip(at: now))
    }

    func testShownWhenFetchedAMinuteAgo() throws {
        let now = Date()
        let a = try app(kind: "NO_ACTION", nextCheckAt: now.addingTimeInterval(3600), fetchedAgo: 60, now: now)
        XCTAssertNotNil(a.watchStrip(at: now))
    }

    func testHiddenWhenNeverFetched() throws {
        let a = try app()
        a.calculationsFetchedAt = nil
        XCTAssertNil(a.visibleWatchStrip)
    }

    func testInsulinStripHiddenOnceNextCheckPassed() throws {
        let now = Date()
        let a = try app(kind: "INSULIN", nextCheckAt: now.addingTimeInterval(-60), fetchedAgo: 60, now: now)
        XCTAssertNil(a.watchStrip(at: now))
        let fresh = try app(kind: "INSULIN", nextCheckAt: now.addingTimeInterval(600), fetchedAgo: 60, now: now)
        XCTAssertNotNil(fresh.watchStrip(at: now))
    }

    func testCarbsStripHiddenOnceNextCheckPassed() throws {
        let now = Date()
        let a = try app(kind: "CARBS", state: "URGENT_LOW", reason: "LOW_NOW",
                        nextCheckAt: now.addingTimeInterval(-60), fetchedAgo: 60, now: now)
        XCTAssertNil(a.watchStrip(at: now))
    }

    func testNoActionStripShownAfterNextCheckPassed() throws {
        let now = Date()
        let a = try app(kind: "NO_ACTION", nextCheckAt: now.addingTimeInterval(-60), fetchedAgo: 60, now: now)
        XCTAssertNotNil(a.watchStrip(at: now))
    }

    func testVisibleWhenFreshAndKnown() throws {
        XCTAssertNotNil(try app().visibleWatchStrip)
        XCTAssertNil(try app(watch: false).visibleWatchStrip)
    }

    func testHiddenWhenCached() throws {
        let a = try app()
        a.calculationsFromCache = true
        XCTAssertNil(a.visibleWatchStrip)
    }

    func testHiddenWhenCalculationsStale() throws {
        let a = try app()
        a.calculationsStale = true
        XCTAssertNil(a.visibleWatchStrip)
    }

    func testHiddenWhenLibreStale() throws {
        let a = try app()
        a.libreDataStale = true
        XCTAssertNil(a.visibleWatchStrip)
    }

    /// Sensor down (stale, last reading an hour old) and a newer glucometer value logged: the forecast is
    /// built from that value, so the stale-sensor flag must not hide the strip or the forecast.
    func testWatchStripShownForManualSourceDespiteStaleLibre() throws {
        let a = try app()
        a.libreDataStale = true
        a.currentReading = GlucoseMonitorAPI.LibreGlucoseCurrent(
            timestamp: Date().addingTimeInterval(-3600), value: 7.0, trend: nil, trendArrow: nil,
            status: nil, unit: "mmol/L")
        a.notes = [BackendAPI.GlucoseNote(
            id: UUID().uuidString, timestamp: Date().addingTimeInterval(-300),
            carbs: 0, insulin: 0, meal: "", comment: nil, glucoseValue: 9.0,
            absorptionMode: nil, nutritionProfile: nil, photoUrl: nil)]
        XCTAssertFalse(a.forecastHiddenForStaleData)
        XCTAssertNotNil(a.visibleWatchStrip)
    }

    func testForecastHiddenWhenLibreStaleWithoutGlucometerValue() throws {
        let a = try app()
        a.libreDataStale = true
        XCTAssertTrue(a.forecastHiddenForStaleData)
    }

    // MARK: - Forecast hidden as unreliable

    private func app(reliability: String?) throws -> AppState {
        let r = reliability.map { ",\"forecastReliability\":\($0)" } ?? ""
        let json = """
        {"activeCarbsOnBoard":0,"activeInsulinOnBoard":0,"twoHourPrediction":12.3,"predictionTrend":"rising",
         "confidence":0.6\(r)}
        """.data(using: .utf8)!
        let a = AppState()
        a.calculations = try JSONDecoder().decode(BackendAPI.GlucoseCalculationsResponse.self, from: json)
        a.calculationsFetchedAt = Date()
        return a
    }

    func testDecodesForecastReliability() throws {
        let a = try app(reliability: #"{"shown":false,"score":0.0,"reasons":["UNEXPLAINED_CHANGE","REBOUND_AFTER_LOW"]}"#)
        let rel = try XCTUnwrap(a.calculations?.forecastReliability)
        XCTAssertFalse(rel.shown)
        XCTAssertEqual(rel.score, 0.0)
        XCTAssertEqual(rel.reasons, [.unexplainedChange, .reboundAfterLow])
    }

    func testUnknownReliabilityReasonStillDecodes() throws {
        let a = try app(reliability: #"{"shown":false,"score":0.3,"reasons":["SOMETHING_NEW"]}"#)
        XCTAssertEqual(a.calculations?.forecastReliability?.reasons, [.unknown])
        XCTAssertTrue(a.forecastHiddenAsUnreliable)
        XCTAssertEqual(a.forecastHiddenCaption, "Forecast hidden: not reliable enough right now.")
    }

    func testMissingOrMalformedReliability_forecastShows() throws {
        XCTAssertNil(try app(reliability: nil).calculations?.forecastReliability)
        XCTAssertFalse(try app(reliability: nil).forecastHiddenAsUnreliable)
        XCTAssertFalse(try app(reliability: #"{"score":"x"}"#).forecastHiddenAsUnreliable)
        XCTAssertNotNil(try app(reliability: #"{"score":"x"}"#).calculations, "a bad verdict never drops the forecast")
    }

    func testReliableForecastShows() throws {
        let a = try app(reliability: #"{"shown":true,"score":1.0,"reasons":[]}"#)
        XCTAssertFalse(a.forecastHiddenAsUnreliable)
        XCTAssertFalse(a.forecastHidden)
        XCTAssertNil(a.forecastHiddenCaption)
    }

    func testUnreliableForecastHidden_withReasonCaption() throws {
        let rebound = try app(reliability: #"{"shown":false,"score":0.0,"reasons":["REBOUND_AFTER_LOW","UNEXPLAINED_CHANGE"]}"#)
        XCTAssertTrue(rebound.forecastHidden)
        XCTAssertEqual(rebound.forecastHiddenCaption,
                       "Forecast hidden: rising after a low with no carbs logged. Log what you ate to get it back.")

        let moving = try app(reliability: #"{"shown":false,"score":0.46,"reasons":["UNEXPLAINED_CHANGE"]}"#)
        XCTAssertEqual(moving.forecastHiddenCaption,
                       "Forecast hidden: glucose is moving fast with nothing logged. Log a meal or dose to get it back.")
    }

    func testLearningHidesTheForecast_andSaysTheAppIsGettingToKnowYou() throws {
        let a = try app(reliability: #"{"shown":false,"score":0.0,"reasons":["UNEXPLAINED_CHANGE","LEARNING"]}"#)
        XCTAssertEqual(a.calculations?.forecastReliability?.reasons, [.unexplainedChange, .learning])
        XCTAssertTrue(a.forecastHidden)
        XCTAssertEqual(a.forecastHiddenCaption,
                       "No forecast yet: the app is still getting to know you. It starts once it has forecast 10 of your meals correctly.")
        XCTAssertTrue(a.forecastHiddenWhileLearning)
    }

    func testOtherReasonsHideTheLiveForecastButNotAMealBeingEntered() throws {
        let a = try app(reliability: #"{"shown":false,"score":0.0,"reasons":["UNEXPLAINED_CHANGE"]}"#)
        XCTAssertTrue(a.forecastHiddenAsUnreliable)
        XCTAssertFalse(a.forecastHiddenWhileLearning)
    }

    func testStaleDataHidesTheForecastWithoutTheReliabilityCaption() throws {
        let a = try app(reliability: #"{"shown":false,"score":0.0,"reasons":["UNEXPLAINED_CHANGE"]}"#)
        a.libreDataStale = true
        XCTAssertTrue(a.forecastHidden)
        XCTAssertNil(a.forecastHiddenCaption)
    }

    func testHistoryOnlyWindow_endsJustAfterNow() {
        let w = GlucoseChartWindow.standard.historyOnly
        XCTAssertEqual(w.historyLookback, GlucoseChartWindow.standard.historyLookback)
        XCTAssertEqual(w.forecastHorizon, 5 * 60)
        XCTAssertTrue(w.fixedXDomain)
    }

    // MARK: - Stale readings: why, and what the banner says

    private func status(_ json: String) throws -> BackendAPI.LibreUpstreamStatus {
        try JSONDecoder().decode(BackendAPI.LibreUpstreamStatus.self, from: json.data(using: .utf8)!)
    }

    func testUpstreamDownIsTheStaleCauseEvenWithOldReadings() throws {
        let s = try status(#"{"available":false,"state":"OPEN","retryInSeconds":30,"readingsStale":true}"#)
        XCTAssertEqual(AppState.staleCause(s), .upstreamDown)
    }

    func testNoNewReadingsWhileLibreLinkUpAnswers() throws {
        let s = try status(#"{"available":true,"state":"CLOSED","lastReadingAt":1763409499000,"readingsStale":true}"#)
        XCTAssertEqual(AppState.staleCause(s), .noNewReadings)
        XCTAssertEqual(s.lastReadingDate, Date(timeIntervalSince1970: 1_763_409_499))
    }

    func testRejectedCredentialsComeFirst() throws {
        let s = try status(#"{"available":false,"state":"OPEN","readingsStale":true,"credentialsRejected":true}"#)
        XCTAssertEqual(AppState.staleCause(s), .credentialsRejected)
        XCTAssertTrue(LibreStaleCause.credentialsRejected.needsSettings)
        XCTAssertFalse(LibreStaleCause.upstreamDown.needsSettings)
        XCTAssertEqual(LibreStaleCause.credentialsRejected.title, "LibreLinkUp password not accepted")
        XCTAssertNil(AppState.staleCause(try status(
            #"{"available":true,"state":"CLOSED","readingsStale":false,"credentialsRejected":false}"#)))
    }

    func testFreshReadingsAndAnOlderBackendAreNotStale() throws {
        XCTAssertNil(AppState.staleCause(try status(#"{"available":true,"state":"CLOSED","readingsStale":false}"#)))
        XCTAssertNil(AppState.staleCause(try status(#"{"available":true,"state":"CLOSED"}"#)))
    }

    func testBannerTextNamesTheCauseAndHowLong() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let last = now.addingTimeInterval(-55 * 60)
        XCTAssertEqual(LibreStaleCause.noNewReadings.title, "No new readings from Libre")
        XCTAssertEqual(LibreStaleCause.noNewReadings.detail(lastReading: last, now: now),
                       "Nothing new for 55 min. Check the sensor and the Libre app on your phone.")
        XCTAssertEqual(LibreStaleCause.upstreamDown.title, "LibreLinkUp isn't responding")
        XCTAssertEqual(LibreStaleCause.upstreamDown.detail(lastReading: last, now: now),
                       "Data is stale - no update for 55 min. Reconnecting...")
        XCTAssertEqual(LibreStaleCause.span(80 * 60), "1 h 20 min")
        XCTAssertEqual(LibreStaleCause.span(120 * 60), "2 h")
    }

    // MARK: - Target and rescue-carb settings

    private func cobJSON(extra: String = "") -> Data {
        """
        {"isfBreakfast":2.5,"isfLunch":2.5,"isfDinner":2.5,"isfNight":2.5,"carbHalfLife":60,"maxCOBDuration":240\(extra)}
        """.data(using: .utf8)!
    }

    func testCobSettings_encodesTargetAndRescue() throws {
        var s = try JSONDecoder().decode(BackendAPI.COBSettings.self, from: cobJSON())
        s.targetGlucoseMmol = 5.6
        s.rescueCarbsG = 20
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any]
        XCTAssertEqual(obj?["targetGlucoseMmol"] as? Double, 5.6)
        XCTAssertEqual(obj?["rescueCarbsG"] as? Int, 20)
    }

    func testCobSettings_decodesWithoutNewFields() throws {
        let s = try JSONDecoder().decode(BackendAPI.COBSettings.self, from: cobJSON())
        XCTAssertNil(s.targetGlucoseMmol)
        XCTAssertNil(s.rescueCarbsG)
    }

    func testTarget_mgdl100_is555() throws {
        let mmol = try XCTUnwrap(TargetGlucoseInput.mmol(fromDisplay: 100, unit: "mg/dL"))
        XCTAssertEqual(mmol, 5.55, accuracy: 0.01)
    }

    func testTarget_outOfRange_nil() {
        XCTAssertNil(TargetGlucoseInput.mmol(fromDisplay: 78, unit: "mg/dL"))
        XCTAssertNil(TargetGlucoseInput.mmol(fromDisplay: 10.1, unit: "mmol/L"))
    }

    func testTarget_rangeEdges_acceptedAndWithinBackendBounds() throws {
        let low = try XCTUnwrap(TargetGlucoseInput.mmol(fromDisplay: 79, unit: "mg/dL"))
        XCTAssertGreaterThanOrEqual(low, 4.4)
        let high = try XCTUnwrap(TargetGlucoseInput.mmol(fromDisplay: 180, unit: "mg/dL"))
        XCTAssertLessThanOrEqual(high, 10.0)
        XCTAssertNotNil(TargetGlucoseInput.mmol(fromDisplay: 4.4, unit: "mmol/L"))
        XCTAssertNotNil(TargetGlucoseInput.mmol(fromDisplay: 10.0, unit: "mmol/L"))
        XCTAssertNil(TargetGlucoseInput.mmol(fromDisplay: 4.3, unit: "mmol/L"))
    }

    func testTarget_displayRoundTrip() {
        XCTAssertEqual(TargetGlucoseInput.display(mmol: 5.6, unit: "mmol/L"), 5.6, accuracy: 0.001)
        XCTAssertEqual(TargetGlucoseInput.display(mmol: 5.55, unit: "mg/dL"), 100, accuracy: 0.001)
    }

    func testTarget_defaultDisplaysRoundedHalfUp() {
        let mmol = TargetGlucoseInput.format(TargetGlucoseInput.display(mmol: 5.55, unit: "mmol/L"), unit: "mmol/L")
        XCTAssertEqual(mmol, "5.6")
        let mgdl = TargetGlucoseInput.format(TargetGlucoseInput.display(mmol: 5.55, unit: "mg/dL"), unit: "mg/dL")
        XCTAssertEqual(mgdl, "100")
    }

    func testTarget_valueToSave_unchangedTextKeepsStoredExactly() {
        for unit in ["mmol/L", "mg/dL"] {
            let shown = TargetGlucoseInput.format(TargetGlucoseInput.display(mmol: 5.55, unit: unit), unit: unit)
            XCTAssertEqual(TargetGlucoseInput.valueToSave(text: shown, stored: 5.55, unit: unit), 5.55)
        }
        XCTAssertEqual(TargetGlucoseInput.valueToSave(text: "", stored: 5.55, unit: "mmol/L"), 5.55)
        XCTAssertNil(TargetGlucoseInput.valueToSave(text: "", stored: nil, unit: "mmol/L"))
    }

    func testTarget_valueToSave_editedTextIsConverted() throws {
        let v = try XCTUnwrap(TargetGlucoseInput.valueToSave(text: "7.0", stored: 5.55, unit: "mmol/L"))
        XCTAssertEqual(v, 7.0, accuracy: 0.0001)
        let g = try XCTUnwrap(TargetGlucoseInput.valueToSave(text: "126", stored: 5.55, unit: "mg/dL"))
        XCTAssertEqual(g, 126 / 18.018, accuracy: 0.001)
    }
}
final class TwinForecastTests: XCTestCase {

    private func decode(_ extra: String, forecastTimes: [String] = ["2026-12-26T13:22:00", "2026-12-26T14:22:00"]) throws
        -> BackendAPI.AnchorForecast {
        let points = forecastTimes.enumerated().map { i, t in
            #"{"minute":\#((i + 1) * 60),"time":"\#(t)","glucose":8.6,"lower":8.6,"upper":8.6}"#
        }.joined(separator: ",")
        let json = """
        {"anchor":{"noteId":"n1","time":"2026-12-26T12:22:00","label":"chocolate","carbs":20,"insulin":null},
         "startGlucose":8.6,"forecast":[\(points)],"actual":[],"markers":[],
         "checks":[{"minute":60,"forecast":8.6,"actual":9.1,"hit":true}],"coverage":0,"pending":true\(extra)}
        """
        return try GlucoseMonitorAPI.jsonDecoder().decode(BackendAPI.AnchorForecast.self, from: Data(json.utf8))
    }

    func testOlderBackend_withoutLearningFields_decodesAsNotLearning() throws {
        let f = try decode("")
        XCTAssertFalse(f.learning)
        XCTAssertNil(f.scoredChecks)
        XCTAssertEqual(f.drawableForecast.count, 2)
    }

    func testLearning_decodesAndSaysHowManyChecksAreDone() throws {
        let f = try decode(#","learning":true,"scoredChecks":2,"minChecks":10"#, forecastTimes: [])
        XCTAssertTrue(f.learning)
        XCTAssertEqual(TwinForecastText.learningMessage(f),
                       "No forecast yet: the app is still getting to know you (2 of 10 meals forecast correctly).")
    }

    func testForecastFrozenOnAnotherClock_isNotDrawnBeforeTheLog() throws {
        // 2026-12-26: a 12:22 log whose forecast ran on UTC sat at 08:22..12:22, two flat lines before the log.
        let f = try decode("", forecastTimes: ["2026-12-26T08:27:00", "2026-12-26T09:22:00", "2026-12-26T13:22:00"])
        XCTAssertEqual(f.drawableForecast.map(\.minute), [180])
    }
}

final class ForecastHorizonTests: XCTestCase {
    private func decode(_ extra: String) throws -> BackendAPI.GlucoseCalculationsResponse {
        try GlucoseMonitorAPI.jsonDecoder().decode(BackendAPI.GlucoseCalculationsResponse.self,
                                                   from: Data("{\(extra)}".utf8))
    }

    func testHalfHourHorizon_isLabelledAndDoesNotReachTwoHours() throws {
        let c = try decode(#""forecastHorizonMinutes":30"#)
        XCTAssertEqual(c.shortHorizonLabel, "30 min")
        XCTAssertFalse(c.forecastReaches(120))
    }

    func testNoHorizon_isUnlimited() throws {
        let c = try decode("")
        XCTAssertNil(c.shortHorizonLabel)
        XCTAssertTrue(c.forecastReaches(240))
    }

    func testNinetyMinutes_andTwoHours() throws {
        XCTAssertEqual(try decode(#""forecastHorizonMinutes":90"#).shortHorizonLabel, "1.5h")
        XCTAssertNil(try decode(#""forecastHorizonMinutes":120"#).shortHorizonLabel)
    }
}
