import UIKit
import UserNotifications

/// Tells the user, with a notification, that no new glucose reading came for 10 minutes. It is scheduled
/// ahead each time a reading is seen, so it fires even if the app is closed by then; a newer reading
/// replaces it. If the app only learns of the silence later (a background refresh), it posts at once.
enum QuietDataAlert {
    static let enabledKey = "gm_quiet_alert_enabled"
    private static let requestId = "gm.quietData"
    private static let notifiedKey = "gm_quiet_alert_for"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: enabledKey)
        if !on { cancel() }
    }

    /// When the notification for this reading should fire; nil when it should not be sent.
    static func fireDelay(lastReading: Date, now: Date, appActive: Bool) -> TimeInterval? {
        let delay = lastReading.addingTimeInterval(AppState.cgmQuietNoticeAfter).timeIntervalSince(now)
        if delay >= 1 { return delay }
        // Already silent: tell a user who is not looking at the app; the banner covers the one who is.
        return appActive ? nil : 1
    }

    static func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [requestId])
        UserDefaults.standard.removeObject(forKey: notifiedKey)
    }

    /// Call after every refresh with the newest reading's time.
    @MainActor
    static func update(lastReading: Date?, now: Date = Date()) {
        guard isEnabled, let lastReading else { return }
        let stamp = lastReading.timeIntervalSince1970
        if UserDefaults.standard.double(forKey: notifiedKey) == stamp { return }   // this reading is already handled
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { Task { @MainActor in update(lastReading: lastReading, now: Date()) } }
                }
            case .authorized, .provisional, .ephemeral:
                Task { @MainActor in
                    let active = UIApplication.shared.applicationState == .active
                    center.removePendingNotificationRequests(withIdentifiers: [requestId])
                    UserDefaults.standard.set(stamp, forKey: notifiedKey)
                    guard let delay = fireDelay(lastReading: lastReading, now: Date(), appActive: active) else { return }
                    let content = UNMutableNotificationContent()
                    content.title = "No glucose data"
                    content.body = "No new reading for 10 minutes. Check the sensor and its connection."
                    content.sound = .default
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
                    try? await center.add(UNNotificationRequest(identifier: requestId, content: content, trigger: trigger))
                }
            default:
                break
            }
        }
    }
}
