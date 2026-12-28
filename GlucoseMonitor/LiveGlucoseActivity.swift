import Foundation
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif

/// The Lock Screen live glucose card (ActivityKit). Started while the app is open, updated whenever the app
/// refreshes (foreground or background); without a push service it cannot update on its own, so the card
/// shows the reading's age itself and dims once the data is old.
enum LiveGlucoseActivity {
    static let enabledKey = "gm_live_activity_enabled"
    private static let startedKey = "gm_live_activity_started"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: enabledKey)
        if on {
            if let snapshot = LockScreenWidgetSnapshot.load() { sync(snapshot) }
        } else {
            end()
        }
    }

    static func sync(_ snapshot: LockScreenWidgetSnapshot) {
        guard #available(iOS 16.2, *) else { return }
        Task { @MainActor in await Impl.sync(snapshot) }
    }

    static func end() {
        guard #available(iOS 16.2, *) else { return }
        Task { @MainActor in await Impl.endAll() }
    }

    @available(iOS 16.2, *)
    private enum Impl {
        /// iOS ends a card after 8 hours; a fresh one is started a little before that while the app is open.
        static let maxAge: TimeInterval = 7 * 3600

        @MainActor static func sync(_ snapshot: LockScreenWidgetSnapshot) async {
            guard LiveGlucoseActivity.isEnabled, ActivityAuthorizationInfo().areActivitiesEnabled,
                  snapshot.glucoseValue != nil else { return }
            let state = GlucoseActivityAttributes.ContentState(snapshot: snapshot)
            let content = ActivityContent(state: state,
                                          staleDate: snapshot.savedAt.addingTimeInterval(LockScreenWidgetSnapshot.staleAfter))
            let running = Activity<GlucoseActivityAttributes>.activities
            let isActive = UIApplication.shared.applicationState == .active
            let started = UserDefaults.standard.object(forKey: startedKey) as? Date
            let tooOld = started.map { Date().timeIntervalSince($0) > maxAge } ?? false

            if let current = running.first, !(tooOld && isActive) {
                for extra in running.dropFirst() { await extra.end(nil, dismissalPolicy: .immediate) }
                if current.content.state != state { await current.update(content) }
                return
            }
            guard isActive else { return }   // a card can only be started with the app open
            await endAll()
            let attributes = GlucoseActivityAttributes(
                initial: ProfileAvatar.initials(GlucoseMonitorAPI.storedAppUsername()).prefix(1).description)
            if (try? Activity.request(attributes: attributes, content: content, pushType: nil)) != nil {
                UserDefaults.standard.set(Date(), forKey: startedKey)
            }
        }

        @MainActor static func endAll() async {
            for activity in Activity<GlucoseActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            UserDefaults.standard.removeObject(forKey: startedKey)
        }
    }
}
