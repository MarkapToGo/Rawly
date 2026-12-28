import Foundation
import UserNotifications

/// Free signing expires after seven days. The date comes from the profile inside the app.
enum Provisioning {
    static let expiration: Date? = {
        #if os(macOS)
        let url = Bundle.main.bundleURL.appending(path: "Contents/embedded.provisionprofile")
        #else
        let url = Bundle.main.bundleURL.appending(path: "embedded.mobileprovision")
        #endif
        // The property list sits readable inside the signed container.
        guard let data = try? Data(contentsOf: url), let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }()

    private static let reminderID = "expiration"

    /// Replaces the reminder, so a renewed app never warns about the old date.
    static func updateReminder(isOn: Bool) async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [reminderID])
        guard isOn, let expiration else { return !isOn }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        let date = expiration.addingTimeInterval(-2 * 86_400)
        guard date > .now else { return true }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(AppInfo.name) expires in 2 days")
        content.body = String(localized: "Connect to the Wi-Fi of your Mac so it can renew the app.")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: date.timeIntervalSinceNow, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: reminderID, content: content, trigger: trigger))
        return true
    }
}
