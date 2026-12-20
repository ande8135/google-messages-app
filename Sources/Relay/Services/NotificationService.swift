import AppKit
@preconcurrency import UserNotifications

/// Identifiers shared with the nonisolated delegate callbacks.
private enum NotificationIDs {
    static let category = "relay.message"
    static let replyAction = "relay.reply"
    static let markReadAction = "relay.markRead"
    static let conversationKey = "conversationId"
}

/// Native macOS notifications with inline reply, grouped per conversation.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((String) -> Void)?
    var onReply: ((String, String) -> Void)?
    var onMarkRead: ((String) -> Void)?

    /// UNUserNotificationCenter crashes in a process without a bundle
    /// identifier (e.g. `swift run`), so notifications need the packaged .app.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func setUp() {
        guard let center else { return }
        center.delegate = self
        let reply = UNTextInputNotificationAction(
            identifier: NotificationIDs.replyAction,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Text Message"
        )
        let markRead = UNNotificationAction(identifier: NotificationIDs.markReadAction, title: "Mark as Read", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: NotificationIDs.category,
                actions: [reply, markRead],
                intentIdentifiers: [],
                options: []
            ),
        ])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                Log.error("Notification permission request failed: \(error.localizedDescription)", category: "notifications")
            } else {
                Log.info("Notification permission \(granted ? "granted" : "denied")", category: "notifications")
            }
        }
        Task { await logSettings() }
    }

    /// Human-readable permission state for Settings and the log.
    func authorizationSummary() async -> String {
        guard let center else { return "Unavailable (run the packaged Relay.app)" }
        let settings = await center.notificationSettings()
        let status: String = switch settings.authorizationStatus {
        case .authorized: "Allowed"
        case .provisional: "Allowed quietly (provisional)"
        case .denied: "Turned off in System Settings"
        case .notDetermined: "Not asked yet"
        case .ephemeral: "Allowed (ephemeral)"
        @unknown default: "Unknown"
        }
        let style: String = switch settings.alertStyle {
        case .banner: "banners"
        case .alert: "alerts"
        case .none: "no banners"
        @unknown default: "unknown style"
        }
        return "\(status), \(style)"
    }

    private func logSettings() async {
        Log.info("Notification settings: \(await authorizationSummary())", category: "notifications")
    }

    /// Settings ▸ Send Test Notification.
    func sendTest() {
        notify(
            about: Conversation(id: "relay-test", name: "Relay", snippet: "Notifications are working.", timestamp: "",
                                unread: true, fromMe: false, isGroup: false, avatarURL: nil),
            force: true
        )
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func notify(about conversation: Conversation, force: Bool = false) {
        guard let center else {
            Log.error("Notifications unavailable: no bundle identifier (not running as Relay.app)", category: "notifications")
            return
        }
        guard force || Prefs.bool(Prefs.notificationsEnabled) else {
            Log.info("Notification skipped: turned off in Relay Settings", category: "notifications")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = conversation.name
        content.body = Prefs.bool(Prefs.showPreviews) ? conversation.snippet : "New message"
        content.sound = Prefs.bool(Prefs.playSound) ? .default : nil
        content.categoryIdentifier = NotificationIDs.category
        content.threadIdentifier = conversation.id
        content.userInfo = [NotificationIDs.conversationKey: conversation.id]
        let conversationID = conversation.id
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            if let error {
                Log.error("Notification for \(conversationID) failed: \(error.localizedDescription)", category: "notifications")
            } else {
                Log.info("Notification delivered for \(conversationID)", category: "notifications")
            }
        }
    }

    func removeAll() {
        center?.removeAllDeliveredNotifications()
    }

    /// Removes delivered notifications for a conversation once it has been read.
    func clear(conversationID: String) {
        guard let center else { return }
        center.getDeliveredNotifications { notifications in
            let ids = notifications
                .filter { $0.request.content.threadIdentifier == conversationID }
                .map(\.request.identifier)
            if !ids.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // The store already suppresses alerts for the conversation on screen.
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let conversationID = response.notification.request.content.userInfo[NotificationIDs.conversationKey] as? String
        let action = response.actionIdentifier
        let replyText = (response as? UNTextInputNotificationResponse)?.userText
        completionHandler()

        guard let conversationID else { return }
        Task { @MainActor in
            switch action {
            case NotificationIDs.replyAction:
                if let replyText, !replyText.isEmpty { self.onReply?(conversationID, replyText) }
            case NotificationIDs.markReadAction:
                self.onMarkRead?(conversationID)
            case UNNotificationDismissActionIdentifier:
                break
            default:
                self.onOpen?(conversationID)
            }
        }
    }
}
