import Foundation

// MARK: - Forecast at each log (backend /api/twin/anchors)

extension BackendAPI {

    /// A logged dose, meal or fast sugar the empirical twin forecasts from. `time` is the user's local
    /// wall time, read in `TimeZone.current` like notes.
    struct ForecastAnchor: Decodable, Identifiable, Equatable {
        let noteId: String
        let time: Date
        let label: String?
        let carbs: Double?
        let insulin: Double?

        var id: String { noteId }
    }

    /// The twin's 4 h forecast from one anchor beside the CGM actuals. Glucose is mmol/L.
    struct AnchorForecast: Decodable, Equatable {
        struct Point: Decodable, Equatable, Identifiable {
            let minute: Int
            let time: Date
            let glucose: Double
            let lower: Double
            let upper: Double
            var id: Int { minute }
        }

        struct Reading: Decodable, Equatable, Identifiable {
            let time: Date
            let glucose: Double
            var id: Date { time }
        }

        /// `kind` is INSULIN, BASAL, CARBS or ACTIVITY; `amount` is units, grams or minutes.
        struct Marker: Decodable, Equatable, Identifiable {
            let time: Date
            let kind: String
            let amount: Double
            var id: String { "\(kind)-\(time.timeIntervalSince1970)" }
        }

        /// `actual` and `hit` are nil while the CGM has no value at that horizon.
        struct Check: Decodable, Equatable {
            let minute: Int
            let forecast: Double?
            let actual: Double?
            let hit: Bool?
        }

        let anchor: ForecastAnchor
        let startGlucose: Double?
        let forecast: [Point]
        let actual: [Reading]
        let markers: [Marker]
        let checks: [Check]
        let coverage: Double
        let pending: Bool
        /// The app doesn't know the user well enough yet: `forecast` is empty and the checks carry
        /// only actuals. Older backends don't send it.
        var learning: Bool = false
        var scoredChecks: Int? = nil
        var minChecks: Int? = nil

        enum CodingKeys: String, CodingKey {
            case anchor, startGlucose, forecast, actual, markers, checks, coverage, pending
            case learning, scoredChecks, minChecks
        }

        init(anchor: ForecastAnchor, startGlucose: Double?, forecast: [Point], actual: [Reading], markers: [Marker],
             checks: [Check], coverage: Double, pending: Bool, learning: Bool = false,
             scoredChecks: Int? = nil, minChecks: Int? = nil) {
            self.anchor = anchor; self.startGlucose = startGlucose; self.forecast = forecast; self.actual = actual
            self.markers = markers; self.checks = checks; self.coverage = coverage; self.pending = pending
            self.learning = learning; self.scoredChecks = scoredChecks; self.minChecks = minChecks
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            anchor = try c.decode(ForecastAnchor.self, forKey: .anchor)
            startGlucose = try c.decodeIfPresent(Double.self, forKey: .startGlucose)
            forecast = try c.decode([Point].self, forKey: .forecast)
            actual = try c.decode([Reading].self, forKey: .actual)
            markers = try c.decode([Marker].self, forKey: .markers)
            checks = try c.decode([Check].self, forKey: .checks)
            coverage = try c.decode(Double.self, forKey: .coverage)
            pending = try c.decode(Bool.self, forKey: .pending)
            learning = (try? c.decodeIfPresent(Bool.self, forKey: .learning)) ?? false
            scoredChecks = try? c.decodeIfPresent(Int.self, forKey: .scoredChecks)
            minChecks = try? c.decodeIfPresent(Int.self, forKey: .minChecks)
        }

        /// The forecast line to draw: only points on or after the log. A forecast frozen on another clock
        /// (2026-12-26: a new user's forecasts ran on UTC) would otherwise sit hours before the log line.
        var drawableForecast: [Point] {
            forecast.filter { $0.time >= anchor.time.addingTimeInterval(-60) }
        }
    }

    static func fetchForecastAnchors(days: Int = 14) async throws -> [ForecastAnchor] {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/twin/anchors?days=\(days)")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode([ForecastAnchor].self, from: data)
        }
    }

    static func fetchAnchorForecast(noteId: String) async throws -> AnchorForecast {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/twin/anchors/\(noteId)")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(AnchorForecast.self, from: data)
        }
    }
}
