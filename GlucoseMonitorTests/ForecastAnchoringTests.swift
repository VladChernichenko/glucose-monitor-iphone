import XCTest
@testable import GlucoseMonitor

/// Unit tests for `ForecastAnchoring` - pure chart-series logic, no networking, no UI.
/// Pyramid layer: Unit (base).
///
/// Regression context: the dashed forecast used to be anchored at `Date()` while the backend
/// path is anchored at the moment the calculation ran. With a response one emit interval old,
/// the whole first 5-minute step of the model collapsed into the seconds between "now" and the
/// first emitted point, drawing a vertical step at the solid/dashed join.
final class ForecastAnchoringTests: XCTestCase {

    private let step: TimeInterval = 5 * 60

    private func path(from calcTime: Date,
                      step: TimeInterval,
                      values: [Double]) -> [PredictionChartPoint] {
        values.enumerated().map { i, v in
            PredictionChartPoint(time: calcTime.addingTimeInterval(step * Double(i + 1)), mmol: v)
        }
    }

    // MARK: - origin(of:)

    func testOrigin_isFirstPointMinusOneEmitInterval() {
        let calcTime = Date()
        let p = path(from: calcTime, step: step, values: [7.9, 8.1, 8.3])

        let origin = try? XCTUnwrap(ForecastAnchoring.origin(of: p))

        XCTAssertEqual(origin?.timeIntervalSince1970 ?? 0,
                       calcTime.timeIntervalSince1970, accuracy: 0.001)
    }

    func testOrigin_usesMeasuredSpacing_notTheDefault() {
        // Sparse tail of the path emits every 10 min, not 5.
        let calcTime = Date()
        let p = path(from: calcTime, step: 600, values: [7.9, 8.1])

        let origin = ForecastAnchoring.origin(of: p)

        XCTAssertEqual(origin?.timeIntervalSince(p[0].time) ?? 0, -600, accuracy: 0.001)
    }

    func testOrigin_singlePointFallsBackToDefaultStep() {
        let only = [PredictionChartPoint(time: Date(), mmol: 7.9)]

        let origin = ForecastAnchoring.origin(of: only)

        XCTAssertEqual(origin?.timeIntervalSince(only[0].time) ?? 0,
                       -ForecastAnchoring.defaultStep, accuracy: 0.001)
    }

    func testOrigin_emptyPathHasNoOrigin() {
        XCTAssertNil(ForecastAnchoring.origin(of: []))
    }

    // MARK: - The regression: first segment keeps its true width

    func testFirstSegmentSpansAFullEmitInterval_evenWhenResponseIsNearlyAStepOld() {
        // Response is 4 min 13 s old (the state in the reported screenshot): the first emitted
        // point is only 47 s in the future. Anchoring at `Date()` compressed a 5-minute move
        // into those 47 s; anchoring at the path origin must not.
        let calcTime = Date().addingTimeInterval(-253)
        let p = path(from: calcTime, step: step, values: [8.08, 8.28, 8.40])

        let series = ForecastAnchoring.series(path: p, anchorMmol: 7.8,
                                              horizonEnd: Date().addingTimeInterval(4 * 3600))

        XCTAssertEqual(series.count, 4)
        XCTAssertEqual(series[1].time.timeIntervalSince(series[0].time), step, accuracy: 0.001)
    }

    func testAnchorGapIsIndependentOfResponseAge() {
        // Whatever the age, the anchor sits exactly one interval before the first point.
        for ageSeconds in [0.0, 60.0, 253.0, 299.0] {
            let calcTime = Date().addingTimeInterval(-ageSeconds)
            let p = path(from: calcTime, step: step, values: [8.0, 8.2])

            let series = ForecastAnchoring.series(path: p, anchorMmol: 7.8,
                                                  horizonEnd: Date().addingTimeInterval(4 * 3600))

            XCTAssertEqual(series[1].time.timeIntervalSince(series[0].time), step,
                           accuracy: 0.001, "age \(ageSeconds)s")
        }
    }

    // MARK: - series(path:anchorMmol:horizonEnd:)

    func testSeries_anchorCarriesCurrentGlucose() {
        let p = path(from: Date(), step: step, values: [8.0, 8.2])

        let series = ForecastAnchoring.series(path: p, anchorMmol: 7.8,
                                              horizonEnd: Date().addingTimeInterval(4 * 3600))

        XCTAssertEqual(series[0].mmol, 7.8, accuracy: 0.0001)
    }

    func testSeries_dropsPointsBeyondTheHorizon() {
        let calcTime = Date()
        let p = path(from: calcTime, step: 3600, values: [8.0, 8.2, 8.4, 8.6])

        let series = ForecastAnchoring.series(path: p, anchorMmol: 7.8,
                                              horizonEnd: calcTime.addingTimeInterval(2 * 3600))

        // anchor + the two points at +1 h and +2 h.
        XCTAssertEqual(series.count, 3)
        XCTAssertEqual(series.last?.mmol ?? .nan, 8.2, accuracy: 0.0001)
    }

    func testSeries_emptyPathYieldsNoSeries() {
        let series = ForecastAnchoring.series(path: [], anchorMmol: 7.8,
                                              horizonEnd: Date().addingTimeInterval(4 * 3600))

        XCTAssertTrue(series.isEmpty)
    }

    func testSeries_keepsPastPointsSoAStaleForecastLooksStale() {
        // A 12-minute-old response: the +5 and +10 points are already behind us. They must be
        // kept - dropping them reintroduces the compression this anchoring exists to remove.
        let calcTime = Date().addingTimeInterval(-12 * 60)
        let p = path(from: calcTime, step: step, values: [8.0, 8.2, 8.4, 8.5])

        let series = ForecastAnchoring.series(path: p, anchorMmol: 7.8,
                                              horizonEnd: Date().addingTimeInterval(4 * 3600))

        XCTAssertEqual(series.count, 5)
        XCTAssertTrue(series[0].time < Date())
        XCTAssertEqual(series[1].time.timeIntervalSince(series[0].time), step, accuracy: 0.001)
    }
}

final class NowPointTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(minutesAgo: Double) -> GlucoseChartPoint {
        GlucoseChartPoint(time: now.addingTimeInterval(-minutesAgo * 60), mmol: 6.0)
    }

    func testDotSitsAtNowWithTheCurrentValue() {
        let p = GlucoseChartPoint.now(now, current: 6.4, lastReading: reading(minutesAgo: 2))
        XCTAssertEqual(p, GlucoseChartPoint(time: now, mmol: 6.4))
        XCTAssertEqual(GlucoseChartPoint.now(now, current: nil, lastReading: reading(minutesAgo: 2))?.mmol, 6.0)
    }

    func testNoDotWhenTheLastReadingIsOldOrMissing() {
        XCTAssertNil(GlucoseChartPoint.now(now, current: 6.4, lastReading: reading(minutesAgo: 16)))
        XCTAssertNil(GlucoseChartPoint.now(now, current: 6.4, lastReading: nil))
    }
}

final class ChartYScaleTests: XCTestCase {
    func testTargetBandSitsInTheMiddleForUsualValues() {
        XCTAssertEqual(GlucoseChartScale.top(for: []), 14)
        XCTAssertEqual(GlucoseChartScale.top(for: [3.1, 8.0, 12.4]), 14)
    }

    func testHighValuesStretchTheScaleSoTheyStayOnTheChart() {
        XCTAssertEqual(GlucoseChartScale.top(for: [6, 17.2]), 19)
    }
}

final class DashboardStyleLogicTests: XCTestCase {
    func testBarShowsTheShareStillActive() {
        XCTAssertEqual(DashboardTheme.remaining(1, of: 4), 0.25)
        XCTAssertEqual(DashboardTheme.remaining(9, of: 4), 1, "never past full")
        XCTAssertNil(DashboardTheme.remaining(1, of: 0), "nothing eaten or injected: no bar")
        XCTAssertNil(DashboardTheme.remaining(nil, of: 4))
    }

    func testTrendArrowHasAWord() {
        XCTAssertEqual(DashboardTheme.trendWord("→"), "Stable")
        XCTAssertEqual(DashboardTheme.trendWord("↗"), "Rising")
        XCTAssertEqual(DashboardTheme.trendWord("↓"), "Falling fast")
        XCTAssertNil(DashboardTheme.trendWord("?"))
    }
}

final class MacroShareTests: XCTestCase {
    func testEachBarIsItsShareOfTheMacroGrams() {
        XCTAssertEqual(DashboardTheme.shares([60, 20, 15, 5]), [0.6, 0.2, 0.15, 0.05])
        XCTAssertEqual(DashboardTheme.shares([0, 0, 0, 0]), [0, 0, 0, 0])
    }
}

final class MealWindowTests: XCTestCase {
    func testTheWindowFollowsTheHour() {
        XCTAssertEqual(MealWindow.at(hour: 5), .breakfast)
        XCTAssertEqual(MealWindow.at(hour: 11), .lunch)
        XCTAssertEqual(MealWindow.at(hour: 16), .dinner)
        XCTAssertEqual(MealWindow.at(hour: 22), .night)
        XCTAssertEqual(MealWindow.at(hour: 4), .night)
    }
}

final class AppThemeTests: XCTestCase {
    func testThemeMapsToTheInterfaceStyle() {
        XCTAssertEqual(AppTheme.system.interfaceStyle, .unspecified)
        XCTAssertEqual(AppTheme.light.interfaceStyle, .light)
        XCTAssertEqual(AppTheme.dark.interfaceStyle, .dark)
        XCTAssertEqual(AppTheme(rawValue: "nonsense"), nil)
    }
}

final class ConnectionStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testDataSourceFollowsTheAgeOfTheLastReading() {
        XCTAssertEqual(ConnectionStatus.dataSource(stale: nil, lastReading: now.addingTimeInterval(-70), now: now),
                       ConnectionStatus(text: "Active (1m ago)", level: .good))
        XCTAssertEqual(ConnectionStatus.dataSource(stale: nil, lastReading: now.addingTimeInterval(-20 * 60), now: now),
                       ConnectionStatus(text: "No data for 20m", level: .warning))
        XCTAssertEqual(ConnectionStatus.dataSource(stale: nil, lastReading: nil, now: now).level, .unknown)
        XCTAssertEqual(ConnectionStatus.dataSource(stale: .credentialsRejected, lastReading: now, now: now),
                       ConnectionStatus(text: "Sign-in rejected", level: .bad))
    }

    func testBackendIsConnectedOnlyAfterItAnswered() {
        XCTAssertEqual(ConnectionStatus.backend(answers: true).level, .good)
        XCTAssertEqual(ConnectionStatus.backend(answers: false).level, .bad)
        XCTAssertEqual(ConnectionStatus.backend(answers: nil).level, .unknown)
    }

    func testInitials() {
        XCTAssertEqual(ProfileAvatar.initials("alex carter"), "AC")
        XCTAssertEqual(ProfileAvatar.initials("vlad"), "V")
        XCTAssertEqual(ProfileAvatar.initials(""), "?")
    }
}

final class StyledPickerTests: XCTestCase {
    func testRowShowsTheChosenOptionOrADash() {
        let options = [PickerOption(value: "a", label: "Apidra"), PickerOption(value: "f", label: "Fiasp")]
        XCTAssertEqual(PickerOption.label(for: "f", in: options), "Fiasp")
        XCTAssertEqual(PickerOption.label(for: "", in: options), "—")
    }
}

final class GlucometerEntryTests: XCTestCase {
    func testTypedReadingBecomesMmol() {
        XCTAssertEqual(GlucometerEntry.mmol(from: "5,6", unit: "mmol/L"), 5.6)
        XCTAssertEqual(GlucometerEntry.mmol(from: " 7.25 ", unit: "mmol/L"), 7.3)
        XCTAssertEqual(GlucometerEntry.mmol(from: "101", unit: "mg/dL"), 5.6)
        XCTAssertEqual(GlucometerEntry.mmol(from: "120", unit: "mg/dL"), 6.7)
        XCTAssertEqual(GlucometerEntry.mmol(from: "120", unit: "mg/dl"), 6.7, "unit spelling must not matter")
    }

    func testImpossibleReadingsAreRefused() {
        for text in ["", "abc", "0", "0.9", "25.1", "101"] {
            XCTAssertNil(GlucometerEntry.mmol(from: text, unit: "mmol/L"), text)
        }
    }

    func testNoteCarriesOnlyTheReading() {
        let note = GlucometerEntry.note(mmol: 5.6, at: Date())
        XCTAssertEqual(note.glucoseValue, 5.6)
        XCTAssertEqual(note.carbs, 0)
        XCTAssertEqual(note.insulin, 0)
        XCTAssertEqual(note.meal, "Other")
    }
}

final class MacroKindTests: XCTestCase {
    func testStepsStayWithinRange() {
        XCTAssertEqual(MacroKind.carbs.stepped(45, up: true), 50)
        XCTAssertEqual(MacroKind.carbs.stepped(3, up: false), 0)
        XCTAssertEqual(MacroKind.fiber.stepped(2, up: true), 3)
        XCTAssertEqual(MacroKind.carbs.stepped(500, up: true), 500)
    }

    func testTypedGrams() {
        XCTAssertEqual(MacroKind.grams(from: "22"), 22)
        XCTAssertEqual(MacroKind.grams(from: ""), 0)
        XCTAssertEqual(MacroKind.grams(from: "9999"), 500)
        XCTAssertEqual(MacroKind.grams(from: "1a2"), 12)
    }

    func testEnergyAndBar() {
        XCTAssertEqual(MacroKind.kcal(carbs: 45, protein: 20, fat: 20), 440)
        XCTAssertEqual(MacroKind.protein.fill(20), 0.4, accuracy: 0.001)
        XCTAssertEqual(MacroKind.fat.fill(90), 1)
    }
}

final class MealRescaleTests: XCTestCase {
    private func item(_ name: String, _ grams: Double?) -> BackendAPI.MealPlanItem { .init(name: name, grams: grams) }

    private func text(_ items: [BackendAPI.MealPlanItem]) -> String { MealPlanRules.replanMessage(items) }

    func testOneFoodGetsTheNewWeight() {
        let out = MealPlanRules.rescaled([item("pizza 139.2 g", nil)], to: 200)
        XCTAssertEqual(text(out), "prepare me for: pizza 200 g")
    }

    func testWeighedFoodsKeepTheirProportions() {
        let out = MealPlanRules.rescaled([item("rice", 100), item("chicken", 50)], to: 300)
        XCTAssertEqual(out.map(\.grams), [200, 100])
    }

    func testUnweighedFoodsStayWhileWeighedOnesShareTheWeight() {
        let out = MealPlanRules.rescaled([item("soup", nil), item("bread", 40)], to: 60)
        XCTAssertEqual(out.map(\.grams), [nil, 60])
    }

    func testSeveralUnweighedFoodsGetOneTotal() {
        let out = MealPlanRules.rescaled([item("soup", nil), item("bread", nil)], to: 250)
        XCTAssertEqual(text(out), "prepare me for: soup, bread (total) 250 g")
    }
}

// MARK: - Forecast training

final class ForecastTrainingTests: XCTestCase {
    func testPercentForThreeOfTen() {
        XCTAssertEqual(ForecastTraining(done: 3, needed: 10).percent, "30%")
    }

    func testProgressStaysWithinBounds() {
        XCTAssertEqual(ForecastTraining(done: 14, needed: 10).fraction, 1)
        XCTAssertEqual(ForecastTraining(done: -1, needed: 10).done, 0)
    }

    func testVerdictDecodesTheCountAndToleratesAnOlderBackend() throws {
        typealias V = BackendAPI.GlucoseCalculationsResponse.ForecastReliability
        func decode(_ json: String) throws -> V { try JSONDecoder().decode(V.self, from: Data(json.utf8)) }
        let new = try decode(#"{"shown":false,"score":0,"reasons":["LEARNING"],"goodMeals":3,"goodMealsNeeded":10}"#)
        XCTAssertEqual(new.goodMeals, 3)
        XCTAssertEqual(new.goodMealsNeeded, 10)
        XCTAssertNil(try decode(#"{"shown":false,"score":0,"reasons":["LEARNING"]}"#).goodMeals)
    }
}

/// A saved glucometer reading is told from food, and shown in the user's unit.
final class GlucometerNoteTests: XCTestCase {

    private func note(carbs: Double = 0, insulin: Double = 0, comment: String? = "Glucometer",
                      glucose: Double? = 3.8, meal: String = "Other") -> BackendAPI.GlucoseNote {
        BackendAPI.GlucoseNote(
            id: UUID().uuidString, timestamp: Date(), carbs: carbs, insulin: insulin, meal: meal,
            comment: comment, glucoseValue: glucose, absorptionMode: nil, nutritionProfile: nil, photoUrl: nil)
    }

    func testAReadingSavedByTheSheetIsAGlucometerReading() {
        let saved = GlucometerEntry.note(mmol: 3.8, at: Date())
        XCTAssertEqual(saved.comment, GlucometerEntry.comment)
        XCTAssertTrue(note().isGlucometerReading)
    }

    func testTheCommentMatchIgnoresCaseAndSpaces() {
        XCTAssertTrue(note(comment: "  glucometer ").isGlucometerReading)
    }

    func testFoodInsulinOrNoValueIsNotAReading() {
        XCTAssertFalse(note(carbs: 20).isGlucometerReading)
        XCTAssertFalse(note(insulin: 2).isGlucometerReading)
        XCTAssertFalse(note(glucose: nil).isGlucometerReading)
        XCTAssertFalse(note(comment: "pizza").isGlucometerReading)
        XCTAssertFalse(note(comment: nil).isGlucometerReading)
    }

    func testTheReadingIsShownInTheUsersUnit() {
        XCTAssertEqual(GlucometerEntry.display(mmol: 3.8, unit: "mg/dL"), "68 mg/dL")
        XCTAssertEqual(GlucometerEntry.display(mmol: 3.8, unit: "mmol/L"), "3.8 mmol/L")
        XCTAssertEqual(GlucometerEntry.fieldText(mmol: 3.8, unit: "mg/dL"), "68")
    }
}
