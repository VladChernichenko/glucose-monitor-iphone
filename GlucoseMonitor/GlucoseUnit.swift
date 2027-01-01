import Foundation

/// Single source of truth for blood-glucose unit conversion (mg/dL ⇄ mmol/L).
///
/// Replaces the `18.018` factor that was duplicated across the app and widget (iOS iM2).
/// Keeping one definition avoids subtle inconsistencies in a medical calculation.
enum GlucoseUnit {

    /// mg/dL per mmol/L. 1 mmol/L of glucose ≈ 18.018 mg/dL.
    static let mgdlPerMmol: Double = 18.018

    static func mgdlToMmol(_ mgdl: Double) -> Double { mgdl / mgdlPerMmol }
    static func mmolToMgdl(_ mmol: Double) -> Double { mmol * mgdlPerMmol }

    /// True when the unit string denotes mg/dL.
    static func isMgdl(_ unit: String?) -> Bool {
        unit?.lowercased().contains("mg") == true
    }

    /// True when the unit string denotes mmol/L.
    static func isMmol(_ unit: String?) -> Bool {
        unit?.lowercased().contains("mmol") == true
    }

    /// Convert a value expressed in `unit` to mmol/L. Unknown/`nil` units are assumed to already be mmol/L.
    static func toMmol(_ value: Double, unit: String?) -> Double {
        isMgdl(unit) ? mgdlToMmol(value) : value
    }

    /// Convert an mmol/L value into `displayUnit`. Unknown/`nil` units render as mmol/L.
    static func fromMmol(_ mmol: Double, displayUnit: String?) -> Double {
        isMgdl(displayUnit) ? mmolToMgdl(mmol) : mmol
    }
}

/// Which build this is. The App Store build (`APPSTORE`, see `Config/AppStore.xcconfig`) is a diabetes
/// diary: no forecast, dose advice or coefficient fitting anywhere. IOB and COB are shown. Lives in this file
/// because every target (app, widgets, watch, complication) already compiles it.
enum AppFlavor {
#if APPSTORE
    static let advice = false
#else
    static let advice = true
#endif
    /// Tells the backend which build is asking, so its chat keeps to the diary too.
    static let header = "X-App-Flavor"
    static let diaryValue = "appstore"
}

/// The one set of glucose bands for the phone badge, the watch, the widgets and the Live Activity,
/// in mmol/L (the international consensus ranges: <3.0 level 2 low, <3.9 low, 3.9-10.0 in range,
/// >10.0 high, >13.9 level 2 high).
///
/// Before this, "critical" meant below 54 mg/dL (3.0) on the phone's Nightscout path but 13.9 and
/// above on the watch, the widgets and the backend's Libre status, so the same word could mean an
/// urgent low on one screen and a high on another. An urgent low and a very high now have names
/// of their own, and the backend's status string is no longer trusted for the badge.
enum GlucoseBand {
    static let urgentLow = "urgent_low"
    static let low = "low"
    static let normal = "normal"
    static let high = "high"
    static let veryHigh = "very_high"

    static func status(mmol: Double) -> String {
        if mmol < 3.0 { return urgentLow }
        if mmol < 3.9 { return low }
        if mmol < 10.0 { return normal }
        if mmol < 13.9 { return high }
        return veryHigh
    }

    /// Band for a value in `unit` (unknown or nil units are mmol/L, as `GlucoseUnit.toMmol`).
    static func status(value: Double?, unit: String?) -> String? {
        value.map { status(mmol: GlucoseUnit.toMmol($0, unit: unit)) }
    }

    /// The badge word for a band. Nil for an unknown status. A "critical" saved by an older build
    /// keeps its old word until the next reading replaces it.
    static func label(_ status: String?) -> String? {
        switch status?.lowercased() {
        case urgentLow: return "Urgent low"
        case low: return "Low"
        case normal: return "Normal"
        case high: return "High"
        case veryHigh: return "Very high"
        case "critical": return "Critical"
        default: return nil
        }
    }
}
