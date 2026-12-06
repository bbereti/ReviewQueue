import AppKit
import ReviewCore
import UserNotifications

/// Posts system notifications. Clicking one opens the PR; its actions snooze it.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let onSnooze: @MainActor @Sendable (_ key: String, SnoozeOption) -> Void

    init(onSnooze: @escaping @MainActor @Sendable (_ key: String, SnoozeOption) -> Void) {
        self.onSnooze = onSnooze
        super.init()
        center.delegate = self
        let actions = SnoozeOption.allCases.map {
            UNNotificationAction(identifier: "snooze.\($0.rawValue)", title: "Snooze \($0.title.lowercased())")
        }
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "review", actions: actions, intentIdentifiers: [])
        ])
    }

    // Static and nonisolated so the non-Sendable settings object never leaves this function.
    nonisolated static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    nonisolated static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func post(_ request: ReviewRequest, kind: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "review"
        content.userInfo = ["url": request.url.absoluteString, "key": Attention.key(for: request)]
        center.add(UNNotificationRequest(identifier: "\(kind)-\(request.id)", content: content, trigger: nil))
    }

    /// A plain notification that opens `url` when clicked.
    func post(id: String, title: String, body: String, url: URL) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["url": url.absoluteString]
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier

        if action.hasPrefix("snooze."),
           let option = SnoozeOption(rawValue: String(action.dropFirst("snooze.".count))),
           let key = info["key"] as? String {
            await onSnooze(key, option)
        } else if let string = info["url"] as? String, let url = URL(string: string) {
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }

    // Show banners even while the dropdown or a window is open (the app counts as active then).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
