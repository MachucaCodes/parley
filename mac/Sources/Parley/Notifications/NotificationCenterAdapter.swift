import AppKit
import Foundation
import UserNotifications

/// Bridges new-message events into macOS user notifications and the Dock
/// badge. The store calls `onNewMessage(_:in:)` whenever a non-self message is
/// applied; the adapter handles dedupe (per message id) and respects the
/// "notify on focused chat" preference.
@MainActor
final class NotificationCenterAdapter {
    static let shared = NotificationCenterAdapter()

    private var deliveredIDs: Set<String> = []
    private var didRequestAuth = false

    /// `UNUserNotificationCenter.current()` requires the process to be a
    /// real `.app` bundle (it asserts `bundleProxyForCurrentProcess` is
    /// non-nil). When you launch via `swift run`, the executable lives at
    /// `.build/.../debug/Parley` with no Info.plist and the constructor
    /// crashes hard. We detect that here and degrade gracefully so the rest
    /// of the app still runs.
    private let isAppBundle: Bool = {
        Bundle.main.bundleIdentifier != nil
    }()

    private init() {}

    /// Idempotent — safe to call from `ParleyApp.task`.
    func requestAuthorizationIfNeeded() {
        guard !didRequestAuth else { return }
        didRequestAuth = true
        guard isAppBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// Update the Dock badge from the current total unread count.
    func setDockBadge(unreadCount: Int) {
        let enabled = UserDefaults.standard.object(forKey: SettingsKeys.dockBadgeEnabled) as? Bool ?? true
        let label = (enabled && unreadCount > 0) ? "\(unreadCount)" : ""
        NSApplication.shared.dockTile.badgeLabel = label.isEmpty ? nil : label
    }

    /// Post a notification for an inbound message — unless the chat is in
    /// focus and the user opted out of focused-chat banners.
    func notifyIfNeeded(message: Message, chatName: String, isCurrentChat: Bool) {
        let enabled = UserDefaults.standard.object(forKey: SettingsKeys.notificationsEnabled) as? Bool ?? true
        guard enabled else { return }

        let notifyFocused = UserDefaults.standard.bool(forKey: SettingsKeys.notifyOnFocusedChat)
        if isCurrentChat && !notifyFocused { return }

        guard !deliveredIDs.contains(message.id) else { return }
        deliveredIDs.insert(message.id)
        if deliveredIDs.count > 500 {
            deliveredIDs.removeAll()
            deliveredIDs.insert(message.id)
        }

        guard isAppBundle else { return }

        let content = UNMutableNotificationContent()
        content.title = chatName
        content.body = preview(for: message)
        content.sound = .default
        content.threadIdentifier = message.chatID

        let request = UNNotificationRequest(
            identifier: message.id,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func preview(for msg: Message) -> String {
        switch msg.kind {
        case .text:     return msg.text.isEmpty ? "(empty message)" : msg.text
        case .image:    return msg.text.isEmpty ? "[image]" : "[image] \(msg.text)"
        case .video:    return msg.text.isEmpty ? "[video]" : "[video] \(msg.text)"
        case .audio:    return "[voice message]"
        case .document: return msg.fileName.isEmpty ? "[document]" : "[document] \(msg.fileName)"
        case .poll:     return msg.text.isEmpty ? "[poll]" : "[poll] \(msg.text)"
        case .sticker:  return "Sticker"
        case .unknown:  return "[unsupported message]"
        }
    }
}
