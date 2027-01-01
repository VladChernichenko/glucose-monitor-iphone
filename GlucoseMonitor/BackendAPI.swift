import Foundation
import UIKit

/// iOS API layer: notes, COB, calculations, insulin, Nightscout, AI insights, nutrition, version.
enum BackendAPI {

    // MARK: - Models

    /// Note category discriminator (mirrors backend `Note.type`).
    enum NoteType {
        static let normal = "normal"
        static let longActing = "long_acting"
        static let activity = "activity"
        static let hypoTreatment = "hypo_treatment"
    }

    /// Backend `ActivityType` values for activity notes.
    enum ActivityKind: String, CaseIterable, Identifiable {
        case walking = "WALKING"
        case running = "RUNNING"
        case cycling = "CYCLING"
        case strength = "STRENGTH"
        case other = "OTHER"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .walking: return "Walking"
            case .running: return "Running"
            case .cycling: return "Cycling"
            case .strength: return "Strength"
            case .other: return "Other"
            }
        }

        var systemImage: String {
            switch self {
            case .walking: return "figure.walk"
            case .running: return "figure.run"
            case .cycling: return "bicycle"
            case .strength: return "dumbbell.fill"
            case .other: return "figure.mixed.cardio"
            }
        }
    }

    /// Backend `ActivityIntensity` values.
    enum ActivityIntensityLevel: String, CaseIterable, Identifiable {
        case low = "LOW"
        case moderate = "MODERATE"
        case high = "HIGH"
        case veryHard = "VERY_HARD"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .low: return "Low"
            case .moderate: return "Moderate"
            case .high: return "High"
            case .veryHard: return "Very hard"
            }
        }
    }

    struct GlucoseNote: Decodable, Identifiable, Equatable {
        let id: String
        let timestamp: Date?
        let carbs: Double
        let insulin: Double
        let meal: String
        let comment: String?
        let glucoseValue: Double?
        let absorptionMode: String?
        /// Serialised NutritionSnapshot/macro JSON - same format as NoteInput.nutritionProfile.
        let nutritionProfile: String?
        /// Note category: "normal" (default), "long_acting", or "activity". Nil for legacy responses.
        var type: String? = nil
        let photoUrl: String?
        /// Activity type (WALKING/RUNNING/...) when `type == activity`.
        var activityType: String? = nil
        /// Intensity (LOW/MODERATE/HIGH/VERY_HARD) when `type == activity`.
        var intensity: String? = nil
        /// Duration in minutes when `type == activity`.
        var durationMin: Int? = nil
        /// Injection site code (`InjectionZone.code`, or "unknown") for an insulin note; nil when not asked.
        var siteZone: String? = nil

        /// True when this note records a long-acting (basal) dose - not a rapid-acting bolus.
        var isLongActing: Bool { type == NoteType.longActing }
        /// True when this note logs physical activity for the glucose model.
        var isActivity: Bool { type == NoteType.activity }

        /// Dashboard / Notes list title: food names when present, else the stored meal label.
        var displayTitle: String {
            let label = meal.trimmingCharacters(in: .whitespacesAndNewlines)
            // Meal types (Breakfast, Dinner...) say when, not what: the food names or description win.
            let generic = label.isEmpty || label.compare("Meal", options: .caseInsensitive) == .orderedSame
                || label.compare("none", options: .caseInsensitive) == .orderedSame
                || (!isActivity && !isLongActing && MealTypeDefaults.categories.contains(label))
            if !generic { return label }
            if let foods = decodedNutritionProfile?.normalizedFoods?
                .map({ Self.stripPortionWeight($0) })
                .filter({ !$0.isEmpty }), !foods.isEmpty {
                return foods.joined(separator: ", ")
            }
            if let comment, let fromComment = Self.foodNames(fromDescription: comment), !fromComment.isEmpty {
                return fromComment.joined(separator: ", ")
            }
            return label.isEmpty ? "Note" : label
        }

        private var decodedNutritionProfile: NutritionSnapshot? {
            guard let nutritionProfile, let data = nutritionProfile.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(NutritionSnapshot.self, from: data)
        }

        /// "buckwheat 150 g" / "150 g buckwheat" → "buckwheat".
        static func stripPortionWeight(_ part: String) -> String {
            var s = part.trimmingCharacters(in: .whitespacesAndNewlines)
            s = s.replacingOccurrences(of: #"\s*\d+(?:\.\d+)?\s*g\b"#, with: "",
                                       options: [.regularExpression, .caseInsensitive])
            s = s.replacingOccurrences(of: #"^\d+(?:\.\d+)?\s*g\s+"#, with: "",
                                       options: [.regularExpression, .caseInsensitive])
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        static func foodNames(fromDescription description: String) -> [String]? {
            let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let lower = trimmed.lowercased()
            if lower == "meal" || lower == "meal photo" { return nil }
            let names = trimmed.split(separator: ",").map { stripPortionWeight(String($0)) }.filter { !$0.isEmpty }
            return names.isEmpty ? nil : names
        }
    }

    struct NoteInput: Encodable {
        let timestamp: String
        let carbs: Double
        let insulin: Double
        let meal: String
        let comment: String?
        let glucoseValue: Double?
        let absorptionMode: String?
        /// Serialised NutritionSnapshot JSON produced by the Nutrition analyser.
        /// When set, the backend stores it directly and skips server-side re-enrichment,
        /// preserving `suggestedDurationHours` so 8 h HFHP meals get the correct forecast.
        let nutritionProfile: String?
        /// Note category: nil -> backend defaults to "normal"; "long_acting" / "activity".
        var type: String? = nil
        var activityType: String? = nil
        var intensity: String? = nil
        var durationMin: Int? = nil

        /// Sends the unit-bearing names (grams, units, mmol/L), which the backend accepts next to the old ones.
        enum CodingKeys: String, CodingKey {
            case timestamp
            case carbs = "carbsGrams"
            case insulin = "insulinUnits"
            case meal, comment
            case glucoseValue = "glucoseMmolL"
            case absorptionMode, nutritionProfile, type, activityType, intensity, durationMin
        }
    }

    struct UpdateNoteBody: Encodable {
        var timestamp: String?
        var carbs: Double?
        var insulin: Double?
        var meal: String?
        var comment: String?
        var glucoseValue: Double?
        var absorptionMode: String?
        var type: String?
        /// Serialised nutrition-profile JSON. Set when macros were manually edited.
        var nutritionProfile: String?
        var activityType: String? = nil
        var intensity: String? = nil
        var durationMin: Int? = nil
        /// Injection site code; nil leaves the stored site unchanged.
        var siteZone: String? = nil

        /// Sends the unit-bearing names (grams, units, mmol/L), which the backend accepts next to the old ones.
        enum CodingKeys: String, CodingKey {
            case timestamp
            case carbs = "carbsGrams"
            case insulin = "insulinUnits"
            case meal, comment
            case glucoseValue = "glucoseMmolL"
            case absorptionMode, type, nutritionProfile, activityType, intensity, durationMin, siteZone
        }
    }

    /// A detected hypoglycaemia window prompting the user to log a fast-acting rescue carb.
    /// `triggerGlucoseMmol` is always mmol/L; convert with `GlucoseUnit.fromMmol` for display.
    struct HypoEvent: Decodable, Identifiable, Equatable {
        let id: String
        let triggerGlucoseMmol: Double
        let state: String
        let noteId: String?
        let detectedAt: String?
        let resolvedAt: String?
    }

    /// Preset rescue amounts offered on the hypo prompt [g].
    enum RescueCarbPresets {
        static let options: [Double] = [10, 15, 20]
    }

    private struct ConfirmHypoEventBody: Encodable {
        let grams: Double
    }

    /// Matches Spring `@JsonFormat(pattern = "yyyy-MM-dd'T'HH:mm:ss")` on note DTOs (naive local wall time).
    static func formatNoteTimestampForRequest(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: date)
    }

    /// Parses a backend date/time string. The backend sends naive local time (no
    /// timezone suffix), so that form is interpreted in the device's current
    /// timezone - not UTC - before falling back to ISO-8601 with an explicit
    /// timezone (Z / ±HH:MM).
    static func parseBackendDate(_ s: String) -> Date? {
        BackendDate.parse(s)
    }

    /// COB tuning. `csfBreakfast` ... `csfNight` are the carb coefficients; `gramsPerUnit*` is the
    /// calculated carb ratio (read-only).
    /// `bodyWeightKg` scales the Hovorka volume of distribution (VG = 0.16 * kg)
    /// and non-insulin-dependent utilisation (F01 = 0.0097 × kg). Nil -> backend uses population default 70 kg.
    struct COBSettings: Codable {
        var carbHalfLife: Double
        var maxCOBDuration: Double
        var bodyWeightKg: Double? = nil
        /// ISF (mmol/L per unit) by time of day: 05-11, 11-16, 16-22 and 22-05. There is no all-day value.
        var isfBreakfast: Double = 1.0
        var isfLunch: Double = 1.0
        var isfDinner: Double = 1.0
        var isfNight: Double = 1.0
        /// Glucose target in mmol/L (4.4-10.0). Nil = not sent, so the backend keeps its stored value (default 5.55).
        var targetGlucoseMmol: Double? = nil
        /// Rescue carbs in grams (5-40). Nil = not sent, so the backend keeps its stored value (default 15).
        var rescueCarbsG: Int? = nil
        /// Carb coefficient (mmol/L per 10 g, 0.2-10) per meal window. Nil = not sent, so the backend
        /// keeps its stored value.
        var csfBreakfast: Double? = nil
        var csfLunch: Double? = nil
        var csfDinner: Double? = nil
        var csfNight: Double? = nil
        /// Calculated carb ratio (grams per unit) per window, as the backend derives it from ISF and the
        /// coefficient. Read-only: decoded, never encoded.
        var gramsPerUnitBreakfast: Double? = nil
        var gramsPerUnitLunch: Double? = nil
        var gramsPerUnitDinner: Double? = nil
        var gramsPerUnitNight: Double? = nil

        enum CodingKeys: String, CodingKey {
            /// Old names, still read from a backend that doesn't send the new ones.
            case carbHalfLife, maxCOBDuration
            /// Unit-bearing names: sent, and read first.
            case carbHalfLifeMinutes, maxCobDurationMinutes
            case bodyWeightKg
            case isfBreakfast, isfLunch, isfDinner, isfNight
            case targetGlucoseMmol, rescueCarbsG
            case csfBreakfast, csfLunch, csfDinner, csfNight
            case gramsPerUnitBreakfast, gramsPerUnitLunch, gramsPerUnitDinner, gramsPerUnitNight
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(carbHalfLife, forKey: .carbHalfLifeMinutes)
            try c.encode(maxCOBDuration, forKey: .maxCobDurationMinutes)
            try c.encodeIfPresent(bodyWeightKg, forKey: .bodyWeightKg)
            try c.encode(isfBreakfast, forKey: .isfBreakfast)
            try c.encode(isfLunch, forKey: .isfLunch)
            try c.encode(isfDinner, forKey: .isfDinner)
            try c.encode(isfNight, forKey: .isfNight)
            try c.encodeIfPresent(targetGlucoseMmol, forKey: .targetGlucoseMmol)
            try c.encodeIfPresent(rescueCarbsG, forKey: .rescueCarbsG)
            try c.encodeIfPresent(csfBreakfast, forKey: .csfBreakfast)
            try c.encodeIfPresent(csfLunch, forKey: .csfLunch)
            try c.encodeIfPresent(csfDinner, forKey: .csfDinner)
            try c.encodeIfPresent(csfNight, forKey: .csfNight)
            // gramsPerUnit* is calculated by the backend; never sent.
        }

        /// Live preview of the calculated ratio: 10 x ISF / CSF. Nil without a usable coefficient.
        static func calculatedRatio(isf: Double, csf: Double?) -> Double? {
            guard let csf, csf > 0, isf > 0 else { return nil }
            return 10 * isf / csf
        }

        /// Settings ratio row: "x.x", "—" without a ratio, or "x.x — outside 3–30, dosing off" (flagged) when
        /// the backend would refuse to dose with it.
        static func ratioDisplay(csf: Double?, windowIsf: Double) -> (text: String, outsideEnvelope: Bool) {
            guard let ratio = calculatedRatio(isf: windowIsf, csf: csf) else { return ("—", false) }
            let outside = ratio < 3 - 1e-9 || ratio > 30 + 1e-9
            let text = String(format: "%.1f", ratio)
            return outside ? (text + " — outside 3–30, dosing off", true) : (text, false)
        }
    }

    struct PredictionFactors: Decodable {
        let carbContribution: Double?
        let insulinContribution: Double?
        let baselineContribution: Double?
        let trendContribution: Double?
        let preBolusTimingContribution: Double?
        let avgBolusToMealMinutes: Double?
        let estimatedMealGi: Double?
        let estimatedMealGl: Double?
        let absorptionSpeedClass: String?
        let absorptionMode: String?
    }

    struct PredictionPathPoint: Decodable, Equatable {
        let timestamp: Date
        let predictedGlucose: Double?
        let carbAbsorptionEffect: Double?
        let insulinActivityEffect: Double?
        let absorptionMode: String?
        /// Confidence-band edges [mmol/L]; nil when the digital twin emits no uncertainty.
        let predictedGlucoseLower: Double?
        let predictedGlucoseUpper: Double?

        enum CodingKeys: String, CodingKey {
            case timestamp, predictedGlucose, carbAbsorptionEffect, insulinActivityEffect, absorptionMode
            case predictedGlucoseLower, predictedGlucoseUpper
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            predictedGlucose = Self.decodeFlexibleDouble(c, key: .predictedGlucose)
            carbAbsorptionEffect = Self.decodeFlexibleDouble(c, key: .carbAbsorptionEffect)
            insulinActivityEffect = Self.decodeFlexibleDouble(c, key: .insulinActivityEffect)
            predictedGlucoseLower = Self.decodeFlexibleDouble(c, key: .predictedGlucoseLower)
            predictedGlucoseUpper = Self.decodeFlexibleDouble(c, key: .predictedGlucoseUpper)
            absorptionMode = try c.decodeIfPresent(String.self, forKey: .absorptionMode)

            let s = try c.decode(String.self, forKey: .timestamp)
            guard let date = BackendAPI.parseBackendDate(s) else {
                throw DecodingError.dataCorruptedError(forKey: .timestamp, in: c, debugDescription: "Bad date: \(s)")
            }
            timestamp = date
        }

        private static func decodeFlexibleDouble<K: CodingKey>(
            _ c: KeyedDecodingContainer<K>, key: K
        ) -> Double? {
            if let x = try? c.decodeIfPresent(Double.self, forKey: key) { return x }
            if let x = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(x) }
            return nil
        }
    }

    struct GlucoseCalculationsResponse: Decodable {
        let activeCarbsOnBoard: Double
        let activeInsulinOnBoard: Double
        let twoHourPrediction: Double
        let fourHourPrediction: Double?
        /// Non-nil only when the HFHP / Dual-Wave path extends beyond 4 h (>= 8 h window).
        let eightHourPrediction: Double?
        let predictionTrend: String
        let confidence: Double
        let factors: PredictionFactors?
        let predictionPath: [PredictionPathPoint]?
        /// Dashboard watch strip; nil when absent or malformed.
        let watch: WatchStrip?
        /// Present only while sick mode is active; nil when absent or malformed (e.g. unknown severity).
        let sickMode: SickModeStatus?
        /// Delayed protein glucose (gluconeogenesis) starting within the forecast; nil when none.
        let lateProteinRise: LateProteinRise?
        /// Whether the forecast is reliable enough to show; nil when the backend didn't judge it (older
        /// backend, check switched off, malformed): the forecast then shows as before.
        let forecastReliability: ForecastReliability?
        /// How far ahead the forecast goes, because that is as far as it has been right for this user;
        /// 0 when not even 30 min, nil when not limited. The path is already cut to it.
        let forecastHorizonMinutes: Int?
        /// Set for a few days after new coefficients are accepted; nil from an older backend.
        let coefficientsVerification: CoefficientsVerification?

        /// Whether the forecast goes at least `minutes` ahead.
        func forecastReaches(_ minutes: Int) -> Bool { (forecastHorizonMinutes ?? Int.max) >= minutes }

        /// "30 min", "1h", "1.5h" for a forecast that stops before 2 h; nil otherwise.
        var shortHorizonLabel: String? {
            guard let m = forecastHorizonMinutes, m > 0, m < 120 else { return nil }
            if m < 60 { return "\(m) min" }
            return m % 60 == 0 ? "\(m / 60)h" : String(format: "%.1fh", Double(m) / 60)
        }

        /// The backend's verdict on this forecast. `shown == false`: the dashboard hides the forecast line,
        /// its 2 h / 4 h numbers and the late-protein note, and stretches the chart over the history.
        struct ForecastReliability: Decodable, Equatable {
            enum Reason: String, Decodable {
                case unexplainedChange = "UNEXPLAINED_CHANGE", reboundAfterLow = "REBOUND_AFTER_LOW"
                case modelsDisagree = "MODELS_DISAGREE"
                /// Too few of the user's forecasts are checked yet: the app doesn't know them well enough.
                case learning = "LEARNING"
                case unknown
                init(from decoder: Decoder) throws {
                    self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
                }
            }
            let shown: Bool
            let score: Double
            let reasons: [Reason]
            /// Meals forecast right so far and how many the learning gate asks for; nil from an older backend.
            var goodMeals: Int?
            var goodMealsNeeded: Int?

            enum CodingKeys: String, CodingKey { case shown, score, reasons, goodMeals, goodMealsNeeded }

            init(shown: Bool, score: Double, reasons: [Reason], goodMeals: Int? = nil, goodMealsNeeded: Int? = nil) {
                self.shown = shown
                self.score = score
                self.reasons = reasons
                self.goodMeals = goodMeals
                self.goodMealsNeeded = goodMealsNeeded
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                shown = try c.decode(Bool.self, forKey: .shown)
                score = (try? c.decodeIfPresent(Double.self, forKey: .score)) ?? 0
                reasons = (try? c.decodeIfPresent([Reason].self, forKey: .reasons)) ?? []
                goodMeals = try? c.decodeIfPresent(Int.self, forKey: .goodMeals)
                goodMealsNeeded = try? c.decodeIfPresent(Int.self, forKey: .goodMealsNeeded)
            }
        }

        struct CoefficientsVerification: Decodable, Equatable {
            let active: Bool
            let acceptedAt: Date?
            let verifiedUntil: Date?
            // Outcome of the check; all nil from an older backend or without a record.
            /// RUNNING, AWAITING_DECISION, CLOSED_KEPT, CLOSED_RESTORED or CANCELLED.
            let status: String?
            /// BETTER, WORSE, SAME or NOT_ENOUGH_DATA.
            let verdict: String?
            let hypoTriggered: Bool?
            let comparedPairs: Int?
            let errorOldMmol: Double?
            let errorNewMmol: Double?
            let hypoBefore: Int?
            let hypoAfter: Int?
            let id: UUID?

            enum CodingKeys: String, CodingKey {
                case active, acceptedAt, verifiedUntil, status, verdict, hypoTriggered, comparedPairs
                case errorOldMmol, errorNewMmol, hypoBefore, hypoAfter, id
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                active = try c.decode(Bool.self, forKey: .active)
                // Local wall time without a zone, like `calculatedAt`.
                acceptedAt = (try? c.decodeIfPresent(String.self, forKey: .acceptedAt)).flatMap { BackendAPI.parseBackendDate($0) }
                verifiedUntil = (try? c.decodeIfPresent(String.self, forKey: .verifiedUntil)).flatMap { BackendAPI.parseBackendDate($0) }
                status = try? c.decodeIfPresent(String.self, forKey: .status)
                verdict = try? c.decodeIfPresent(String.self, forKey: .verdict)
                hypoTriggered = try? c.decodeIfPresent(Bool.self, forKey: .hypoTriggered)
                comparedPairs = try? c.decodeIfPresent(Int.self, forKey: .comparedPairs)
                errorOldMmol = try? c.decodeIfPresent(Double.self, forKey: .errorOldMmol)
                errorNewMmol = try? c.decodeIfPresent(Double.self, forKey: .errorNewMmol)
                hypoBefore = try? c.decodeIfPresent(Int.self, forKey: .hypoBefore)
                hypoAfter = try? c.decodeIfPresent(Int.self, forKey: .hypoAfter)
                id = try? c.decodeIfPresent(UUID.self, forKey: .id)
            }
        }

        struct LateProteinRise: Decodable {
            let onsetAt: Date
            let carbEquivalentG: Double

            enum CodingKeys: String, CodingKey { case onsetAt, carbEquivalentG }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                let s = try c.decode(String.self, forKey: .onsetAt)
                guard let d = BackendAPI.parseBackendDate(s) else {
                    throw DecodingError.dataCorruptedError(forKey: .onsetAt, in: c, debugDescription: "Bad date: \(s)")
                }
                onsetAt = d
                carbEquivalentG = try c.decode(Double.self, forKey: .carbEquivalentG)
            }
        }

        struct Envelope: Decodable {
            let backendMode: Bool?
            let data: GlucoseCalculationsResponse?
            let message: String?
        }

        enum CodingKeys: String, CodingKey {
            case activeCarbsOnBoard, activeInsulinOnBoard, twoHourPrediction, fourHourPrediction
            case eightHourPrediction
            case predictionTrend, confidence, factors, predictionPath, watch, sickMode, lateProteinRise
            case forecastReliability, forecastHorizonMinutes, coefficientsVerification
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            activeCarbsOnBoard = Self.decodeFlexible(c, key: .activeCarbsOnBoard) ?? 0
            activeInsulinOnBoard = Self.decodeFlexible(c, key: .activeInsulinOnBoard) ?? 0
            twoHourPrediction = Self.decodeFlexible(c, key: .twoHourPrediction) ?? 0
            fourHourPrediction = Self.decodeFlexible(c, key: .fourHourPrediction)
            eightHourPrediction = Self.decodeFlexible(c, key: .eightHourPrediction)
            predictionTrend = try c.decodeIfPresent(String.self, forKey: .predictionTrend) ?? "stable"
            confidence = Self.decodeFlexible(c, key: .confidence) ?? 0
            factors = try? c.decode(PredictionFactors.self, forKey: .factors)
            predictionPath = try? c.decode([PredictionPathPoint].self, forKey: .predictionPath)
            watch = try? c.decodeIfPresent(WatchStrip.self, forKey: .watch)
            sickMode = try? c.decodeIfPresent(SickModeStatus.self, forKey: .sickMode)
            lateProteinRise = try? c.decodeIfPresent(LateProteinRise.self, forKey: .lateProteinRise)
            forecastReliability = try? c.decodeIfPresent(ForecastReliability.self, forKey: .forecastReliability)
            forecastHorizonMinutes = try? c.decodeIfPresent(Int.self, forKey: .forecastHorizonMinutes)
            coefficientsVerification = try? c.decodeIfPresent(CoefficientsVerification.self, forKey: .coefficientsVerification)
        }

        private static func decodeFlexible(
            _ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys
        ) -> Double? {
            if let x = try? c.decodeIfPresent(Double.self, forKey: key) { return x }
            if let x = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(x) }
            return nil
        }
    }

    struct InsulinCatalogEntry: Decodable, Identifiable {
        var id: String { code }
        let code: String
        let category: String
        let displayName: String
        let peakMinutes: Int?
        let diaHours: Double
        let halfLifeMinutes: Double
        let onsetMinutes: Int?
        let description: String?
    }

    struct UserInsulinPreferences: Decodable {
        let rapidInsulinCode: String
        let longActingInsulinCode: String
        let rapidInsulin: InsulinCatalogEntry
        let longActingInsulin: InsulinCatalogEntry
        /// Optional daily long-acting injection time as "HH:mm" (nil when unset).
        let longActingInjectionTime: String?
    }

    struct NightscoutEntry: Decodable {
        let id: String?
        let timestamp: Date?
        let sgv: Double?
        let trend: Int?
        let direction: String?
        let type: String?

        enum CodingKeys: String, CodingKey {
            case id = "_id"
            case date
            case dateString
            case sgv, trend, direction, type
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id)
            trend = try c.decodeIfPresent(Int.self, forKey: .trend)
            direction = try c.decodeIfPresent(String.self, forKey: .direction)
            type = try c.decodeIfPresent(String.self, forKey: .type)

            if let i = try? c.decodeIfPresent(Int.self, forKey: .sgv) {
                sgv = Double(i)
            } else {
                sgv = try c.decodeIfPresent(Double.self, forKey: .sgv)
            }

            if let ms = try? c.decodeIfPresent(Int64.self, forKey: .date) {
                timestamp = Date(timeIntervalSince1970: Double(ms) / 1000.0)
            } else if let ms = try? c.decodeIfPresent(Double.self, forKey: .date) {
                timestamp = Date(timeIntervalSince1970: ms / 1000.0)
            } else if let ds = try? c.decodeIfPresent(String.self, forKey: .dateString), !ds.isEmpty {
                timestamp = NightscoutEntry.parseNightscoutDateString(ds)
            } else {
                timestamp = nil
            }
        }

        func toLibreGlucoseCurrent(isLLU: Bool = false) -> GlucoseMonitorAPI.LibreGlucoseCurrent {
            GlucoseMonitorAPI.LibreGlucoseCurrent(
                timestamp: timestamp,
                value: sgv,
                trend: trend,
                trendArrow: NightscoutEntry.trendArrow(
                    trend: trend,
                    direction: direction,
                    lluEntry: isLLU
                ),
                status: glucoseStatus(sgv, unit: "mg/dL"),
                unit: "mg/dL"
            )
        }

        /// LibreLinkUp `TrendArrow` 1-5 (stable readings are usually 3).
        static func lluTrendArrow(_ trend: Int) -> String { TrendArrow.libreArrow(trend) }

        static func trendArrow(trend: Int?, direction: String?, lluEntry: Bool) -> String {
            TrendArrow.arrow(trend: trend, direction: direction, libreEntry: lluEntry)
        }

        static func directionArrow(_ direction: String?) -> String { TrendArrow.directionArrow(direction) }

        private static func parseNightscoutDateString(_ s: String) -> Date? {
            let f1 = ISO8601DateFormatter()
            f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f1.date(from: s) { return d }
            let f2 = ISO8601DateFormatter()
            f2.formatOptions = [.withInternetDateTime]
            return f2.date(from: s)
        }
    }

    struct NightscoutConfig: Codable {
        var url: String
        var secret: String?
        var token: String?
    }

    struct NutritionSnapshot: Decodable {
        let absorptionMode: String?
        let source: String?
        let confidence: Double?
        let totalCarbs: Double?
        let fiber: Double?
        let protein: Double?
        let fat: Double?
        let estimatedGi: Double?
        let glycemicLoad: Double?
        let absorptionSpeedClass: String?
        let normalizedFoods: [String]?
        let foodMassBreakdown: [FoodMassBreakdown]?
        // Glycemic pattern fields
        let patternName: String?
        let bolusStrategy: String?
        let suggestedDurationHours: Double?
        let mealSequencingPriority: Int?
        let curveDescription: String?
        let preBolusPauseMinutes: Int?

        struct FoodMassBreakdown: Decodable, Identifiable {
            // I2 fix: stored property so id is stable across accesses even when label is nil.
            let id: String
            let label: String?
            let massG: Double?
            let carbs: Double?
            let fat: Double?
            let protein: Double?
            let fiber: Double?
            let gi: Double?
            let offProductName: String?
            let confidence: Double?

            private enum CodingKeys: String, CodingKey {
                case label, massG, carbs, fat, protein, fiber, gi, offProductName, confidence
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                label         = try c.decodeIfPresent(String.self,  forKey: .label)
                massG         = try c.decodeIfPresent(Double.self,  forKey: .massG)
                carbs         = try c.decodeIfPresent(Double.self,  forKey: .carbs)
                fat           = try c.decodeIfPresent(Double.self,  forKey: .fat)
                protein       = try c.decodeIfPresent(Double.self,  forKey: .protein)
                fiber         = try c.decodeIfPresent(Double.self,  forKey: .fiber)
                gi            = try c.decodeIfPresent(Double.self,  forKey: .gi)
                offProductName = try c.decodeIfPresent(String.self, forKey: .offProductName)
                confidence    = try c.decodeIfPresent(Double.self,  forKey: .confidence)
                // Assign a stable id once at decode time.
                id = label ?? UUID().uuidString
            }
        }
    }

    private struct UserDataSourceNightscoutResponse: Decodable {
        let nightscoutUrl: String?
        let nightscoutApiSecret: String?
        let nightscoutApiToken: String?
    }

    private struct NightscoutConfigSaveBody: Encodable {
        let dataSource: String
        let nightscoutUrl: String
        let nightscoutApiSecret: String?
        let nightscoutApiToken: String?
        let isActive: Bool
    }

    // MARK: - Request helpers

    private static let photoAnalysisSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 300
        c.timeoutIntervalForResource = 300
        return URLSession(configuration: c)
    }()

    static func authorizedRequest(path: String, method: String = "GET") throws -> URLRequest {
        let ud = GlucoseMonitorAPI.sharedDefaults()
        let base = GlucoseMonitorAPI.effectiveBackendBaseURL()

        guard let token = GlucoseMonitorAPI.storedAccessToken(), !token.isEmpty else {
            throw GlucoseMonitorAPI.APIError.missingToken
        }
        guard let url = URL(string: base + path) else { throw GlucoseMonitorAPI.APIError.invalidURL }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Timezone")
        req.setValue("\(TimeZone.current.secondsFromGMT() / 60)", forHTTPHeaderField: "X-Timezone-Offset")
        req.setValue(ClientVersion.clientPlatform, forHTTPHeaderField: "X-Client-Platform")
        req.setValue(ClientVersion.resolvedSemanticVersion(), forHTTPHeaderField: "X-Client-Version")
        req.setValue(ClientVersion.apiVersion, forHTTPHeaderField: "X-API-Version")
        return req
    }

    /// Runs a backend call with one 401-refresh retry.
    ///
    /// The user is signed out in exactly one case: the backend itself rejects the refresh token
    /// (expired, revoked, logout-all). Anything that only means "couldn't ask right now" - offline,
    /// timeout, DNS, a 5xx from the refresh endpoint - leaves the session intact so the next call
    /// can try again; an unreachable backend is not evidence that the session is dead.
    static func performWithRefresh<T>(
        refresh: () async throws -> Void = { try await GlucoseMonitorAPI.refreshToken() },
        _ work: () async throws -> T
    ) async throws -> T {
        do {
            return try await work()
        } catch let err as GlucoseMonitorAPI.APIError {
            guard case .httpStatus(401, _) = err else { throw err }
            do {
                try await refresh()
            } catch let refreshError {
                guard isSessionRejected(refreshError) else {
                    // refresh failed for a transient reason - keep the tokens and surface that error.
                    throw refreshError
                }
                // refresh failed because the refresh token itself is expired/revoked.
                // Keeping the dead tokens in the Keychain just repeats this dance
                // forever; clear them so the UI can prompt re-login.
                GlucoseMonitorAPI.sharedDefaults().set(sessionEndedReason, forKey: signOutReasonKey)
                GlucoseMonitorAPI.clearSession()
                throw err
            }
            return try await work()
        }
    }

    /// Defaults key holding why the app last signed itself out; shown once on the sign-in screen.
    static let signOutReasonKey = "gm_sign_out_reason"
    static let sessionEndedReason = "Your session has ended. Sign in again."

    /// True when a failed token refresh means the backend refused the refresh token, as opposed to
    /// the refresh simply not getting through. Only this may end the session.
    static func isSessionRejected(_ refreshError: Error) -> Bool {
        guard let apiError = refreshError as? GlucoseMonitorAPI.APIError else { return false }
        switch apiError {
        case .httpStatus(401, _), .httpStatus(403, _), .missingToken:
            return true
        default:
            return false
        }
    }

    static func checkStatus(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw GlucoseMonitorAPI.APIError.httpStatus(-1, nil)
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw GlucoseMonitorAPI.APIError.httpStatus(http.statusCode, String(data: data, encoding: .utf8))
        }
    }

    // MARK: - Notes

    static func fetchNotes() async throws -> [GlucoseNote] {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/notes/")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode([GlucoseNote].self, from: data)
        }
    }

    static func createNote(_ input: NoteInput) async throws -> GlucoseNote {
        try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/notes/", method: "POST")
            req.httpBody = try JSONEncoder().encode(input)
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(GlucoseNote.self, from: data)
        }
    }

    static func updateNote(id: String, body: UpdateNoteBody) async throws -> GlucoseNote {
        try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/notes/\(id)", method: "PUT")
            req.httpBody = try JSONEncoder().encode(body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(GlucoseNote.self, from: data)
        }
    }

    static func deleteNote(id: String) async throws {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/notes/\(id)", method: "DELETE")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
        }
    }

    /// Crop `image` to a center square, compress to JPEG at 0.72 quality, upload as multipart/form-data.
    /// Returns the updated note (with `photoUrl` set by the backend).
    static func uploadNotePhoto(noteId: String, image: UIImage) async throws -> GlucoseNote {
        let squareImage = cropToSquare(image)
        guard let jpeg = squareImage.jpegData(compressionQuality: 0.72) else {
            throw GlucoseMonitorAPI.APIError.decoding(
                NSError(domain: "BackendAPI", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "Could not compress image"])
            )
        }

        return try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/notes/\(noteId)/photo", method: "POST")
            let boundary = "Boundary-\(UUID().uuidString)"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

            var body = Data()
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"photo\"; filename=\"meal.jpg\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
            body.append(jpeg)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            req.httpBody = body

            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(GlucoseNote.self, from: data)
        }
    }

    private static func cropToSquare(_ image: UIImage) -> UIImage {
        let side = min(image.size.width, image.size.height)
        let origin = CGPoint(
            x: (image.size.width  - side) / 2,
            y: (image.size.height - side) / 2
        )
        let cropRect = CGRect(origin: origin, size: CGSize(width: side, height: side))
        let scale = image.scale
        let scaledRect = CGRect(
            x: cropRect.origin.x    * scale,
            y: cropRect.origin.y    * scale,
            width: cropRect.width   * scale,
            height: cropRect.height * scale
        )
        if let cgImg = image.cgImage?.cropping(to: scaledRect) {
            return UIImage(cgImage: cgImg, scale: scale, orientation: image.imageOrientation)
        }
        return image
    }

    static func resizeImage(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let side = max(image.size.width, image.size.height)
        guard side > maxSide else { return image }
        let scale = maxSide / side
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1 // maxSide is pixels, not screen points
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
    }

    /// Tries decreasing JPEG quality until the data fits under 1 MB (LogMeal's hard limit).
    static func compressUnder1MB(_ image: UIImage) -> Data? {
        let limit = 1_000_000
        for quality in [0.6, 0.5, 0.4, 0.3] {
            if let data = image.jpegData(compressionQuality: quality), data.count < limit {
                return data
            }
        }
        return image.jpegData(compressionQuality: 0.2)
    }

    // MARK: - Hypo events

    static func fetchOpenHypoEvents() async throws -> [HypoEvent] {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/hypo-events?state=OPEN")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode([HypoEvent].self, from: data)
        }
    }

    static func confirmHypoEvent(id: String, grams: Double) async throws -> HypoEvent {
        try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/hypo-events/\(id)/confirm", method: "POST")
            req.httpBody = try JSONEncoder().encode(ConfirmHypoEventBody(grams: grams))
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(HypoEvent.self, from: data)
        }
    }

    static func dismissHypoEvent(id: String) async throws -> HypoEvent {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/hypo-events/\(id)/dismiss", method: "POST")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(HypoEvent.self, from: data)
        }
    }

    // MARK: - ISF meal-window profile

    /// One bucket of the per-user observational ISF profile, mirroring backend `IsfMealWindowDTO`.
    /// `isfMmolPerU` is nil when the bucket has < 7 weighted samples - the chart renders that as
    /// a gap with a "Run ISF experiment at this hour" CTA.
    struct IsfMealWindow: Decodable, Identifiable {
        let mealWindow: String       // "BREAKFAST" | "LUNCH" | "DINNER" | "NIGHT"
        let startHour: Int           // inclusive
        let endHour: Int             // exclusive (NIGHT wraps: 22 -> 5)
        let isfMmolPerU: Double?
        let weightedSamples: Double?
        let rawSampleCount: Int?
        let hasData: Bool
        let lastUpdated: Date?

        var id: String { mealWindow }

        var displayName: String {
            switch mealWindow {
            case "BREAKFAST": return "Breakfast"
            case "LUNCH":     return "Lunch"
            case "DINNER":    return "Dinner"
            case "NIGHT":     return "Night"
            default:          return mealWindow.capitalized
            }
        }

        /// e.g. "05:00 - 11:00". Used as the x-axis label.
        var rangeLabel: String {
            String(format: "%02d:00 - %02d:00", startHour, endHour)
        }
    }

    struct IsfMealWindowProfile: Decodable {
        let windows: [IsfMealWindow]
        let minWeightedSamples: Double
        let historyDays: Int
    }

    static func fetchIsfMealWindows() async throws -> IsfMealWindowProfile {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/isf/meal-windows")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(IsfMealWindowProfile.self, from: data)
        }
    }

    /// Forces a recompute from the last 14 days. Backed by the daily scheduler too; this is the
    /// "Refresh now" button.
    static func recomputeIsfMealWindows() async throws -> IsfMealWindowProfile {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/isf/meal-windows/recompute", method: "POST")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(IsfMealWindowProfile.self, from: data)
        }
    }

    // MARK: - ISF meal-window suggestion (morning banner)

    struct IsfMealWindowSuggestion: Decodable {
        let show: Bool
        let suppressReason: String?
        let twinReady: Bool?
        let twinApplied: Bool?
        let windows: [WindowProposal]
        let historyDays: Int?
        let minWeightedSamples: Double?
        let cadenceDays: Int?
        let nextEligibleAt: Date?
        /// "verification" or "decision" while an earlier change blocks Apply, "basal_first" while the
        /// long-acting dose has to be checked; nil from an older backend.
        let applyBlockedReason: String?
        /// Names these proposals; sent back on accept so that nothing unseen is applied. Nil from an older backend.
        let proposalToken: String?

        static let introText = "Based on your recent data, we suggest refining ISF and carb coefficients by time of day. Review and apply, or dismiss for a few days."

        struct WindowProposal: Decodable, Identifiable {
            let mealWindow: String
            let proposedIsf: Double?
            let currentIsf: Double?
            let hasData: Bool
            let weightedSamples: Double?
            let currentGramsPerUnit: Double?
            let proposedGramsPerUnit: Double?
            let ratioHasData: Bool?
            let ratioSamples: Int?
            let currentCsf: Double?
            let proposedCsf: Double?
            /// The g/U this window will have after Apply (10 x ISF / CSF); nil without a coefficient.
            let impliedGramsPerUnit: Double?

            var id: String { mealWindow }

            var hasIsfProposal: Bool { hasData && proposedIsf != nil }
            var hasRatioProposal: Bool { ratioHasData == true && proposedCsf != nil }

            var displayName: String {
                switch mealWindow {
                case "BREAKFAST": return "Breakfast"
                case "LUNCH": return "Lunch"
                case "DINNER": return "Dinner"
                case "NIGHT": return "Night"
                default: return mealWindow.capitalized
                }
            }
        }

        /// Windows with enough data to propose a new ISF or carb ratio.
        var proposalLines: [WindowProposal] { windows.filter { $0.hasIsfProposal || $0.hasRatioProposal } }

        /// All four windows in display order, padding with any missing ones.
        var allWindowsOrdered: [WindowProposal] {
            let order = ["BREAKFAST", "LUNCH", "DINNER", "NIGHT"]
            let byKey = Dictionary(uniqueKeysWithValues: windows.map { ($0.mealWindow, $0) })
            return order.map { key in
                byKey[key] ?? WindowProposal(mealWindow: key, proposedIsf: nil, currentIsf: nil, hasData: false, weightedSamples: nil,
                                       currentGramsPerUnit: nil, proposedGramsPerUnit: nil, ratioHasData: nil, ratioSamples: nil,
                                       currentCsf: nil, proposedCsf: nil, impliedGramsPerUnit: nil)
            }
        }
    }

    static func fetchIsfMealWindowSuggestion() async throws -> IsfMealWindowSuggestion {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/isf/meal-windows/suggestion")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(IsfMealWindowSuggestion.self, from: data)
        }
    }

    struct AcceptSuggestionBody: Encodable {
        let includeRatios: Bool
        let proposalToken: String?
    }

    /// `proposalToken` is the one of the suggestion on screen. 409 when it changed since or may not be applied now.
    static func acceptIsfMealWindowSuggestion(includeRatios: Bool = true, proposalToken: String?) async throws {
        try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/isf/meal-windows/suggestion/accept", method: "POST")
            req.httpBody = try JSONEncoder().encode(AcceptSuggestionBody(includeRatios: includeRatios, proposalToken: proposalToken))
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
        }
    }

    static func dismissIsfMealWindowSuggestion() async throws {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/isf/meal-windows/suggestion/dismiss", method: "POST")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
        }
    }

    /// Why the server refused with 409, in its own words; nil for any other error.
    static func conflictReason(_ error: Error) -> String? {
        guard case GlucoseMonitorAPI.APIError.httpStatus(409, let body) = error else { return nil }
        return MealPlanRules.serverMessage(body) ?? "This suggestion has changed. Please check it again."
    }

    // MARK: - Long-acting insulin suggestion

    /// Advice on the long-acting dose from the last clean nights. Only advice: the app never changes a dose.
    struct BasalSuggestion: Decodable, Equatable {
        /// Whether to show the card now; false for 3 days after an answer.
        let show: Bool
        /// "BASAL" while the long-acting dose comes before the coefficients, else "COEFFICIENTS".
        let stage: String?
        /// How many of the latest clean nights agree, 0-3.
        let cleanNights: Int?
        /// Why recent nights did not count.
        let blockers: [String]?
        /// "FLAT", "RISING" or "FALLING" once three nights agree.
        let verdict: String?
        /// Nil without a dose, or when it is logged as several injections.
        let currentUnits: Double?
        /// Nil when there is no dose to suggest, whatever the verdict.
        let proposedUnits: Int?
        /// The latest clean nights, newest first.
        let nights: [Night]?

        struct Night: Decodable, Equatable, Identifiable {
            /// The evening the night began on, "yyyy-MM-dd".
            let date: String
            let verdict: String
            let startMmol: Double
            let endMmol: Double
            let hours: Double

            var id: String { date }
        }
    }

    /// 404 while the feature is off or the backend is older.
    static func fetchBasalSuggestion() async throws -> BasalSuggestion {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/basal/suggestion")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(BasalSuggestion.self, from: data)
        }
    }

    /// Records that the user has taken note of the suggested dose. 409 when none is shown.
    static func acceptBasalSuggestion() async throws {
        try await answerBasalSuggestion("accept")
    }

    /// Hides the card for 3 days. 409 when it is not shown.
    static func dismissBasalSuggestion() async throws {
        try await answerBasalSuggestion("dismiss")
    }

    private static func answerBasalSuggestion(_ answer: String) async throws {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/basal/suggestion/\(answer)", method: "POST")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
        }
    }

    // MARK: - Coefficient verification

    /// Puts back the coefficients used before the checked change. 409 when nothing awaits a decision.
    static func restoreCoefficients() async throws {
        try await answerVerification("restore")
    }

    /// Keeps the checked coefficients. 409 when nothing awaits a decision.
    static func keepCoefficients() async throws {
        try await answerVerification("keep")
    }

    private static func answerVerification(_ answer: String) async throws {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/isf/meal-windows/verification/\(answer)", method: "POST")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
        }
    }

    // MARK: - COB Settings

    static func fetchCOBSettings() async throws -> COBSettings {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/user-settings/")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(COBSettings.self, from: data)
        }
    }

    static func saveCOBSettings(_ settings: COBSettings) async throws -> COBSettings {
        try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/user-settings/", method: "POST")
            req.httpBody = try JSONEncoder().encode(settings)
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(COBSettings.self, from: data)
        }
    }

    // MARK: - Glucose calculations

    /// A single prospective meal event (analysed but not yet saved to notes).
    /// Sent to the backend so COB/IOB can include the in-progress meal in the prediction.
    struct ProspectiveNote: Encodable {
        let carbs: Double?
        let insulin: Double?
        let meal: String
        /// Serialised NutritionSnapshot JSON - same format stored in Note.nutritionProfile.
        let nutritionProfileJson: String?
        /// Minutes ago the meal started; 0 = eating right now.
        let minutesAgo: Int
    }

    /// Maps a CGM trend arrow string to mmol/L per minute velocity.
    static func trendArrowToVelocity(_ arrow: String?) -> Double { TrendArrow.velocity(arrow) }

    /// Decodes a cached `POST /api/glucose-calculations/` response body.
    static func decodeGlucoseCalculationsResponse(from data: Data) -> GlucoseCalculationsResponse? {
        let decoder = GlucoseMonitorAPI.jsonDecoder()
        guard let envelope = try? decoder.decode(GlucoseCalculationsResponse.Envelope.self, from: data) else {
            return nil
        }
        return envelope.data
    }

    static func fetchGlucoseCalculations(
        currentGlucose: Double,
        trendArrow: String? = nil,
        prospectiveSnapshot: NutritionSnapshot? = nil
    ) async throws -> GlucoseCalculationsResponse {
        try await fetchGlucoseCalculationsWithRawResponse(
            currentGlucose: currentGlucose,
            trendArrow: trendArrow,
            prospectiveSnapshot: prospectiveSnapshot
        ).response
    }

    static func fetchGlucoseCalculationsWithRawResponse(
        currentGlucose: Double,
        trendArrow: String? = nil,
        prospectiveSnapshot: NutritionSnapshot? = nil
    ) async throws -> (response: GlucoseCalculationsResponse, rawData: Data) {
        try await performWithRefresh {
            // Trailing slash matches web axios baseURL + post('/') and Spring `@PostMapping("/")`.
            var req = try authorizedRequest(path: "/api/glucose-calculations/", method: "POST")

            struct TimeInfo: Encodable {
                let timestamp: String
                let timezone: String
                let timezoneOffset: Int
            }
            struct Body: Encodable {
                let currentGlucose: Double
                let includePredictionFactors: Bool
                let clientTimeInfo: TimeInfo
                let prospectiveNotes: [ProspectiveNote]?
                let currentTrendMmolPerMin: Double
            }

            let tz = TimeZone.current
            // Same as web `getClientTimeInfo()` / note payloads: naive local wall time, not UTC ISO8601 with Z.
            // Backend compares this to note timestamps (also local wall time) for COB windows and decay.

            var prospectiveNotes: [ProspectiveNote]? = nil
            if let snap = prospectiveSnapshot, let carbs = snap.totalCarbs, carbs > 0 {
                // Serialise the snapshot fields into the nutritionProfileJson the backend expects.
                let profileJson = snapshotToNutritionProfileJson(snap)
                prospectiveNotes = [ProspectiveNote(
                    carbs: snap.totalCarbs,
                    insulin: nil,          // no insulin yet - user hasn't dosed
                    meal: "Prospective",
                    nutritionProfileJson: profileJson,
                    minutesAgo: 0
                )]
            }

            let body = Body(
                currentGlucose: currentGlucose,
                includePredictionFactors: true,
                clientTimeInfo: TimeInfo(
                    timestamp: formatNoteTimestampForRequest(Date()),
                    timezone: tz.identifier,
                    timezoneOffset: tz.secondsFromGMT() / 60   // iOS-9 fix: remove erroneous negation; header (line 350) and body must agree
                ),
                prospectiveNotes: prospectiveNotes,
                currentTrendMmolPerMin: trendArrowToVelocity(trendArrow)
            )
            req.httpBody = try JSONEncoder().encode(body)

            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)

            let decoder = GlucoseMonitorAPI.jsonDecoder()
            let envelope = try decoder.decode(GlucoseCalculationsResponse.Envelope.self, from: data)
            guard let result = envelope.data else {
                throw GlucoseMonitorAPI.APIError.decoding(
                    NSError(
                        domain: "BackendAPI", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: envelope.message ?? "No calculation data returned"]
                    )
                )
            }
            return (result, data)
        }
    }

    /// Decodes a stored Note.nutritionProfile JSON string back into its macro fields (protein,
    /// fat, fiber, totalCarbs, ...), or nil if the note has no nutrition profile / it isn't valid JSON.
    static func parseNutritionProfile(_ json: String?) -> NutritionSnapshot? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NutritionSnapshot.self, from: data)
    }

    /// Protein/fat/fiber values for pre-populating EditNoteSheet's sliders, parsed from
    /// `note.nutritionProfile` and snapped to the same step sizes as the sliders
    /// (protein/fat: 5g steps up to 100g, fiber: 1g steps up to 50g). Returns all-zero
    /// values when the note has no nutrition profile.
    static func initialMacroValues(from note: GlucoseNote) -> (protein: Int, fat: Int, fiber: Int) {
        let macros = parseNutritionProfile(note.nutritionProfile)
        func grams(_ value: Double?) -> Int { min(500, max(0, Int((value ?? 0).rounded()))) }
        let protein = grams(macros?.protein)
        let fat = grams(macros?.fat)
        let fiber = grams(macros?.fiber)
        return (protein, fat, fiber)
    }

    /// Minimal nutrition-profile JSON for notes with manually-entered macros (no food scan).
    /// The backend stores this in Note.nutritionProfile so the prediction pipeline can read macros.
    static func macroNutritionProfileJson(carbs: Double, protein: Double, fat: Double, fiber: Double) -> String? {
        struct M: Encodable {
            let totalCarbs: Double?
            let protein: Double?
            let fat: Double?
            let fiber: Double?
        }
        let p = M(
            totalCarbs: carbs > 0 ? carbs : nil,
            protein:    protein > 0 ? protein : nil,
            fat:        fat > 0 ? fat : nil,
            fiber:      fiber > 0 ? fiber : nil
        )
        return (try? JSONEncoder().encode(p)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Converts a NutritionSnapshot into the JSON string expected by Note.nutritionProfile /
    /// ProspectiveNoteDTO.nutritionProfileJson on the backend.
    static func snapshotToNutritionProfileJson(_ snap: NutritionSnapshot) -> String? {
        struct ProfileFields: Encodable {
            let absorptionMode: String?
            let estimatedGi: Double?
            let glycemicLoad: Double?
            let fiber: Double?
            let protein: Double?
            let fat: Double?
            let absorptionSpeedClass: String?
            let totalCarbs: Double?
            let patternName: String?
            let bolusStrategy: String?
            let suggestedDurationHours: Double?
        }
        let fields = ProfileFields(
            absorptionMode: snap.absorptionMode,
            estimatedGi: snap.estimatedGi,
            glycemicLoad: snap.glycemicLoad,
            fiber: snap.fiber,
            protein: snap.protein,
            fat: snap.fat,
            absorptionSpeedClass: snap.absorptionSpeedClass,
            totalCarbs: snap.totalCarbs,
            patternName: snap.patternName,
            bolusStrategy: snap.bolusStrategy,
            suggestedDurationHours: snap.suggestedDurationHours
        )
        return (try? JSONEncoder().encode(fields)).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: - Insulin preferences

    static func fetchInsulinCatalog(category: String? = nil) async throws -> [InsulinCatalogEntry] {
        try await performWithRefresh {
            let path = category.map { "/api/insulin-catalog?category=\($0)" } ?? "/api/insulin-catalog"
            let req = try authorizedRequest(path: path)
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode([InsulinCatalogEntry].self, from: data)
        }
    }

    static func fetchInsulinPreferences() async throws -> UserInsulinPreferences {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/user/insulin-preferences")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(UserInsulinPreferences.self, from: data)
        }
    }

    /// Saves insulin preferences. `longActingInjectionTime` ("HH:mm") drives the hint on the
    /// long-acting logging action (it never blocks logging): nil leaves the stored value unchanged, "" clears it, "HH:mm" sets it.
    static func saveInsulinPreferences(rapidCode: String, longActingCode: String,
                                       longActingInjectionTime: String? = nil) async throws -> UserInsulinPreferences {
        try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/user/insulin-preferences", method: "PUT")
            struct Body: Encodable {
                let rapidInsulinCode: String
                let longActingInsulinCode: String
                let longActingInjectionTime: String?
            }
            req.httpBody = try JSONEncoder().encode(Body(
                rapidInsulinCode: rapidCode,
                longActingInsulinCode: longActingCode,
                longActingInjectionTime: longActingInjectionTime))
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(UserInsulinPreferences.self, from: data)
        }
    }

    /// On-demand LibreLinkUp sync: asks the backend to fetch fresh CGM readings immediately,
    /// bypassing the periodic scheduler, so the chart cache is up to date before we read it.
    /// The backend serialises per-user syncs and coalesces rapid repeat calls. Best-effort -
    /// callers should treat failure as non-fatal (the cached data still loads). Returns the
    /// server outcome string (e.g. "NEW_DATA", "NO_CHANGE", "IN_PROGRESS").
    @discardableResult
    static func syncLibreNow() async throws -> String {
        // The backend waits on LibreLinkUp here, so a timeout means LLU is slow, not that the backend is gone.
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/libre/sync-now", method: "POST")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            struct Resp: Decodable { let outcome: String }
            return (try? GlucoseMonitorAPI.jsonDecoder().decode(Resp.self, from: data))?.outcome ?? "OK"
        }
    }

    /// LibreLinkUp availability from the backend's per-user circuit breaker (`GET /api/libre/status`).
    /// `available == false` means the stored readings are stale.
    struct LibreUpstreamStatus: Decodable, Equatable {
        let available: Bool
        /// Breaker state: CLOSED, OPEN or HALF_OPEN.
        let state: String
        /// Seconds until an open breaker allows the next reconnect attempt; nil unless OPEN.
        let retryInSeconds: Int?
        /// Epoch ms of the newest stored reading; nil when none (or an older backend).
        var lastReadingAt: Int64? = nil
        /// True when the newest stored reading is older than 15 min; nil from an older backend.
        var readingsStale: Bool? = nil
        /// True when LibreLinkUp rejected the saved email/password, so the backend has paused the
        /// sync until they are entered again; nil from an older backend.
        var credentialsRejected: Bool? = nil

        /// The newest stored reading's time.
        var lastReadingDate: Date? {
            lastReadingAt.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
        }
    }

    /// Cheap: the backend reads in-memory breaker state and never calls LibreLinkUp.
    static func fetchLibreUpstreamStatus() async throws -> LibreUpstreamStatus {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/libre/status")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(LibreUpstreamStatus.self, from: data)
        }
    }

    // MARK: - Nightscout

    /// Live Nightscout proxy (`useStored=false`) or DB-cached entries from last successful sync (`useStored=true`).
    static func fetchNightscoutEntries(count: Int = 24, useStored: Bool = false) async throws -> [NightscoutEntry] {
        try await performWithRefresh {
            let stored = useStored ? "true" : "false"
            let req = try authorizedRequest(path: "/api/nightscout/entries?count=\(count)&useStored=\(stored)")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            let decoder = GlucoseMonitorAPI.jsonDecoder()
            return try decoder.decode([NightscoutEntry].self, from: data)
        }
    }

    /// Stored chart points written by the backend when a live sync succeeds (`EnhancedNightscoutService` strategy 3).
    static func fetchNightscoutChartData(count: Int = 100, since: Date? = nil) async throws -> [NightscoutEntry] {
        try await performWithRefresh {
            var path = "/api/nightscout/chart-data?count=\(count)"
            if let since {
                let epochMs = Int64(since.timeIntervalSince1970 * 1000)
                path += "&since=\(epochMs)"
            }
            let req = try authorizedRequest(path: path)
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode([NightscoutEntry].self, from: data)
        }
    }

    /// Fetches Nightscout entries using a progressive fallback strategy (live -> stored -> chart-data).
    ///
    /// iOS-P1-5 fix: the `useStored` fallback (strategy 2) is only attempted when the live call
    /// throws an error - not when it succeeds but returns an empty list. An empty live response
    /// means the backend successfully reached Nightscout and got 0 entries; hammering `useStored`
    /// and `chart-data` in that case wastes RPS and battery without adding new data.
    /// Strategies 2 and 3 are still tried when strategy 1 throws (network / 5xx).
    static func fetchNightscoutEntriesWithFallbacks(count: Int) async throws -> [NightscoutEntry] {
        var firstError: Error?

        // Strategy 1: live Nightscout proxy.
        do {
            let fresh = try await fetchNightscoutEntries(count: count, useStored: false)
            // If the live call succeeded (no throw), return whatever we got - even empty.
            // Falling through to strategy 2 when the server returned 0 entries just adds
            // unnecessary HTTP round-trips.
            return fresh
        } catch {
            firstError = error
        }

        // Strategies 2 & 3 only run when strategy 1 threw (backend unreachable, 5xx, etc.).
        do {
            let cached = try await fetchNightscoutEntries(count: count, useStored: true)
            if !cached.isEmpty { return cached }
        } catch {
            if firstError == nil { firstError = error }
        }

        do {
            let chart = try await fetchNightscoutChartData(count: count)
            if !chart.isEmpty { return chart }
        } catch {
            if firstError == nil { firstError = error }
        }

        throw firstError ?? GlucoseMonitorAPI.APIError.httpStatus(
            400,
            "No glucose data (live or cached). Open Settings, check Nightscout URL and API secret, then Save."
        )
    }

    static func fetchNightscoutConfig() async throws -> NightscoutConfig? {
        try await performWithRefresh {
            let req = try authorizedRequest(path: "/api/user/data-source-config/active/NIGHTSCOUT")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw GlucoseMonitorAPI.APIError.httpStatus(-1, nil)
            }
            if http.statusCode == 404 { return nil }
            try checkStatus(resp, data: data)
            let dto = try GlucoseMonitorAPI.jsonDecoder().decode(UserDataSourceNightscoutResponse.self, from: data)
            guard let url = dto.nightscoutUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
                return nil
            }
            return NightscoutConfig(
                url: url,
                secret: dto.nightscoutApiSecret,
                token: dto.nightscoutApiToken
            )
        }
    }

    static func saveNightscoutConfig(_ config: NightscoutConfig) async throws {
        try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/user/data-source-config", method: "POST")
            let body = NightscoutConfigSaveBody(
                dataSource: "NIGHTSCOUT",
                nightscoutUrl: config.url.trimmingCharacters(in: .whitespacesAndNewlines),
                nightscoutApiSecret: config.secret?.isEmpty == true ? nil : config.secret,
                nightscoutApiToken: config.token?.isEmpty == true ? nil : config.token,
                isActive: true
            )
            req.httpBody = try JSONEncoder().encode(body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            try checkStatus(resp, data: data)
        }
    }

    // MARK: - Nutrition

    /// Send a meal photo to the backend vision LLM and get a NutritionSnapshot back.
    static func analyzePhotoNutrition(image: UIImage) async throws -> NutritionSnapshot {
        let squareImage = cropToSquare(image)
        let resized = resizeImage(squareImage, maxSide: 1024)
        guard let jpeg = compressUnder1MB(resized) else {
            throw GlucoseMonitorAPI.APIError.decoding(
                NSError(domain: "BackendAPI", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "Could not compress image under 1 MB"])
            )
        }
        return try await performWithRefresh {
            var req = try authorizedRequest(path: "/api/nutrition/analyze-image", method: "POST")
            let boundary = "Boundary-\(UUID().uuidString)"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"photo\"; filename=\"meal.jpg\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
            body.append(jpeg)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            req.httpBody = body
            req.timeoutInterval = 300
            let (data, resp) = try await photoAnalysisSession.data(for: req)
            try checkStatus(resp, data: data)
            return try GlucoseMonitorAPI.jsonDecoder().decode(NutritionSnapshot.self, from: data)
        }
    }

    // MARK: - Glucose status (Nightscout mg/dL)

    static func glucoseStatus(_ value: Double?, unit: String?) -> String {
        guard let v = value else { return "unknown" }
        // Nightscout sgv is mg/dL unless the unit says mmol.
        return GlucoseBand.status(mmol: GlucoseUnit.isMmol(unit) ? v : GlucoseUnit.mgdlToMmol(v))
    }
}

// MARK: - Unit-bearing field names
//
// The backend now sends carbsGrams, insulinUnits, glucoseMmolL, carbHalfLifeMinutes and maxCobDurationMinutes next to the
// old carbs, insulin, glucoseValue, carbHalfLife and maxCOBDuration. The app reads the new names first and falls back
// to the old ones, so it works with a backend on either side of the rename. The decoders live in extensions so the
// memberwise initialisers stay.

extension BackendAPI.GlucoseNote {
    private enum NoteKeys: String, CodingKey {
        case id, timestamp, carbs, carbsGrams, insulin, insulinUnits, meal, comment, glucoseValue, glucoseMmolL
        case absorptionMode, nutritionProfile, type, photoUrl, activityType, intensity, durationMin, siteZone
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: NoteKeys.self)
        id = try c.decode(String.self, forKey: .id)
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp)
        carbs = try c.decodeIfPresent(Double.self, forKey: .carbsGrams) ?? c.decode(Double.self, forKey: .carbs)
        insulin = try c.decodeIfPresent(Double.self, forKey: .insulinUnits) ?? c.decode(Double.self, forKey: .insulin)
        meal = try c.decode(String.self, forKey: .meal)
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
        glucoseValue = try c.decodeIfPresent(Double.self, forKey: .glucoseMmolL)
            ?? c.decodeIfPresent(Double.self, forKey: .glucoseValue)
        absorptionMode = try c.decodeIfPresent(String.self, forKey: .absorptionMode)
        nutritionProfile = try c.decodeIfPresent(String.self, forKey: .nutritionProfile)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        photoUrl = try c.decodeIfPresent(String.self, forKey: .photoUrl)
        activityType = try c.decodeIfPresent(String.self, forKey: .activityType)
        intensity = try c.decodeIfPresent(String.self, forKey: .intensity)
        durationMin = try c.decodeIfPresent(Int.self, forKey: .durationMin)
        siteZone = try c.decodeIfPresent(String.self, forKey: .siteZone)
    }
}

extension BackendAPI.COBSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        carbHalfLife = try c.decodeIfPresent(Double.self, forKey: .carbHalfLifeMinutes)
            ?? c.decode(Double.self, forKey: .carbHalfLife)
        maxCOBDuration = try c.decodeIfPresent(Double.self, forKey: .maxCobDurationMinutes)
            ?? c.decode(Double.self, forKey: .maxCOBDuration)
        bodyWeightKg = try c.decodeIfPresent(Double.self, forKey: .bodyWeightKg)
        isfBreakfast = try c.decodeIfPresent(Double.self, forKey: .isfBreakfast) ?? 1.0
        isfLunch = try c.decodeIfPresent(Double.self, forKey: .isfLunch) ?? 1.0
        isfDinner = try c.decodeIfPresent(Double.self, forKey: .isfDinner) ?? 1.0
        isfNight = try c.decodeIfPresent(Double.self, forKey: .isfNight) ?? 1.0
        targetGlucoseMmol = try c.decodeIfPresent(Double.self, forKey: .targetGlucoseMmol)
        rescueCarbsG = try c.decodeIfPresent(Int.self, forKey: .rescueCarbsG)
        csfBreakfast = try c.decodeIfPresent(Double.self, forKey: .csfBreakfast)
        csfLunch = try c.decodeIfPresent(Double.self, forKey: .csfLunch)
        csfDinner = try c.decodeIfPresent(Double.self, forKey: .csfDinner)
        csfNight = try c.decodeIfPresent(Double.self, forKey: .csfNight)
        gramsPerUnitBreakfast = try c.decodeIfPresent(Double.self, forKey: .gramsPerUnitBreakfast)
        gramsPerUnitLunch = try c.decodeIfPresent(Double.self, forKey: .gramsPerUnitLunch)
        gramsPerUnitDinner = try c.decodeIfPresent(Double.self, forKey: .gramsPerUnitDinner)
        gramsPerUnitNight = try c.decodeIfPresent(Double.self, forKey: .gramsPerUnitNight)
    }
}
