import AppKit
import UserNotifications
import os

/// Tells about each new version once, with a notification that leads to its page.
@MainActor
final class UpdateNotice: NSObject, UNUserNotificationCenterDelegate {
    private static let id = "update", told = "toldVersion", link = "page"
    private let log = Logger(subsystem: "local.agentwatch", category: "update")
    private let center = UNUserNotificationCenter.current()

    /// Has to happen while the app starts, because a click on an old notification may be what opened it.
    func start() { center.delegate = self }

    /// Pass nil if this is the newest version.
    func tell(_ update: UpdateCheck.Release?) async {
        guard let update else { return center.removeDeliveredNotifications(withIdentifiers: [Self.id]) }
        guard UserDefaults.standard.string(forKey: Self.told) != update.version else { return }
        do {
            // macOS asks the first time only. The window shows the update either way.
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
            let content = UNMutableNotificationContent()
            content.title = "Agent Watch \(update.version) is available"
            content.body = "Click to see what's new and download it."
            content.userInfo = [Self.link: update.page.absoluteString]
            // The same name each time, so that a newer version takes the place of the one before.
            try await center.add(UNNotificationRequest(identifier: Self.id, content: content, trigger: nil))
            UserDefaults.standard.set(update.version, forKey: Self.told)
            log.notice("Told about \(update.version, privacy: .public)")
        } catch {
            log.error("Couldn't tell about the update: \(String(describing: error), privacy: .public)")
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let clicked = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        let page = UpdateCheck.page(response.notification.request.content.userInfo["page"] as? String)
        DispatchQueue.main.async {
            if clicked, let page { NSWorkspace.shared.open(page) }
            done()
        }
    }
}
