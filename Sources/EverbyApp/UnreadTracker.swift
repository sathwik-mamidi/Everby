import AppKit
import EverbyCore
import Foundation
import UserNotifications

/// Tracks which assistant messages the user has seen and mirrors the unread count
/// onto the Dock icon badge, like a messaging app.
@MainActor
enum UnreadTracker {
    private static let lastReadKey = "Everby.lastReadAssistantMessageAt"

    /// `UNUserNotificationCenter.current()` raises when the process is not running
    /// from an app bundle (for example under `swift run`), so only touch it there.
    private static var notificationCenterAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    static func seedIfNeeded(store: EverbyStore) {
        guard UserDefaults.standard.object(forKey: lastReadKey) == nil else {
            updateBadge(store: store)
            return
        }
        markRead(store: store)
    }

    static func markRead(store: EverbyStore) {
        let newest = store.recentChatMessages(limit: 500)
            .filter { $0.role == .assistant }
            .map(\.createdAt)
            .max() ?? Date()
        UserDefaults.standard.set(newest.timeIntervalSince1970, forKey: lastReadKey)
        // Reading the chat also clears any check-in banners still sitting in
        // Notification Center, so a lingering delivered notification can't keep
        // the Dock badge alive after the count drops to zero.
        if notificationCenterAvailable {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }
        updateBadge(store: store)
    }

    static func unreadCount(store: EverbyStore) -> Int {
        let lastRead = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: lastReadKey))
        return store.recentChatMessages(limit: 500)
            .filter { $0.role == .assistant && $0.createdAt > lastRead }
            .count
    }

    static func updateBadge(store: EverbyStore) {
        let count = unreadCount(store: store)

        // Primary path on macOS 14+: drive the Dock badge through the
        // notification center. For a UserNotifications-based app this is the
        // mechanism the system actually honors (gated by the per-app "Badges"
        // permission), and it is not clobbered when a notification is delivered.
        if notificationCenterAvailable {
            UNUserNotificationCenter.current().setBadgeCount(count) { error in
                if let error {
                    AppLog.write("setBadgeCount(\(count)) failed: \(error.localizedDescription)")
                }
            }
        }

        // Belt-and-suspenders: also set the AppKit dock tile directly and force a
        // redraw, in case setBadgeCount is unavailable or the tile lags while the
        // app is in the background.
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        NSApp.dockTile.display()

        AppLog.write("updateBadge count=\(count)")
    }
}
