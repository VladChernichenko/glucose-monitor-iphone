import Foundation
import Security

/// Cached dashboard data for the Lock Screen widget (written by the iOS app, read by the widget extension).
public struct LockScreenWidgetSnapshot: Codable, Sendable {
    public static let storageKey = "gm_lock_screen_widget_snapshot_v1"
    /// Must match `GlucoseLockScreenWidget.kind` in the widget extension target.
    public static let widgetKind = "GlucoseMonitorLockScreenWidget"
    /// Must match `GlucoseHighContrastWidget.kind` in the widget extension target.
    public static let highContrastWidgetKind = "GlucoseMonitorHighContrastWidget"
    /// Every widget kind that reads this snapshot; reload all of them when it changes.
    public static let allWidgetKinds = [widgetKind, highContrastWidgetKind]
    /// A reading older than this is not shown as current on the lock screen.
    public static let staleAfter: TimeInterval = 15 * 60

    public var savedAt: Date
    /// Display glucose in the user's preferred unit (mmol/L values as stored by the app).
    public var glucoseValue: Double?
    public var glucoseUnit: String
    public var trendArrow: String?
    /// Change vs previous reading in the same unit as `glucoseValue`.
    public var deltaValue: Double?
    public var cobGrams: Double?
    public var iobUnits: Double?
    /// Backend 2h prediction in mmol/L (same as `GlucoseCalculations.twoHourPrediction`).
    public var twoHourPredictionMmol: Double?
    public var chartPoints: [ChartPoint]
    /// True when the app knows the data is stale (LibreLinkUp unavailable). Nil in older snapshots.
    public var dataStale: Bool?
    /// The reading's status as the dashboard badge names it ("normal", "low", ...). Nil when unknown.
    public var status: String?

    public struct ChartPoint: Codable, Sendable {
        public var time: Date
        public var mmol: Double
        public init(time: Date, mmol: Double) {
            self.time = time
            self.mmol = mmol
        }
    }

    public init(
        savedAt: Date,
        glucoseValue: Double?,
        glucoseUnit: String,
        trendArrow: String?,
        deltaValue: Double?,
        cobGrams: Double?,
        iobUnits: Double?,
        twoHourPredictionMmol: Double? = nil,
        chartPoints: [ChartPoint],
        dataStale: Bool? = nil,
        status: String? = nil
    ) {
        self.savedAt = savedAt
        self.glucoseValue = glucoseValue
        self.glucoseUnit = glucoseUnit
        self.trendArrow = trendArrow
        self.deltaValue = deltaValue
        self.cobGrams = cobGrams
        self.iobUnits = iobUnits
        self.twoHourPredictionMmol = twoHourPredictionMmol
        self.chartPoints = chartPoints
        self.dataStale = dataStale
        self.status = status
    }

    /// Whether the reading must not be shown as current at `date`: flagged stale by the app, or too old.
    public func isStale(at date: Date) -> Bool {
        dataStale == true || date.timeIntervalSince(savedAt) > Self.staleAfter
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }

    public func save() {
        guard let data = try? Self.encoder.encode(self) else { return }
        GlucoseMonitorAPI.sharedDefaults().set(data, forKey: Self.storageKey)
    }

    public static func load() -> LockScreenWidgetSnapshot? {
        guard let data = GlucoseMonitorAPI.sharedDefaults().data(forKey: storageKey) else { return nil }
        return try? decoder.decode(LockScreenWidgetSnapshot.self, from: data)
    }

    /// No data yet (user should open the main app while signed in).
    public static var empty: LockScreenWidgetSnapshot {
        LockScreenWidgetSnapshot(
            savedAt: Date(),
            glucoseValue: nil,
            glucoseUnit: "mmol/L",
            trendArrow: nil,
            deltaValue: nil,
            cobGrams: nil,
            iobUnits: nil,
            twoHourPredictionMmol: nil,
            chartPoints: []
        )
    }

    /// mmol/L for coloring and sparkline; converts from display if needed.
    public func glucoseMmolForColoring() -> Double? {
        guard let v = glucoseValue else { return nil }
        if glucoseUnit.lowercased().contains("mg") { return v / 18.018 }
        return v
    }

    public func chartPointsMmol() -> [ChartPoint] { chartPoints }

    /// Start of the "reading age" timer (CGM sample time when known).
    public var readingAgeStart: Date { savedAt }

    /// Sample layout for Xcode previews and placeholder timeline.
    public static var preview: LockScreenWidgetSnapshot {
        let now = Date()
        let pts = (0..<16).map { i in
            ChartPoint(time: now.addingTimeInterval(Double(i - 16) * 900), mmol: 7.5 + sin(Double(i) * 0.4) * 1.2)
        }
        return LockScreenWidgetSnapshot(
            savedAt: now,
            glucoseValue: 8.3,
            glucoseUnit: "mmol/L",
            trendArrow: "Flat",
            deltaValue: 0.7,
            cobGrams: 0,
            iobUnits: 0.14,
            twoHourPredictionMmol: 6.2,
            chartPoints: pts,
            status: "normal"
        )
    }
}

// MARK: - The widget's own refresh

/// iOS wakes the app in the background only when it likes, so the widget fetches for itself
/// (`GET /api/watch/glance`, the watch's one-call summary).
extension LockScreenWidgetSnapshot {
    /// A reading younger than this is not worth a request: the sensor has nothing newer to say.
    static let refetchAfter: TimeInterval = 4 * 60

    /// The fields of the glance the widget draws.
    struct Glance: Decodable {
        struct Reading: Decodable {
            let mmol: Double
            /// Epoch milliseconds, like `Point.at`.
            let at: Double
            let trend: Int?
            let direction: String?
            let libre: Bool
        }
        struct Point: Decodable {
            let mmol: Double
            let at: Double
        }
        let reading: Reading?
        let staleCause: String
        let twoHourPredictionMmol: Double?
        let history: [Point]?
        let iob: Double?
        let cob: Double?
    }

    /// This snapshot with the server's newer numbers. A reading older than the one already shown
    /// (a finger stick entered on the phone, say) changes nothing.
    func applying(_ glance: Glance) -> LockScreenWidgetSnapshot {
        guard let reading = glance.reading else { return self }
        let at = Date(timeIntervalSince1970: reading.at / 1000)
        guard glucoseValue == nil || at >= savedAt.addingTimeInterval(-1) else { return self }
        var new = self
        new.savedAt = at
        new.glucoseValue = GlucoseUnit.fromMmol(reading.mmol, displayUnit: glucoseUnit)
        new.trendArrow = TrendArrow.arrow(trend: reading.trend, direction: reading.direction, libreEntry: reading.libre)
        new.status = reading.mmol < 3.9 ? "low" : reading.mmol < 10 ? "normal" : reading.mmol < 13.9 ? "high" : "critical"
        new.dataStale = glance.staleCause != "NONE"
        new.twoHourPredictionMmol = AppFlavor.advice ? glance.twoHourPredictionMmol : nil
        new.iobUnits = AppFlavor.advice ? glance.iob : nil
        new.cobGrams = AppFlavor.advice ? glance.cob : nil
        if let history = glance.history, history.count >= 2 {
            new.chartPoints = history.map { ChartPoint(time: Date(timeIntervalSince1970: $0.at / 1000), mmol: $0.mmol) }
            let delta = history[history.count - 1].mmol - history[history.count - 2].mmol
            new.deltaValue = GlucoseUnit.fromMmol(delta, displayUnit: glucoseUnit)
        }
        return new
    }

    /// The stored snapshot, fetched again first when it has aged. Any failure keeps what is stored.
    static func refreshed(now: Date = Date()) async -> LockScreenWidgetSnapshot? {
        let stored = load()
        if let stored, stored.glucoseValue != nil, now.timeIntervalSince(stored.savedAt) < refetchAfter {
            return stored
        }
        guard let glance = await WidgetSession.fetchGlance() else { return stored }
        var base = stored ?? .empty
        if stored == nil {
            base.glucoseUnit = GlucoseMonitorAPI.sharedDefaults()
                .string(forKey: GlucoseMonitorAPI.StorageKey.glucoseDisplayUnit) ?? "mmol/L"
        }
        let new = base.applying(glance)
        new.save()
        return new
    }
}

/// The widget's own sign-in (`POST /api/auth/device-session`, as the watch has): its refresh token
/// rotates on its own, so the widget never spends the app's.
enum WidgetSession {
    private struct Tokens: Codable, Equatable {
        let accessToken: String
        let refreshToken: String
    }

    private static var query: [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.che.glucosemonitor.widget",
            kSecAttrAccount as String: "session",
        ]
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: GlucoseMonitorAPI.appGroupIdentifier) != nil {
            q[kSecAttrAccessGroup as String] = GlucoseMonitorAPI.appGroupIdentifier
        }
        return q
    }

    private static func load() -> Tokens? {
        var q = query
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    private static func store(_ tokens: Tokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        clear()
        var q = query
        q[kSecValueData as String] = data
        // Readable by the widget while the phone is locked.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
    }

    /// The tokens, removed from the device; for the app to revoke on the server when signing out.
    static func take() -> (accessToken: String, refreshToken: String)? {
        guard let tokens = load() else { return nil }
        clear()
        return (tokens.accessToken, tokens.refreshToken)
    }

    /// Called by the app while signed in; asks the server only when the widget has no session.
    static func ensure() async {
        guard load() == nil, let access = GlucoseMonitorAPI.storedAccessToken(), !access.isEmpty else { return }
        var request = request("/api/auth/device-session", method: "POST")
        request?.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        guard let request, case let (data?, _) = await send(request),
              let tokens = try? JSONDecoder().decode(Tokens.self, from: data),
              // Signed out while the request was in flight.
              GlucoseMonitorAPI.storedAccessToken()?.isEmpty == false else { return }
        store(tokens)
    }

    static func fetchGlance() async -> LockScreenWidgetSnapshot.Glance? {
        guard let tokens = load() else { return nil }
        var (data, code) = await glance(tokens.accessToken)
        if code == 401, let renewed = await renew(tokens) {
            (data, code) = await glance(renewed.accessToken)
        }
        return data.flatMap { try? JSONDecoder().decode(LockScreenWidgetSnapshot.Glance.self, from: $0) }
    }

    private static func glance(_ access: String) async -> (Data?, Int) {
        let zone = TimeZone.current.identifier.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "UTC"
        guard var request = request("/api/watch/glance?tz=\(zone)", method: "GET") else { return (nil, 0) }
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        return await send(request)
    }

    private static func renew(_ old: Tokens) async -> Tokens? {
        guard var request = request("/api/auth/refresh", method: "POST") else { return nil }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["refreshToken": old.refreshToken])
        let (data, code) = await send(request)
        if let data, let tokens = try? JSONDecoder().decode(Tokens.self, from: data) {
            store(tokens)
            return tokens
        }
        // Rejected, and not because a parallel refresh already replaced it: drop it, the app makes a new one.
        if (code == 401 || code == 403), load() == old { clear() }
        return nil
    }

    private static func request(_ path: String, method: String) -> URLRequest? {
        guard let url = URL(string: GlucoseMonitorAPI.effectiveBackendBaseURL() + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        return request
    }

    /// The body only for a 2xx answer, with the status code (0 when nothing answered).
    private static func send(_ request: URLRequest) async -> (Data?, Int) {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let code = (response as? HTTPURLResponse)?.statusCode else { return (nil, 0) }
        return ((200 ..< 300).contains(code) ? data : nil, code)
    }
}
