import Foundation

// The strip model and its text live in Shared/WatchStripModel.swift (shared with the Apple Watch).

extension AppState {
    /// Older than this, the last successful calculations fetch is too old to act on.
    static let watchStripMaxAge: TimeInterval = 600

    /// Stale sensor data hides the forecast, unless a glucometer value is the source of "now": then the
    /// forecast isn't built on the old sensor reading.
    var forecastHiddenForStaleData: Bool {
        libreDataStale && !(currentGlucoseSource?.isManual ?? false)
    }

    /// The backend judged this forecast not reliable enough to show (e.g. glucose moving fast with nothing
    /// logged, or rising out of a low with no carbs logged). The backend already leaves the high banner and any
    /// correction off the watch strip; the dashboard hides the forecast line and numbers.
    var forecastHiddenAsUnreliable: Bool {
        !AppFlavor.advice || calculations?.forecastReliability?.shown == false || calculations?.forecastHorizonMinutes == 0
    }

    /// The app doesn't know the user well enough yet to forecast them at all, not even a meal being
    /// entered (that what-if forecast carries no verdict of its own, so it goes by the live one).
    var forecastHiddenWhileLearning: Bool {
        AppFlavor.advice && forecastHiddenAsUnreliable && calculations?.forecastReliability?.reasons.contains(.learning) == true
    }

    /// No forecast on the dashboard, for either reason: the chart then spans the history alone.
    var forecastHidden: Bool { forecastHiddenForStaleData || forecastHiddenAsUnreliable }

    /// How far the app is from its first forecast; nil unless that is what hides it and the server
    /// said how far.
    var forecastTraining: ForecastTraining? {
        guard forecastHiddenWhileLearning, !forecastHiddenForStaleData,
              let verdict = calculations?.forecastReliability,
              let done = verdict.goodMeals, let needed = verdict.goodMealsNeeded else { return nil }
        return ForecastTraining(done: done, needed: needed)
    }

    /// One line under the chart saying why the forecast is missing; nil while it shows.
    var forecastHiddenCaption: String? {
        guard AppFlavor.advice, forecastHiddenAsUnreliable, !forecastHiddenForStaleData else { return nil }
        let reasons = calculations?.forecastReliability?.reasons ?? []
        // Learning outranks the rest: no log brings the forecast back, only time does.
        if reasons.contains(.learning) {
            return "No forecast yet: the app is still getting to know you. It starts once it has forecast 10 of your meals correctly."
        }
        if reasons.first == .reboundAfterLow {
            return "Forecast hidden: rising after a low with no carbs logged. Log what you ate to get it back."
        }
        if reasons.first == .unexplainedChange {
            return "Forecast hidden: glucose is moving fast with nothing logged. Log a meal or dose to get it back."
        }
        if reasons.first == .modelsDisagree {
            return "Forecast hidden: the two forecast models disagree too much right now."
        }
        if calculations?.forecastHorizonMinutes == 0 {
            return "Forecast hidden: not accurate enough yet, even 30 minutes ahead."
        }
        return "Forecast hidden: not reliable enough right now."
    }

    /// The watch strip to show now.
    var visibleWatchStrip: WatchStrip? { watchStrip(at: Date()) }

    /// The watch strip to show at `now`, or nil: hidden when the data behind it is stale, restored from cache
    /// or more than `watchStripMaxAge` old, when the backend sent none, and when this app version can't
    /// phrase it. A dose or carbs suggestion is also hidden once its recheck time has passed: an old
    /// "take 1 U" must never stay on screen.
    func watchStrip(at now: Date) -> WatchStrip? {
        guard AppFlavor.advice, !forecastHiddenForStaleData, !calculationsStale, !calculationsFromCache,
              let fetchedAt = calculationsFetchedAt, now.timeIntervalSince(fetchedAt) <= Self.watchStripMaxAge,
              let strip = calculations?.watch, strip.isKnown else { return nil }
        if strip.suggestionExpired(at: now) { return nil }
        return strip
    }
}
