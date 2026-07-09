import EverbyCore
import Foundation
@preconcurrency import UserNotifications

/// Removes proactive Everby check-in notifications from Notification Center,
/// both delivered ones and pending snoozed ("Remind me in 1 hour") ones, so an
/// answered or replaced check-in cannot resurface later.
enum ProactiveNotificationCleanup {
    static func run() {
        // UNUserNotificationCenter is unavailable when running outside an .app bundle.
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return
        }
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let identifiers = delivered
                .filter { isProactive($0.request) }
                .map(\.request.identifier)
            if !identifiers.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: identifiers)
            }
        }
        center.getPendingNotificationRequests { pending in
            let identifiers = pending
                .filter { isProactive($0) }
                .map(\.identifier)
            if !identifiers.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: identifiers)
            }
        }
    }

    private static func isProactive(_ request: UNNotificationRequest) -> Bool {
        guard let raw = request.content.userInfo["type"] as? String,
              let type = CheckInType(rawValue: raw) else {
            return false
        }
        return type.isProactive
    }
}
