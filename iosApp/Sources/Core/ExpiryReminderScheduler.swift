import Foundation
import Shared
#if os(iOS)
import UserNotifications
#endif

/// Local notifications 3 days and 1 day before the provider-reported expiry date.
/// iOS only; on tvOS the Home banner is the only reminder.
enum ExpiryReminderScheduler {
    static let prefix = "expiry."
    /// Without the user asking for it, the permission prompt only comes up when a list expires within this time.
    private static let askWithinMs: Int64 = 7 * 24 * 3600 * 1000
    /// UserDefaults: when each reminder was first planned ("<id>@<expiry>" → fire time, epoch ms).
    private static let plannedKey = "expiryRemindersPlanned"

    /// `mayAsk`: the user has just switched the reminders on, so the system permission prompt may be shown now.
    /// Returns true when notifications are denied to the app in the system settings (Settings says so).
    @MainActor
    static func reschedule(core: StePlayerCore, sources: [Source], mayAsk: Bool) async -> Bool {
        #if os(iOS)
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let stale = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: stale)

        let reminders = (try? await core.reminders.pendingReminders(localUtcOffsetSec: Int64(TimeZone.current.secondsFromGMT()))) ?? []
        let status = await center.notificationSettings().authorizationStatus
        if status == .denied { return true }
        guard !reminders.isEmpty, sources.contains(where: { $0.expiresAt != nil }) else { return false }
        let now = Int64.nowMs
        if status == .notDetermined {
            // Asked in context only: when the user turns the reminders on, or when a list is about to expire.
            // Asking as soon as a list had an expiry date put the system prompt over the first sync screen,
            // seconds after "Salva e connetti", with nothing on screen explaining it.
            let near = sources.contains { s in
                guard let expiry = s.expiresAt?.int64Value else { return false }
                return expiry > now && expiry - now <= askWithinMs
            }
            guard mayAsk || near else { return false }
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return true }
        }
        // For a reminder whose time has passed the core answers "in a minute", and it does so at every call
        // (app start, sync, list change): without a memory the same reminder would come back at every launch
        // of the last days. The first plan of each one is kept, and a plan that is in the past is not repeated.
        let defaults = UserDefaults.standard
        let planned = defaults.dictionary(forKey: plannedKey) as? [String: Int] ?? [:]
        var plans: [String: Int] = [:]
        for r in reminders {
            let expiry = sources.first(where: { $0.id == r.sourceId })?.expiresAt?.int64Value ?? 0
            let key = "\(r.id)@\(expiry)"
            let catchUp = r.fireAtMs <= now + 120_000
            let fireAt = catchUp ? Int64(planned[key] ?? Int(r.fireAtMs)) : r.fireAtMs
            plans[key] = Int(fireAt)
            guard fireAt > now + 1000 else { continue }
            let content = UNMutableNotificationContent()
            content.title = r.title
            content.body = r.body
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(fireAt - now) / 1000, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: r.id, content: content, trigger: trigger))
        }
        defaults.set(plans, forKey: plannedKey)
        return false
        #else
        return false
        #endif
    }
}
