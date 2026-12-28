import Foundation
import SwiftUI
import UIKit
import WidgetKit

// MARK: - App state

/// Observable app state (auth, dashboard data, notes); mirrors web AuthContext + EnhancedDashboard.
@MainActor
final class AppState: ObservableObject {

    /// Set during `init` for background refresh handlers (`BGTask`, `UIApplication` background task).
    static weak var shared: AppState?

    @Published var isAuthenticated = false
    @Published var isLoading = false
    @Published var currentReading: GlucoseMonitorAPI.LibreGlucoseCurrent?
    @Published var calculations: BackendAPI.GlucoseCalculationsResponse? {
        // Sick mode follows the newest calculations (nil when the server omits it). Clearing the
        // calculations (nothing to calculate from) says nothing about sick mode, so it is left alone.
        didSet { if let calculations { sickMode = calculations.sickMode } }
    }
    /// Latest sick-mode status: from the newest calculations, or the result of a sick-mode command.
    @Published var sickMode: SickModeStatus?
    /// True when the last calculations refresh failed and `calculations` is showing a stale (previously fetched) value.
    @Published var calculationsStale: Bool = false
    /// True while `calculations` is the copy restored from DashboardCache at launch and no fetch has succeeded
    /// since. Separate from `calculationsStale` so the dashboard's "Stale" badge is unchanged. The carb advice
    /// card is hidden while this is true.
    @Published var calculationsFromCache: Bool = false
    /// When a calculations fetch last succeeded (never set from the launch cache). The watch strip is hidden
    /// once this is older than `watchStripMaxAge`.
    @Published var calculationsFetchedAt: Date?
    @Published var notes: [BackendAPI.GlucoseNote] = []
    @Published var isLoadingNotes = false
    @Published var notesLoadError: String? = nil
    @Published var glucoseHistory: [GlucoseChartPoint] = []
    /// True while the readings must not be shown as current: the backend reports LibreLinkUp unavailable
    /// (its circuit breaker, after one reconnect attempt) or reports no reading newer than 15 min. The
    /// dashboard then hides the current value's status and the forecast. `libreStaleCause` says which.
    @Published var libreDataStale = false
    /// Why `libreDataStale` is set; nil when it is not.
    @Published var libreStaleCause: LibreStaleCause?
    @Published var errorMessage: String?
    @Published var preferredGlucoseUnit: String = "mmol/L"
    @Published var dataSource: String = "libre"
    @Published var sensorInfo: GlucoseMonitorAPI.LibreSensorInfo?
    /// Insulin preferences (long-acting name + optional daily injection time) for the long-acting logging action.
    @Published var insulinPrefs: BackendAPI.UserInsulinPreferences?
    /// Open hypo prompt awaiting confirm/dismiss, if any. Drives `HypoPromptView` via `.sheet(item:)`.
    @Published var openHypoEvent: BackendAPI.HypoEvent?
    /// A just-logged insulin dose whose injection site to ask about (spec F7); drives the site picker.
    @Published var pendingSiteNote: BackendAPI.GlucoseNote?
    /// Bumped when the injection-site step after a dose is over (picker closed, or nothing to ask).
    @Published var siteStepDoneTick = 0
    /// Bumped when suggested coefficients are accepted, so screens holding the old ones reload.
    @Published private(set) var coefficientsAppliedTick = 0
    /// Glycemic events for the chart's recent range (see `AppState+Glycemic.swift`).
    @Published var glycemicEvents: [BackendAPI.GlycemicEvent] = []
    /// The one event the server wants to ask about now.
    @Published var glycemicPrompt: BackendAPI.GlycemicEvent?
    /// True for the duration of one in-flight answer, and only that (the hypo-prompt lesson).
    @Published var isAnsweringGlycemicPrompt = false

    private var autoRefreshTask: Task<Void, Never>?
    private(set) var lastGlucoseRefresh: Date?
    private var fullRefreshTask: Task<Void, Never>?
    private var glucoseRefreshTask: Task<Void, Never>?
    private var backgroundRefreshTask: Task<Void, Never>?
    private var lastCalculationsResponseJSON: Data?
    /// Bumped on every logout so in-flight refresh tasks started before logout can detect that
    /// their results are stale and must not write into a now-logged-out session.
    private(set) var authGeneration = 0
    /// The sign-in generation whose chart history has been loaded in full from the backend. Nil on
    /// launch, so the first load of every launch and of every sign-in replaces the cached history
    /// instead of only appending to it.
    private var historyFullLoadGeneration: Int?
    /// When this device last asked the backend for an on-demand LibreLinkUp sync (see `syncLibreNowThrottled`).
    private var lastLibreServerSyncAt: Date?
    private var sessionClearedObserver: NSObjectProtocol?

    init() {
        Self.shared = self
        // Resolve auth synchronously from the stored Keychain token *before* the first render, so an
        // already-signed-in user never sees the SignInView flash on launch (the previous default of
        // isAuthenticated=false showed login for one frame until .onAppear ran checkAuthentication()).
        // checkAuthentication() only reads the Keychain + App-Group defaults (no network), so it is
        // safe and instantaneous at init time.
        checkAuthentication()
        restoreFromCacheIfAvailable()
        sessionClearedObserver = NotificationCenter.default.addObserver(
            forName: GlucoseMonitorAPI.sessionClearedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.handleSessionCleared()
            }
        }
    }

    /// Hydrate published state from disk (no network). Call after `checkAuthentication()` when signed in.
    func restoreFromCacheIfAvailable() {
        guard isAuthenticated, let payload = DashboardCache.load() else { return }
        preferredGlucoseUnit = payload.preferredGlucoseUnit
        dataSource = payload.dataSource
        if let r = payload.currentReading {
            currentReading = GlucoseMonitorAPI.LibreGlucoseCurrent(
                timestamp: r.timestamp,
                value: r.value,
                trend: r.trend,
                trendArrow: r.trendArrow,
                status: r.status,
                unit: r.unit
            )
        }
        glucoseHistory = payload.glucoseHistory.map { GlucoseChartPoint(time: $0.time, mmol: $0.mmol) }
        if let json = payload.calculationsResponseJSON {
            lastCalculationsResponseJSON = json
            calculations = BackendAPI.decodeGlucoseCalculationsResponse(from: json)
            calculationsFromCache = true
        }
        notes = payload.notes.map { n in
            BackendAPI.GlucoseNote(
                id: n.id,
                timestamp: n.timestamp,
                carbs: n.carbs,
                insulin: n.insulin,
                meal: n.meal,
                comment: n.comment,
                glucoseValue: n.glucoseValue,
                absorptionMode: n.absorptionMode,
                nutritionProfile: n.nutritionProfile,
                type: n.type,
                photoUrl: n.photoUrl
            )
        }
        lastGlucoseRefresh = payload.savedAt
    }

    deinit {
        if let sessionClearedObserver {
            NotificationCenter.default.removeObserver(sessionClearedObserver)
        }
        autoRefreshTask?.cancel()
        fullRefreshTask?.cancel()
        glucoseRefreshTask?.cancel()
        backgroundRefreshTask?.cancel()
    }

    // MARK: - Auth

    func checkAuthentication() {
        let token = GlucoseMonitorAPI.storedAccessToken()
        isAuthenticated = !(token?.isEmpty ?? true)
        let stored = GlucoseMonitorAPI.sharedDefaults().string(forKey: GlucoseMonitorAPI.StorageKey.glucoseDisplayUnit)
        preferredGlucoseUnit = stored ?? "mmol/L"
        dataSource = GlucoseMonitorAPI.sharedDefaults().string(forKey: GlucoseMonitorAPI.StorageKey.dataSource) ?? "libre"
    }

    func setPreferredGlucoseUnit(_ unit: String) {
        preferredGlucoseUnit = unit
        GlucoseMonitorAPI.sharedDefaults().set(unit, forKey: GlucoseMonitorAPI.StorageKey.glucoseDisplayUnit)
        persistWidgetSnapshot()
        WatchSessionBridge.shared.syncSettings()
    }

    func setDataSource(_ source: String) {
        dataSource = source
        GlucoseMonitorAPI.sharedDefaults().set(source, forKey: GlucoseMonitorAPI.StorageKey.dataSource)
        Task { await refreshAll() }
    }

    func logout() async {
        // Invalidate any refresh task started before logout *first*, synchronously, so its
        // eventual completion (after the awaits below) can detect the session changed and
        // skip writing stale post-logout data into @Published state.
        beginLocalSignOut()
        // The server only signs out a live access token, which lasts an hour.
        await GlucoseMonitorAPI.proactiveRefreshSessionTokens(minimumInterval: 0)
        await GlucoseMonitorAPI.logout()
        WatchSessionBridge.shared.signedOut()
        applyLoggedOutUIState()
    }

    /// After an explicit sign-in: hand the Apple Watch its own session. Not on launch - a launch must not
    /// mint a new device session; the watch asks when it has none.
    func didSignIn() {
        Task { await WatchSessionBridge.shared.pushSession() }
    }

    /// Called when Keychain tokens were wiped (e.g. refresh returned 401) without an explicit Sign Out tap.
    private func handleSessionCleared() {
        guard isAuthenticated else { return }
        beginLocalSignOut()
        WatchSessionBridge.shared.signedOut()
        applyLoggedOutUIState()
    }

    private func beginLocalSignOut() {
        authGeneration += 1
        lastLibreServerSyncAt = nil
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        fullRefreshTask?.cancel()
        fullRefreshTask = nil
        glucoseRefreshTask?.cancel()
        glucoseRefreshTask = nil
        backgroundRefreshTask?.cancel()
        backgroundRefreshTask = nil
    }

    private func applyLoggedOutUIState() {
        isAuthenticated = false
        currentReading = nil
        calculations = nil
        sickMode = nil
        calculationsStale = false
        calculationsFromCache = false
        calculationsFetchedAt = nil
        notes = []
        isLoadingNotes = false
        notesLoadError = nil
        glucoseHistory = []
        libreDataStale = false
        libreStaleCause = nil
        errorMessage = nil
        sensorInfo = nil
        clearEventPromptState()
        GlucoseMonitorAPI.sharedDefaults().removeObject(forKey: LockScreenWidgetSnapshot.storageKey)
        LiveGlucoseActivity.end()
        DashboardCache.clear()
        ChatHistoryCache.clear()
        if let widget = WidgetSession.take() {
            let base = GlucoseMonitorAPI.effectiveBackendBaseURL()
            Task {
                await SessionRevoker.revoke(accessToken: widget.accessToken, refreshToken: widget.refreshToken,
                                            baseURL: base)
            }
        }
        LockScreenWidgetSnapshot.allWidgetKinds.forEach { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
    }

    /// Where "now" comes from: the CGM, or a glucometer value the user logged in a note.
    enum GlucoseSource: Equatable {
        case cgm(mmol: Double, time: Date?)
        case manual(mmol: Double, time: Date)

        var mmol: Double {
            switch self {
            case .cgm(let v, _), .manual(let v, _): return v
            }
        }

        var isManual: Bool {
            if case .manual = self { return true }
            return false
        }
    }

    /// The CGM counts as silent once its newest reading is older than this.
    static let cgmSilenceThreshold: TimeInterval = 15 * 60
    /// The dashboard warns, without hiding anything yet, once the newest reading is this old.
    static let cgmQuietNoticeAfter: TimeInterval = 10 * 60

    /// Minutes since the newest reading when it is time for the early "no new data" notice; nil before that.
    static func quietMinutes(lastReading: Date?, now: Date) -> Int? {
        guard let last = lastReading else { return nil }
        let age = now.timeIntervalSince(last)
        return age >= cgmQuietNoticeAfter ? Int(age / 60) : nil
    }
    /// A logged glucometer value is considered for "now" only within this window.
    static let manualGlucoseWindow: TimeInterval = 4 * 3600

    /// A glucometer value becomes "now" when it is within `manualGlucoseWindow`, newer than the last CGM
    /// reading, and the CGM is silent (no reading, or the newest is older than `cgmSilenceThreshold`).
    /// Otherwise the CGM is the source, at any age (as the dashboard has always shown it).
    static func glucoseSource(cgmMmol: Double?, cgmTime: Date?, manualMmol: Double?, manualTime: Date?,
                              now: Date) -> GlucoseSource? {
        if let m = manualMmol, let mt = manualTime, mt >= now.addingTimeInterval(-manualGlucoseWindow) {
            let cgmSilent = cgmMmol == nil || cgmTime.map { $0 < now.addingTimeInterval(-cgmSilenceThreshold) } ?? false
            let newerThanCgm = cgmMmol == nil || cgmTime.map { mt > $0 } ?? false
            if cgmSilent && newerThanCgm { return .manual(mmol: m, time: mt) }
        }
        if let c = cgmMmol { return .cgm(mmol: c, time: cgmTime) }
        return nil
    }

    /// The source of "now" for the dashboard, the forecast request, the widget and Siri.
    var currentGlucoseSource: GlucoseSource? {
        let cgmMmol = currentReading?.value.map { GlucoseUnit.toMmol($0, unit: currentReading?.unit ?? "mmol/L") }
        let manual = latestManualGlucose
        return Self.glucoseSource(cgmMmol: cgmMmol, cgmTime: currentReading?.timestamp,
                                  manualMmol: manual?.value, manualTime: manual?.timestamp, now: Date())
    }

    /// Glucose value in mmol/L for the widget, Siri and local estimates: the glucometer value while it is
    /// the source, otherwise the CGM reading while it is under 30 min old.
    func currentGlucoseMmolForAPI() -> Double? {
        switch currentGlucoseSource {
        case .manual(let v, _):
            return v
        case .cgm(let v, let ts):
            guard let ts, ts >= Date().addingTimeInterval(-30 * 60) else { return nil }
            return v
        case nil:
            return nil
        }
    }

    /// When the value of `source` was measured; dating a fingerstick with the CGM sample time (or "now")
    /// would make the widget and Siri present it as a fresher reading than it is.
    static func glucoseValueTime(source: GlucoseSource?, cgmTimestamp: Date?, newestHistoryTime: Date?, now: Date) -> Date {
        if case .manual(_, let t) = source { return t }
        return cgmTimestamp ?? newestHistoryTime ?? now
    }

    /// CGM reading only if received within the last 4 hours; nil if stale.
    var freshCGMReading: GlucoseMonitorAPI.LibreGlucoseCurrent? {
        guard let r = currentReading, let ts = r.timestamp,
              ts >= Date().addingTimeInterval(-4 * 3600) else { return nil }
        return r
    }

    /// Most recent manually logged glucose from notes (within 4h), regardless of CGM.
    var latestManualGlucose: (value: Double, timestamp: Date)? {
        let cutoff = Date().addingTimeInterval(-Self.manualGlucoseWindow)
        guard let note = notes
            .filter({ $0.glucoseValue != nil && ($0.timestamp ?? .distantPast) >= cutoff })
            .sorted(by: { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) })
            .first,
              let gv = note.glucoseValue, let ts = note.timestamp
        else { return nil }
        return (gv, ts)
    }

    /// Nearest chart point in mmol/L to `target` if within `maxDelta` seconds.
    func glucoseMmolFromChartNearest(to target: Date, maxDelta: TimeInterval = 24 * 3600) -> Double? {
        guard !glucoseHistory.isEmpty else { return nil }
        guard let best = glucoseHistory.min(by: { abs($0.time.timeIntervalSince(target)) < abs($1.time.timeIntervalSince(target)) }) else {
            return nil
        }
        guard abs(best.time.timeIntervalSince(target)) <= maxDelta else { return nil }
        return best.mmol
    }

    /// Value to send when creating a note: chart at `target`, else current reading.
    func glucoseMmolForNewNote(at target: Date) -> Double? {
        glucoseMmolFromChartNearest(to: target) ?? currentGlucoseMmolForAPI()
    }

    /// mmol/L for note list rows: stored on note, else nearest chart point, else current reading if the note is very recent (sensor snapshot may not be persisted).
    func glucoseMmolForNoteRowDisplay(_ note: BackendAPI.GlucoseNote) -> Double? {
        if let g = note.glucoseValue { return g }
        guard let t = note.timestamp else { return nil }
        if let g = glucoseMmolFromChartNearest(to: t) { return g }
        let age = abs(t.timeIntervalSinceNow)
        if age <= 6 * 3600 {
            return currentGlucoseMmolForAPI()
        }
        return nil
    }

    /// IOB shown on the dashboard. Single source of truth: the backend's `activeInsulinOnBoard`
    /// from `/api/glucose-calculations/`. We deliberately do NOT fall back to a client-side
    /// note estimate - that fallback made the dashboard disagree with other views
    /// (which reads the backend directly). Both screens now show the same backend value.
    var displayedIOB: Double? {
        calculations?.activeInsulinOnBoard
    }

    func predictionChartPoints() -> [PredictionChartPoint] {
        guard let path = calculations?.predictionPath, !path.isEmpty else { return [] }
        return path.compactMap { p -> PredictionChartPoint? in
            guard let y = p.predictedGlucose else { return nil }
            return PredictionChartPoint(time: p.timestamp, mmol: y,
                                        lower: p.predictedGlucoseLower,
                                        upper: p.predictedGlucoseUpper)
        }
    }

    // MARK: - Refresh


    /// Minimum gap between on-demand LibreLinkUp syncs. Tab switches, foregrounding, the dashboard
    /// `.task` and the auto-refresh loop all request one; without a shared limit they reached the
    /// backend every 1-2 s, and LibreLinkUp rate-limits per IP (Cloudflare 1015). Abbott publishes a
    /// new reading about once a minute, so syncing more often cannot return newer data.
    static let libreServerSyncMinInterval: TimeInterval = 60

    static func shouldRunLibreServerSync(lastSyncAt: Date?, now: Date) -> Bool {
        guard let lastSyncAt else { return true }
        return now.timeIntervalSince(lastSyncAt) >= libreServerSyncMinInterval
    }

    /// Asks the backend for an on-demand LibreLinkUp sync unless one was requested within
    /// `libreServerSyncMinInterval`. Returns whether a sync was requested.
    /// Lets the next forced refresh sync at once, e.g. right after new LibreLinkUp credentials are saved.
    func resetLibreSyncThrottle() {
        lastLibreServerSyncAt = nil
    }

    @discardableResult
    private func syncLibreNowThrottled() async -> Bool {
        let now = Date()
        guard Self.shouldRunLibreServerSync(lastSyncAt: lastLibreServerSyncAt, now: now) else { return false }
        lastLibreServerSyncAt = now
        _ = try? await BackendAPI.syncLibreNow()
        return true
    }

    /// How often the open dashboard refreshes itself.
    static let autoRefreshInterval: TimeInterval = 5 * 60

    /// What the dashboard does on every open and every `autoRefreshInterval`: glucose, chart,
    /// calculations and notes, without a spinner.
    func refreshDashboard() async {
        async let notesFetch: Void = fetchNotes()
        await refreshGlucoseOnly(silent: true, forceServerSync: true)
        await notesFetch
    }

    func startAutoRefreshIfNeeded() {
        autoRefreshTask?.cancel()
        autoRefreshTask = Task { [weak self] in
            // Wall-clock timestamp - survives OS suspension unlike Task.sleep's monotonic clock.
            var lastFireTime = Date()
            while !Task.isCancelled {
                // Wake every minute so we can detect when wall-clock time has passed the interval
                // even after a long background suspension (where Task.sleep effectively pauses).
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled, let self, self.isAuthenticated,
                      Date().timeIntervalSince(lastFireTime) >= Self.autoRefreshInterval else { continue }
                lastFireTime = Date()
                await self.refreshDashboard()
            }
        }
    }

    func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    /// Full refresh: notes, history, current reading, calculations.
    func refreshAll() async {
        guard isAuthenticated else { return }
        if let existing = fullRefreshTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            isLoading = true
            errorMessage = nil
            defer { isLoading = false }

            await GlucoseMonitorAPI.proactiveRefreshSessionTokens(minimumInterval: 45 * 60)

            async let notesFetch: Void = fetchNotes()
            async let historyFetch: Void = loadGlucoseHistory(forceServerSync: true)
            async let readingFetch: Void = refreshCurrentReading()
            async let sensorFetch: Void = refreshSensorData()
            async let prefsFetch: Void = refreshInsulinPrefs()
            async let hypoFetch: Void = refreshHypoEvents()
            async let glycemicFetch: Void = refreshGlycemicEvents()
            async let glycemicPromptFetch: Void = refreshGlycemicPrompt()
            _ = await (notesFetch, historyFetch, readingFetch, sensorFetch, prefsFetch, hypoFetch,
                       glycemicFetch, glycemicPromptFetch)

            await refreshCalculations()
            lastGlucoseRefresh = Date()
            persistDashboardCache()
        }
        fullRefreshTask = task
        defer { fullRefreshTask = nil }
        await task.value
    }

    /// Periodic / lightweight refresh without reloading the full notes list.
    /// - Parameters:
    ///   - silent: when true, no loading spinner (used for auto-refresh and dashboard-open).
    ///   - forceServerSync: force an on-demand LibreLinkUp server sync before reading the cache.
    ///     When `nil`, derives from `!silent` (user-initiated pulls force; periodic ticks don't).
    ///     Pass `true` explicitly for dashboard-open events to get fresh data without a spinner.
    func refreshGlucoseOnly(silent: Bool = false, forceServerSync: Bool? = nil) async {
        guard isAuthenticated else { return }
        if let full = fullRefreshTask {
            await full.value
            return
        }
        if let existing = glucoseRefreshTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            if !silent { isLoading = true }
            defer { if !silent { isLoading = false } }
            await GlucoseMonitorAPI.proactiveRefreshSessionTokens(minimumInterval: 45 * 60)
            // Force a fresh server sync when explicitly requested (dashboard-open) or, by default,
            // for user-initiated non-silent pulls. Periodic silent auto-refresh relies on the
            // backend scheduler.
            await loadGlucoseHistory(forceServerSync: forceServerSync ?? !silent)
            await refreshCurrentReading()
            await refreshCalculations()
            await refreshGlycemicEvents()
            await refreshGlycemicPrompt()
            lastGlucoseRefresh = Date()
            persistDashboardCache()
        }
        glucoseRefreshTask = task
        defer { glucoseRefreshTask = nil }
        await task.value
    }

    /// BG fetch / background task entry: no loading spinner, coalesced with foreground refresh.
    func refreshGlucoseInBackground() async {
        guard isAuthenticated else { return }
        if let full = fullRefreshTask {
            await full.value
            return
        }
        if let existing = backgroundRefreshTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            await GlucoseMonitorAPI.proactiveRefreshSessionTokens(minimumInterval: 45 * 60)
            await loadGlucoseHistory()
            await refreshCurrentReading()
            await refreshCalculations()
            lastGlucoseRefresh = Date()
            persistDashboardCache()
        }
        backgroundRefreshTask = task
        defer { backgroundRefreshTask = nil }
        await task.value
    }

    private func persistDashboardCache() {
        DashboardCache.capture(from: self, calculationsResponseJSON: lastCalculationsResponseJSON)
    }

    private func persistWidgetSnapshot() {
        let displayUnit = preferredGlucoseUnit
        let mmol = currentGlucoseMmolForAPI()
        let displayVal = mmol.map { GlucoseUnit.fromMmol($0, displayUnit: displayUnit) }
        let delta: Double?
        if glucoseHistory.count >= 2 {
            let last = glucoseHistory[glucoseHistory.count - 1]
            let prev = glucoseHistory[glucoseHistory.count - 2]
            let deltaMmol = last.mmol - prev.mmol
            delta = GlucoseUnit.fromMmol(deltaMmol, displayUnit: displayUnit)
        } else {
            delta = nil
        }
        let chartCutoff = Date().addingTimeInterval(-4 * 3600)
        let chart = glucoseHistory
            .filter { $0.time >= chartCutoff }
            .sorted { $0.time < $1.time }
            .map { LockScreenWidgetSnapshot.ChartPoint(time: $0.time, mmol: $0.mmol) }
        let readingAgeStart = Self.glucoseValueTime(
            source: currentGlucoseSource,
            cgmTimestamp: currentReading?.timestamp,
            newestHistoryTime: glucoseHistory.last?.time,
            now: Date()
        )
        let snap = LockScreenWidgetSnapshot(
            savedAt: readingAgeStart,
            glucoseValue: displayVal,
            glucoseUnit: displayUnit,
            trendArrow: currentReading?.trendArrow,
            deltaValue: delta,
            cobGrams: calculations?.activeCarbsOnBoard,
            iobUnits: displayedIOB,
            // A forecast the dashboard hides as unreliable is left off the widgets too.
            twoHourPredictionMmol: forecastHiddenAsUnreliable || calculations?.forecastReaches(120) == false
                ? nil : calculations?.twoHourPrediction,
            chartPoints: Array(chart),
            // Stale for any reason, or silent for 10 minutes: the widgets show dashes too.
            dataStale: libreDataStale
                || Self.quietMinutes(lastReading: currentReading?.timestamp, now: Date()) != nil,
            status: currentReading?.status
        )
        snap.save()
        QuietDataAlert.update(lastReading: currentReading?.timestamp)
        reloadWidgetTimelines()
        LiveGlucoseActivity.sync(snap)
        if isAuthenticated {
            Task { await WidgetSession.ensure() }
        }
    }

    /// Push fresh snapshot to Home Screen / Lock Screen widgets (after foreground or background fetch).
    func reloadWidgetTimelines() {
        LockScreenWidgetSnapshot.allWidgetKinds.forEach { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
    }

    private func refreshCurrentReading() async {
        // LLU: currentReading is populated from nightscout_chart_data inside
        // loadGlucoseHistory() so both the chart and the "Updated X ago" label
        // share the same data source (scheduler DB cache, updated every 5 min).
        // Calling the live LLU API here caused a mismatch: the live endpoint can
        // return a reading that is 30-60 min older than what the scheduler has cached,
        // making the card show "Updated 58 min ago" while the chart looked current.
        guard dataSource == "nightscout" else { return }
        let generation = authGeneration
        do {
            let entries = try await BackendAPI.fetchNightscoutEntriesWithFallbacks(count: 48)
            guard generation == authGeneration else { return }
            currentReading = Self.latestNightscoutEntry(entries)?.toLibreGlucoseCurrent()
        } catch {
            guard generation == authGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Newest SGV point (Nightscout order varies: live often newest-first, DB cache often ascending).
    private static func latestNightscoutEntry(_ entries: [BackendAPI.NightscoutEntry]) -> BackendAPI.NightscoutEntry? {
        entries
            .filter { $0.type == nil || ($0.type?.lowercased() == "sgv") }
            .compactMap { e -> (Date, BackendAPI.NightscoutEntry)? in
                guard let t = e.timestamp else { return nil }
                return (t, e)
            }
            .max(by: { $0.0 < $1.0 })?
            .1
    }

    /// After the chat wrote or undid notes on the server: reload notes, then IOB/COB and the forecast.
    /// - Parameter askSiteFor: notes the chat just wrote; the first insulin dose among them gets the
    ///   "Where did you inject?" question, as a dose logged from the Notes tab does.
    func refreshAfterChatNotesChanged(askSiteFor noteIds: [String] = []) async {
        await fetchNotes()
        if !noteIds.isEmpty, let dose = notes.first(where: { noteIds.contains($0.id) && $0.insulin > 0 }) {
            askForInjectionSite(dose)
        }
        // The chat holds its question while the picker is up; release it now if none is coming.
        if !noteIds.isEmpty, pendingSiteNote == nil { siteStepDoneTick += 1 }
        await refreshCalculations()
    }

    /// The forecast now uses the new coefficients and carries the verification note.
    func coefficientsApplied() async {
        coefficientsAppliedTick += 1
        await refreshCalculations()
    }

    private func refreshCalculations() async {
        let generation = authGeneration
        // CGM at any age (the UI shows "Updated X ago"), or the glucometer value while the sensor is silent.
        guard let mmol = currentGlucoseSource?.mmol else {
            guard generation == authGeneration else { return }
            // Nothing to calculate from yet (e.g. first launch, no CGM/notes) - not a refresh
            // failure, so there's nothing stale to flag.
            calculations = nil
            calculationsStale = false
            calculationsFromCache = false
            calculationsFetchedAt = nil
            persistWidgetSnapshot()
            return
        }
        do {
            let fetched = try await BackendAPI.fetchGlucoseCalculationsWithRawResponse(
                currentGlucose: mmol,
                trendArrow: currentReading?.trendArrow
            )
            guard generation == authGeneration else { return }
            calculations = fetched.response
            lastCalculationsResponseJSON = fetched.rawData
            calculationsStale = false
            calculationsFromCache = false
            calculationsFetchedAt = Date()
        } catch {
            do {
                let fetched = try await BackendAPI.fetchGlucoseCalculationsWithRawResponse(
                    currentGlucose: mmol,
                    trendArrow: currentReading?.trendArrow
                )
                guard generation == authGeneration else { return }
                calculations = fetched.response
                lastCalculationsResponseJSON = fetched.rawData
                calculationsStale = false
                calculationsFromCache = false
                calculationsFetchedAt = Date()
            } catch {
                guard generation == authGeneration else { return }
                // Keep showing the last-known COB/IOB instead of blanking the dashboard to "--" -
                // a stale-but-real number is more useful (and safer) for a medical app than no
                // number at all. Flag it as stale so the UI can indicate it explicitly.
                calculationsStale = true
            }
        }
        persistWidgetSnapshot()
    }

    /// - Parameter forceServerSync: when true (explicit user refresh), ask the backend to fetch
    ///   fresh LibreLinkUp readings *now* before reading the chart cache, instead of waiting for the
    ///   5-min scheduler. Silent/background refreshes pass false and rely on the scheduler.
    private func loadGlucoseHistory(forceServerSync: Bool = false) async {
        let source = dataSource
        let generation = authGeneration
        do {
            if source == "nightscout" {
                libreDataStale = false
                libreStaleCause = nil
                let entries = try await BackendAPI.fetchNightscoutEntriesWithFallbacks(count: 200)
                guard generation == authGeneration else { return }
                glucoseHistory = Self.nightscoutEntriesToChartPoints(entries)
            } else {
                // LLU: on an explicit refresh, trigger an on-demand server sync so the chart cache
                // is fresh; otherwise read whatever the 5-min scheduler last wrote. Best-effort.
                // Throttled: a sync requested within the last minute is skipped (the chart cache
                // below is still read, so the screen picks up whatever that sync wrote).
                let synced = forceServerSync ? await syncLibreNowThrottled() : false
                await refreshLibreUpstreamStatus(justSynced: synced)
                guard generation == authGeneration else { return }
                // LLU: read from the cached chart data written by the background scheduler
                // (runs every 5 min). Pass the latest cached timestamp so the backend only
                // returns new readings; merge them into the existing history.
                // The first load after launch or sign-in is a full one: an append-only history
                // never receives readings the backend backfills behind its newest point, and a
                // history that was once cut short would stay short.
                let sinceDate = historyFullLoadGeneration == generation ? glucoseHistory.last.map { $0.time } : nil
                let entries = try await BackendAPI.fetchNightscoutChartData(count: 200, since: sinceDate)
                guard generation == authGeneration else { return }
                if !entries.isEmpty {
                    let newPoints = Self.nightscoutEntriesToChartPoints(entries)
                    if sinceDate != nil {
                        // Incremental: append and keep sorted, drop duplicates by time
                        let existing = glucoseHistory
                        let merged = (existing + newPoints).sorted { $0.time < $1.time }
                        let deduped = merged.reduce(into: [GlucoseChartPoint]()) { acc, pt in
                            if acc.last?.time != pt.time { acc.append(pt) }
                        }
                        glucoseHistory = deduped
                    } else {
                        glucoseHistory = newPoints
                    }
                    // iOS-11: derive currentReading from the chart cache so the
                    // "Updated X ago" card and the chart share the same data source.
                    // The live LLU API can return a reading 30-60 min behind the
                    // scheduler's DB cache, causing a stale "Updated X ago" display.
                    if let latest = Self.latestNightscoutEntry(entries) {
                        currentReading = latest.toLibreGlucoseCurrent(isLLU: true)
                    }
                    historyFullLoadGeneration = generation
                } else if sinceDate == nil {
                    // No cached data yet - fall back to live LLU endpoint. Only on a full load:
                    // an incremental poll that finds nothing new just means no new reading, and
                    // must not replace the history with LibreLinkUp's (possibly much shorter) list.
                    let rows = try await GlucoseMonitorAPI.fetchLibreGlucoseHistory(days: 1)
                    guard generation == authGeneration else { return }
                    let points: [GlucoseChartPoint] = rows.compactMap { r in
                        guard let t = r.timestamp, let v = r.value else { return nil }
                        let mmol = GlucoseUnit.isMmol(r.unit) ? v : GlucoseUnit.mgdlToMmol(v)
                        return GlucoseChartPoint(time: t, mmol: mmol)
                    }
                    .sorted { $0.time < $1.time }
                    glucoseHistory = points
                }
            }
        } catch {
            // No sign-out here: the only call not already covered by BackendAPI.performWithRefresh is
            // fetchLibreGlucoseHistory, which waits on LibreLinkUp, so its timeouts mean LLU is down.
            guard generation == authGeneration else { return }
            // LibreLinkUp trouble is never shown as raw error text: the backend logs in again by itself,
            // and a real outage shows as the stale-data banner (libreDataStale).
            if source == "nightscout", errorMessage == nil {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Reads LibreLinkUp availability from the backend's circuit breaker. When LLU is down, makes one
    /// reconnect attempt (an on-demand sync, which becomes the breaker's trial call once its open window
    /// has passed) before flagging the data stale. Skips that attempt when the caller has just synced.
    /// If the status itself can't be read, the flag is left as it was.
    private func refreshLibreUpstreamStatus(justSynced: Bool) async {
        let generation = authGeneration
        guard var status = try? await BackendAPI.fetchLibreUpstreamStatus() else { return }
        // A reconnect attempt cannot help when LibreLinkUp rejected the saved credentials.
        if !status.available && !justSynced && status.credentialsRejected != true,
           await syncLibreNowThrottled() {
            status = (try? await BackendAPI.fetchLibreUpstreamStatus()) ?? status
        }
        guard generation == authGeneration else { return }
        libreStaleCause = Self.staleCause(status)
        libreDataStale = libreStaleCause != nil
    }

    /// Rejected credentials come first: the user has to act, and nothing syncs until they do. Then
    /// LibreLinkUp failing: the readings cannot be new. Otherwise readings older than the backend's 15-min
    /// limit mean the sensor or the phone's Libre app has stopped uploading.
    static func staleCause(_ status: BackendAPI.LibreUpstreamStatus) -> LibreStaleCause? {
        if status.credentialsRejected == true { return .credentialsRejected }
        if !status.available { return .upstreamDown }
        if status.readingsStale == true { return .noNewReadings }
        return nil
    }

    static func nightscoutEntriesToChartPoints(_ entries: [BackendAPI.NightscoutEntry]) -> [GlucoseChartPoint] {
        entries
            .filter { $0.type == nil || ($0.type?.lowercased() == "sgv") }
            .compactMap { e -> GlucoseChartPoint? in
                guard let t = e.timestamp, let sgv = e.sgv else { return nil }
                return GlucoseChartPoint(time: t, mmol: GlucoseUnit.mgdlToMmol(sgv))
            }
            .sorted { $0.time < $1.time }
    }

    // MARK: - Sensor info (LLU only)

    /// Fetches sensor info. No-op for Nightscout.
    private func refreshSensorData() async {
        guard dataSource == "libre" else { return }
        let generation = authGeneration
        if let s = await GlucoseMonitorAPI.fetchSensorInfo() {
            guard generation == authGeneration else { return }
            sensorInfo = s
        }
    }

    /// Fetch the user's insulin preferences (long-acting name + optional injection time) used by the
    /// dashboard long-acting logging action. Best-effort: keeps the cached value on failure.
    func refreshInsulinPrefs() async {
        let generation = authGeneration
        if let prefs = try? await BackendAPI.fetchInsulinPreferences() {
            guard generation == authGeneration else { return }
            insulinPrefs = prefs
        }
    }

    /// True while a confirm request for the open hypo prompt is in flight. Guards against a
    /// second tap (preset or custom) racing a first one to the server before the sheet has a
    /// chance to dismiss - see `confirmHypo(grams:)`.
    private var isConfirmingHypo = false

    /// Poll for an open hypo prompt. Failures are silent: a missing prompt must never
    /// surface an error banner over the dashboard. Importantly, a failed fetch must never
    /// clear an already-open prompt - only a successful fetch that reports no open event may
    /// do that, otherwise a transient network blip yanks the sheet away from a patient mid-hypo.
    ///
    /// Stale events are filtered out - see `isFresh(_:)`.
    func refreshHypoEvents() async {
        do {
            openHypoEvent = try await BackendAPI.fetchOpenHypoEvents().first(where: Self.isFresh)
        } catch {
            // Leave `openHypoEvent` exactly as it was - no-op on failure.
        }
    }

    /// How old a hypo event may be and still be worth prompting about [min].
    /// Mirrors the server's `HypoThresholds.MAX_OPEN_MINUTES`.
    static let hypoPromptMaxAgeMinutes: Double = 60

    /// Whether an event is recent enough to prompt about, as defence in depth behind the server's
    /// own age-out.
    ///
    /// An OPEN event is closed server-side by a recovery reading, and the detector needs two CGM
    /// readings in a 20-minute window to produce one - so a sensor change or an offline phone can
    /// leave a row open. Showing it on next launch, possibly the next morning, would put a trigger
    /// glucose from hours ago in front of the patient, and tapping 15 g would log a rescue carb at
    /// *now* - phantom fast carbs in COB, the Hovorka curve and the twin fit for a hypo that is
    /// over.
    ///
    /// An event with an absent or unparseable `detectedAt` is treated as fresh: the server has
    /// already swept it, and silently dropping a prompt we cannot date is worse than showing one.
    static func isFresh(_ event: BackendAPI.HypoEvent) -> Bool {
        guard let raw = event.detectedAt,
              let detectedAt = BackendAPI.parseBackendDate(raw) else { return true }
        return Date().timeIntervalSince(detectedAt) < hypoPromptMaxAgeMinutes * 60
    }

    /// Log a rescue carb against the open prompt, then refresh so COB reflects it.
    ///
    /// `isConfirmingHypo` closes a race where a patient taps two different presets (or a
    /// preset then Custom) before the first request returns: the backend's confirm endpoint is
    /// idempotent on an already-CONFIRMED event and replays the *first* winner's note without
    /// re-reading grams, so a naive second call would silently succeed while logging the wrong
    /// amount. Since `AppState` is `@MainActor`, the guard check-and-set below runs atomically
    /// with respect to any other call to this method - the second call always loses the race
    /// and returns immediately.
    ///
    /// - Returns: `false` **only** when this attempt failed and retrying it makes sense. The view
    ///   uses that to re-enable its controls, so a transient network error leaves the prompt usable
    ///   instead of permanently inert. Every other outcome - success, no open event, or losing the
    ///   in-flight race - returns `true`, meaning "there is nothing here for the patient to retry",
    ///   and the controls stay disabled. Returning `false` for the race loser would re-enable them
    ///   while the winner's request is still in flight, reopening the very race the guard closes.
    @discardableResult
    func confirmHypo(grams: Double) async -> Bool {
        guard let event = openHypoEvent, !isConfirmingHypo else { return true }
        isConfirmingHypo = true
        defer { isConfirmingHypo = false }
        do {
            _ = try await BackendAPI.confirmHypoEvent(id: event.id, grams: grams)
            openHypoEvent = nil
            await refreshAll()
            return true
        } catch {
            // `openHypoEvent` is deliberately left set: `.sheet(item:)` keeps the same view
            // identity, so the prompt stays up with the patient's amount still one tap away.
            errorMessage = "Could not log rescue carbs. Please try again."
            return false
        }
    }

    func dismissHypo() async {
        guard let event = openHypoEvent else { return }
        openHypoEvent = nil
        _ = try? await BackendAPI.dismissHypoEvent(id: event.id)
    }

    /// Log a long-acting (basal) dose as a note with type "long_acting". Such notes are excluded from
    /// rapid-acting IOB/predictions on both client and server, so no calculations refresh is needed.
    func logLongActingInsulin(dose: Double, name: String, at time: Date) async {
        let input = BackendAPI.NoteInput(
            timestamp: BackendAPI.formatNoteTimestampForRequest(time),
            carbs: 0,
            insulin: dose,
            meal: name,
            comment: nil,
            glucoseValue: nil,
            absorptionMode: nil,
            nutritionProfile: nil,
            type: BackendAPI.NoteType.longActing
        )
        do {
            let note = try await BackendAPI.createNote(input)
            notes.append(note)
            askForInjectionSite(note)
        } catch {
            errorMessage = "Failed to log long-acting insulin: \(error.localizedDescription)"
        }
    }

    /// Queue the "Where did you inject?" question for a newly logged dose.
    private func askForInjectionSite(_ note: BackendAPI.GlucoseNote) {
        guard note.insulin > 0, !note.isActivity, note.siteZone == nil else { return }
        pendingSiteNote = note
    }

    /// Store where a dose was injected (a zone code, or "unknown"). Returns false if saving failed.
    func recordInjectionSite(noteId: String, zone: String) async -> Bool {
        do {
            let updated = try await BackendAPI.updateNote(id: noteId, body: BackendAPI.UpdateNoteBody(siteZone: zone))
            if let idx = notes.firstIndex(where: { $0.id == noteId }) { notes[idx] = updated }
            return true
        } catch {
            return false
        }
    }

    /// Logs a physical-activity note that drives the model's activity signal.
    func logActivity(
        kind: BackendAPI.ActivityKind,
        intensity: BackendAPI.ActivityIntensityLevel,
        durationMin: Int,
        at time: Date,
        comment: String? = nil
    ) async {
        let input = BackendAPI.NoteInput(
            timestamp: BackendAPI.formatNoteTimestampForRequest(time),
            carbs: 0,
            insulin: 0,
            meal: kind.title,
            comment: comment,
            glucoseValue: nil,
            absorptionMode: nil,
            nutritionProfile: nil,
            type: BackendAPI.NoteType.activity,
            activityType: kind.rawValue,
            intensity: intensity.rawValue,
            durationMin: durationMin
        )
        do {
            let note = try await BackendAPI.createNote(input)
            notes.append(note)
            await refreshCalculations()
        } catch {
            errorMessage = "Failed to log activity: \(error.localizedDescription)"
        }
    }

    // MARK: - Notes

    func fetchNotes() async {
        let generation = authGeneration
        isLoadingNotes = true
        notesLoadError = nil
        defer { if generation == authGeneration { isLoadingNotes = false } }
        do {
            let fetched = try await BackendAPI.fetchNotes()
            guard generation == authGeneration else { return }
            notes = fetched
            persistDashboardCache()
        } catch {
            // Retry once after a short pause - transient network errors (including concurrent
            // token-refresh races) usually clear immediately.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard generation == authGeneration else { return }
            do {
                let fetched = try await BackendAPI.fetchNotes()
                guard generation == authGeneration else { return }
                notes = fetched
                persistDashboardCache()
            } catch {
                guard generation == authGeneration else { return }
                // Only surface the error when there are no cached notes to show. If notes
                // are already loaded, a silent refresh failure is far less disruptive than
                // replacing the list with an error banner.
                if notes.isEmpty {
                    notesLoadError = "Failed to load notes"
                }
            }
        }
    }

    @discardableResult
    func createNote(_ input: BackendAPI.NoteInput, photo: UIImage? = nil) async -> Bool {
        // iOS-2 fix: surface errors instead of silently swallowing them with try?
        do {
            var note = try await BackendAPI.createNote(input)
            if let photo {
                note = try await BackendAPI.uploadNotePhoto(noteId: note.id, image: photo)
            }
            notes.append(note)
            askForInjectionSite(note)
            await refreshCalculations()
            return true
        } catch {
            errorMessage = "Failed to save note: \(error.localizedDescription)"
            return false
        }
    }

    /// Uploads a new meal photo for an existing note. False when the upload failed.
    func replaceNotePhoto(id: String, image: UIImage) async -> Bool {
        do {
            let updated = try await BackendAPI.uploadNotePhoto(noteId: id, image: image)
            // The address may not change with the picture, so the cached one has to go.
            if let url = updated.photoUrl { NotePhotoCache.shared.forget(url) }
            if let idx = notes.firstIndex(where: { $0.id == id }) { notes[idx] = updated }
            return true
        } catch {
            errorMessage = "Failed to upload photo: \(error.localizedDescription)"
            return false
        }
    }

    func updateNote(id: String, body: BackendAPI.UpdateNoteBody) async {
        // iOS-2 fix: surface errors instead of silently swallowing them with try?
        do {
            let updated = try await BackendAPI.updateNote(id: id, body: body)
            if let idx = notes.firstIndex(where: { $0.id == id }) {
                notes[idx] = updated  // note with new glucoseValue in place before calculations
            }
            await refreshCalculations()
        } catch {
            errorMessage = "Failed to update note: \(error.localizedDescription)"
        }
    }

    func deleteNote(id: String) async {
        // iOS-1 fix: only remove from local list when the backend delete succeeds
        do {
            try await BackendAPI.deleteNote(id: id)
            notes.removeAll { $0.id == id }
            await refreshCalculations()
        } catch {
            errorMessage = "Failed to delete note: \(error.localizedDescription)"
        }
    }

    func uploadNotePhoto(noteId: String, image: UIImage) async {
        // I4 fix: surface errors instead of silently swallowing them with try?
        do {
            let updated = try await BackendAPI.uploadNotePhoto(noteId: noteId, image: image)
            if let idx = notes.firstIndex(where: { $0.id == noteId }) {
                notes[idx] = updated
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
