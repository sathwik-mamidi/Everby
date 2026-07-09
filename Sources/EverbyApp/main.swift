import AppKit
import EverbyCore
import CoreGraphics
import Foundation
@preconcurrency import UserNotifications

private let everbyNotificationCategoryIdentifier = "EVERBY_MESSAGE"
private let everbyReplyActionIdentifier = "EVERBY_REPLY"
private let everbySnoozeActionIdentifier = "EVERBY_SNOOZE"
private let everbySnoozeInterval: TimeInterval = 60 * 60

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let brain = EverbyBrain()
    private var store: EverbyStore!
    private var schedulerTimer: Timer?
    private var chatWindow: ChatWindowController?
    private var preferencesWindow: PreferencesWindowController?
    private var memoryWindow: MemoryWindowController?
    private var inFlightNotificationKeys = Set<String>()
    private var failedNotificationKeys = Set<String>()
    private var inFlightReminderIds = Set<UUID>()
    private var failedReminderIds = Set<UUID>()
    private var deferredRegularCheckInUntil: Date?
    private var observedScreenIsAwake = true
    private var observedSessionIsActive = true
    private var notificationsAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            store = try EverbyStore()
            try migrateAPIKeyToKeychainIfNeeded()
            try migrateRecommendedModelsIfNeeded()
        } catch {
            NSAlert.showCritical(message: "Everby could not start", detail: error.localizedDescription)
            NSApp.terminate(nil)
            return
        }

        EverbyAppearance.apply(store.settings().appearanceMode)
        // The bundled .icns already keeps the logo inside Apple's dock margins.
        // Overriding it with the full-bleed logo makes the dock icon oversized,
        // so only set an icon for bare `swift run` builds that have no bundle icon.
        if Bundle.main.bundleURL.pathExtension != "app" {
            NSApp.applicationIconImage = EverbyBrand.dockIconImage()
        }
        UnreadTracker.seedIfNeeded(store: store)
        configureNotifications()
        configureMainMenu()
        observeWakeNotifications()
        startScheduler()
        openCheckIn(type: .adhoc)
    }

    /// Moves any API key found in the JSON state file or the build-time seed into the
    /// macOS Keychain, then clears the plain-text copy from the JSON file.
    private func migrateAPIKeyToKeychainIfNeeded() throws {
        var settings = store.settings()
        let legacyKey = settings.geminiApiKey.trimmedAndCollapsedWhitespace()

        if KeychainStore.loadAPIKey() == nil {
            let candidate = legacyKey.isEmpty ? LocalSecrets.bundledOpenRouterAPIKey : legacyKey
            if !candidate.isEmpty {
                if KeychainStore.saveAPIKey(candidate) {
                    AppLog.write("api key migrated to keychain")
                } else {
                    AppLog.write("api key keychain migration failed; keeping legacy storage")
                    return
                }
            }
        }

        if !legacyKey.isEmpty, KeychainStore.loadAPIKey() != nil {
            settings.geminiApiKey = ""
            try store.updateSettings(settings)
            AppLog.write("plain-text api key cleared from everby.json")
        }
    }

    /// Carries forward only the exact model pair that shipped as the former
    /// defaults, so explicitly chosen model settings are never overwritten.
    private func migrateRecommendedModelsIfNeeded() throws {
        var settings = store.settings()
        if settings.migrateRecommendedModelsIfNeeded() {
            try store.updateSettings(settings)
            AppLog.write("migrated default OpenRouter models")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        schedulerTimer?.invalidate()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Switching back to Everby with the chat on screen means the user is
        // reading it, so clear the unread Dock badge. Covers the case where the
        // window was already key and windowDidBecomeKey did not fire again.
        chatWindow?.markChatReadOnForeground()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openCheckIn(type: .adhoc)
        return true
    }

    private func configureMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "Everby")
        appMenuItem.submenu = appMenu
        appMenu.addItem(menuItem("Show Everby", action: #selector(startAdhocCheckIn), key: "n"))
        appMenu.addItem(menuItem("Memory...", action: #selector(openMemory), key: "m"))
        appMenu.addItem(menuItem("Preferences...", action: #selector(openPreferences), key: ","))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(menuItem("Send Test Notification", action: #selector(sendTestNotification), key: "t"))
        appMenu.addItem(menuItem("Test Reminder In 1 Minute", action: #selector(testReminderInOneMinute), key: ""))
        appMenu.addItem(menuItem("Open Notification Settings", action: #selector(openNotificationSettings), key: ""))
        appMenu.addItem(menuItem("Install Start-at-Login Item", action: #selector(installLoginItem), key: ""))
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(menuItem("Quit Everby", action: #selector(quit), key: "q"))

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenuItem.submenu = editMenu
        editMenu.addItem(responderMenuItem("Undo", action: Selector(("undo:")), key: "z"))
        editMenu.addItem(responderMenuItem("Redo", action: Selector(("redo:")), key: "Z"))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(responderMenuItem("Cut", action: #selector(NSText.cut(_:)), key: "x"))
        editMenu.addItem(responderMenuItem("Copy", action: #selector(NSText.copy(_:)), key: "c"))
        editMenu.addItem(responderMenuItem("Paste", action: #selector(NSText.paste(_:)), key: "v"))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(responderMenuItem("Select All", action: #selector(NSText.selectAll(_:)), key: "a"))

        let conversationMenuItem = NSMenuItem()
        mainMenu.addItem(conversationMenuItem)
        let conversationMenu = NSMenu(title: "Conversation")
        conversationMenuItem.submenu = conversationMenu
        conversationMenu.addItem(menuItem("Morning Intent", action: #selector(startMorningCheckIn), key: "1"))
        conversationMenu.addItem(menuItem("Midday Pulse", action: #selector(startMiddayCheckIn), key: "2"))
        conversationMenu.addItem(menuItem("Evening Reflection", action: #selector(startEveningCheckIn), key: "3"))

        NSApp.mainMenu = mainMenu
    }

    private func menuItem(_ title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func responderMenuItem(_ title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = nil
        return item
    }

    private func configureNotifications() {
        guard notificationsAvailable else {
            NSLog("Skipping notification setup because Everby is not running from an app bundle.")
            return
        }

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([Self.replyNotificationCategory()])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                NSLog("Notification authorization failed: \(error.localizedDescription)")
            }
            if !granted {
                NSLog("Notification authorization was not granted.")
            }
        }
    }

    private func observeWakeNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(systemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(screensDidWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(screensDidSleep),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(sessionDidBecomeActive),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(sessionDidResignActive),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
    }

    private func startScheduler() {
        schedulerTimer?.invalidate()
        schedulerTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.schedulerTick()
            }
        }
        Task { @MainActor in
            await schedulerTick()
        }
    }

    private func schedulerTick(now: Date = Date()) async {
        let userIsActive = recordUserActivityIfAvailable(now: now)

        for reminder in store.pendingReminders(now: now) {
            guard !failedReminderIds.contains(reminder.id),
                  !inFlightReminderIds.contains(reminder.id) else {
                continue
            }
            await fireReminderNotification(reminder)
        }

        await fireRegularCheckInIfDue(now: now, userIsActive: userIsActive)
    }

    private func fireRegularCheckInIfDue(now: Date, userIsActive: Bool) async {
        guard userIsActive else {
            return
        }

        let settings = store.settings()
        let intervalMinutes = max(15, settings.regularCheckInIntervalMinutes)
        let limit = max(1, settings.regularCheckInLimit)

        if let deferredRegularCheckInUntil,
           now < deferredRegularCheckInUntil {
            return
        }

        guard let due = RegularCheckInScheduler.dueCheckIn(
            now: now,
            state: store.snapshot(),
            settings: settings
        ) else {
            return
        }

        let key = due.key
        guard !inFlightNotificationKeys.contains(key) else {
            return
        }
        AppLog.write("regular check-in due count=\(due.countToday) interval=\(intervalMinutes)m limit=\(limit)")
        await fireNotification(
            type: .regular,
            key: key,
            purpose: "Regular activity-based check-in. Keep it short and useful."
        )
    }

    private func recordUserActivityIfAvailable(now: Date) -> Bool {
        guard userSessionIsAvailableForCheckIns() else {
            return false
        }

        do {
            _ = try store.recordUserActivity(at: now)
        } catch {
            AppLog.write("failed to record user activity: \(error.localizedDescription)")
        }
        return true
    }

    private func userSessionIsAvailableForCheckIns() -> Bool {
        guard observedScreenIsAwake,
              observedSessionIsActive else {
            return false
        }

        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            if session["CGSSessionScreenIsLocked"] as? Bool == true {
                return false
            }
            if session["kCGSessionOnConsoleKey"] as? Bool == false {
                return false
            }
            if session["kCGSessionLoginDoneKey"] as? Bool == false {
                return false
            }
        }

        if CGDisplayIsActive(CGMainDisplayID()) == 0 {
            return false
        }

        return true
    }

    private func notificationKey(for type: CheckInType, date: Date = Date()) -> String {
        let day = Calendar.current.startOfDay(for: date).timeIntervalSince1970
        return "\(type.rawValue)-\(Int(day))"
    }

    private func fireNotification(type: CheckInType, key: String? = nil, purpose: String? = nil) async {
        let key = key ?? notificationKey(for: type)
        guard !inFlightNotificationKeys.contains(key),
              !failedNotificationKeys.contains(key) else {
            return
        }
        inFlightNotificationKeys.insert(key)
        defer { inFlightNotificationKeys.remove(key) }

        let body: String
        do {
            body = try await generateNotificationBody(type: type, purpose: purpose)
            if type == .regular {
                deferredRegularCheckInUntil = nil
            }
        } catch {
            if type == .regular {
                deferredRegularCheckInUntil = Date().addingTimeInterval(60)
                AppLog.write("regular check-in deferred; OpenRouter unavailable: \(error.localizedDescription)")
                return
            }
            body = fallbackNotificationBody(type: type, purpose: purpose)
            AppLog.write("notification generation failed type=\(type.rawValue); using local fallback: \(error.localizedDescription)")
        }

        if type == .regular,
           !userSessionIsAvailableForCheckIns() {
            AppLog.write("regular check-in skipped because the Mac became inactive before delivery")
            return
        }

        let log: NotificationLog
        do {
            log = try store.recordNotification(type: type)
        } catch {
            NSLog("Failed to record notification: \(error.localizedDescription)")
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Everby"
        content.body = NotificationText.bannerBody(from: body)
        content.categoryIdentifier = everbyNotificationCategoryIdentifier
        content.sound = .default
        content.userInfo = [
            "type": type.rawValue,
            "notificationId": log.id.uuidString,
            "prompt": body
        ]

        let request = UNNotificationRequest(identifier: log.id.uuidString, content: content, trigger: nil)
        appendNotificationToChat(body, type: type, notificationId: log.id)
        deliverNotification(request, fallbackTitle: content.title, fallbackBody: content.body)
    }

    private func fallbackNotificationBody(
        type: CheckInType,
        reminderMessage: String? = nil,
        purpose: String? = nil
    ) -> String {
        switch type {
        case .regular:
            return brain.openingPrompt(type: .regular, state: store.snapshot())
        case .morning, .midday, .evening, .wake, .adhoc:
            return brain.openingPrompt(type: type, state: store.snapshot())
        case .reminder:
            if let reminderMessage, !reminderMessage.trimmedAndCollapsedWhitespace().isEmpty {
                return "Reminder: \(reminderMessage.trimmedAndCollapsedWhitespace())"
            }
            return purpose?.trimmedAndCollapsedWhitespace().isEmpty == false
                ? purpose!.trimmedAndCollapsedWhitespace()
                : "Reminder. What needs attention now?"
        }
    }

    private func fireTestNotification() async {
        let body: String
        do {
            body = try await generateNotificationBody(
                type: .adhoc,
                purpose: "Write a test notification that lets the user verify notification replies. Ask them to reply from the notification."
            )
        } catch {
            AppLog.write("test notification generation failed: \(error.localizedDescription)")
            NSAlert.showCritical(message: "Could not generate test notification", detail: error.localizedDescription)
            return
        }

        let log: NotificationLog
        do {
            log = try store.recordNotification(type: .adhoc)
        } catch {
            NSLog("Failed to record test notification: \(error.localizedDescription)")
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Everby"
        content.body = NotificationText.bannerBody(from: body)
        content.categoryIdentifier = everbyNotificationCategoryIdentifier
        content.sound = .default
        content.userInfo = [
            "type": CheckInType.adhoc.rawValue,
            "notificationId": log.id.uuidString,
            "prompt": body
        ]

        let request = UNNotificationRequest(identifier: log.id.uuidString, content: content, trigger: nil)
        appendNotificationToChat(body, type: .adhoc, notificationId: log.id)
        deliverNotification(request, fallbackTitle: content.title, fallbackBody: content.body)
    }

    private func fireReminderNotification(_ reminder: Reminder) async {
        guard !inFlightReminderIds.contains(reminder.id) else {
            return
        }
        inFlightReminderIds.insert(reminder.id)
        defer { inFlightReminderIds.remove(reminder.id) }

        AppLog.write("fire reminder id=\(reminder.id.uuidString)")
        let body: String
        do {
            body = try await generateNotificationBody(
                type: .reminder,
                reminderMessage: reminder.message,
                purpose: reminder.originalRequest.isEmpty ? nil : reminder.originalRequest
            )
        } catch {
            body = fallbackNotificationBody(
                type: .reminder,
                reminderMessage: reminder.message,
                purpose: reminder.originalRequest.isEmpty ? nil : reminder.originalRequest
            )
            AppLog.write("reminder notification generation failed id=\(reminder.id.uuidString); using local fallback: \(error.localizedDescription)")
        }

        let log: NotificationLog
        do {
            log = try store.recordNotification(type: .reminder)
        } catch {
            NSLog("Failed to record reminder notification: \(error.localizedDescription)")
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Everby"
        content.body = NotificationText.bannerBody(from: body)
        content.categoryIdentifier = everbyNotificationCategoryIdentifier
        content.sound = .default
        content.userInfo = [
            "type": CheckInType.reminder.rawValue,
            "notificationId": log.id.uuidString,
            "reminderId": reminder.id.uuidString,
            "prompt": body
        ]

        let request = UNNotificationRequest(identifier: reminder.id.uuidString, content: content, trigger: nil)
        appendNotificationToChat(body, type: .reminder, notificationId: log.id)
        deliverNotification(request, fallbackTitle: content.title, fallbackBody: content.body)

        do {
            try store.markReminderDelivered(id: reminder.id)
        } catch {
            NSLog("Failed to mark reminder delivered: \(error.localizedDescription)")
        }
    }

    /// Deliver an assistant reply that was produced while the user was not looking
    /// at the chat. The reply is already in the transcript, so this only records
    /// the notification and delivers the banner — it does not re-append the text.
    private func deliverAssistantReplyNotification(_ text: String) {
        let body = text.trimmedAndCollapsedWhitespace()
        guard !body.isEmpty else { return }

        let log: NotificationLog
        do {
            log = try store.recordNotification(type: .adhoc)
        } catch {
            NSLog("Failed to record reply notification: \(error.localizedDescription)")
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Everby"
        content.body = NotificationText.bannerBody(from: body)
        content.categoryIdentifier = everbyNotificationCategoryIdentifier
        content.sound = .default
        content.userInfo = [
            "type": CheckInType.adhoc.rawValue,
            "notificationId": log.id.uuidString,
            "prompt": body,
            "promptAlreadyInChat": true
        ]

        let request = UNNotificationRequest(identifier: log.id.uuidString, content: content, trigger: nil)
        deliverNotification(request, fallbackTitle: content.title, fallbackBody: content.body)
    }

    private func generateNotificationBody(
        type: CheckInType,
        reminderMessage: String? = nil,
        purpose: String? = nil
    ) async throws -> String {
        let settings = store.settings()
        guard settings.useGemini else {
            throw OpenRouterServiceError.missingAPIKey
        }
        let apiKey = effectiveAPIKey(settings)
        guard !apiKey.isEmpty else {
            throw OpenRouterServiceError.missingAPIKey
        }

        let service = OpenRouterCheckInService(
            apiKey: apiKey,
            model: settings.geminiModel,
            fallbackModel: settings.openRouterFallbackModel,
            providerSlug: settings.openRouterProviderSlug,
            allowProviderFallbacks: settings.openRouterAllowProviderFallbacks,
            state: store.snapshot(),
            originalRequest: purpose ?? reminderMessage ?? type.rawValue
        )
        let text = try await service.notificationMessage(
            type: type,
            reminderMessage: reminderMessage,
            purpose: purpose
        )
        guard !text.isEmpty else {
            throw OpenRouterServiceError.invalidResponse
        }
        return text
    }

    private func effectiveAPIKey(_ settings: EverbySettings) -> String {
        if let keychainKey = KeychainStore.loadAPIKey() {
            return keychainKey
        }
        let stored = settings.geminiApiKey.trimmedAndCollapsedWhitespace()
        return stored.isEmpty ? LocalSecrets.bundledOpenRouterAPIKey : stored
    }

    private func appendNotificationToChat(_ body: String, type: CheckInType, notificationId: UUID) {
        let text = body.trimmedAndCollapsedWhitespace()
        guard !text.isEmpty else {
            return
        }

        do {
            // One open question at a time: a new proactive check-in replaces an
            // unanswered one instead of stacking another question in the chat.
            if type.isProactive,
               let pending = store.pendingProactiveCheckInMessage() {
                if let previousNotificationId = pending.sourceNotificationId {
                    try store.markNotificationSuperseded(id: previousNotificationId)
                }
                try store.removeChatMessage(id: pending.id)
                ProactiveNotificationCleanup.run()
                AppLog.write("replaced unanswered \(pending.checkInType?.rawValue ?? "check-in") prompt with new \(type.rawValue) check-in")
            }
            try store.appendChatMessage(
                role: .assistant,
                text: text,
                checkInType: type,
                sourceNotificationId: notificationId
            )
            chatWindow?.reloadAfterExternalChange()
            // If the user is already looking at the chat, count it as read so the
            // badge does not get stuck on; otherwise surface the unread badge.
            if let chatWindow {
                chatWindow.reflectAppendedAssistantMessage()
            } else {
                UnreadTracker.updateBadge(store: store)
            }
        } catch {
            AppLog.write("failed to append notification to chat: \(error.localizedDescription)")
        }
    }

    private func deliverNotification(
        _ request: UNNotificationRequest,
        fallbackTitle: String,
        fallbackBody: String
    ) {
        guard notificationsAvailable else {
            showNotificationFallback(
                title: fallbackTitle,
                body: "Native notifications are only available when Everby is launched from Everby.app.\n\n\(fallbackBody)"
            )
            return
        }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus

            if status == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                    if let error {
                        NSLog("Notification authorization failed: \(error.localizedDescription)")
                    }
                    if granted {
                        center.add(request) { error in
                            Task { @MainActor in
                                guard let self else { return }
                                if let error {
                                    self.showNotificationFallback(
                                        title: fallbackTitle,
                                        body: "Native notification failed: \(error.localizedDescription)\n\n\(fallbackBody)"
                                    )
                                }
                            }
                        }
                    } else {
                        Task { @MainActor in
                            guard let self else { return }
                            self.showNotificationFallback(
                                title: fallbackTitle,
                                body: "Notifications are not allowed. \(fallbackBody)"
                            )
                        }
                    }
                }
                return
            }

            guard status == .authorized || status == .provisional else {
                Task { @MainActor in
                    self?.showNotificationFallback(
                        title: fallbackTitle,
                        body: "Notifications are disabled for Everby. \(fallbackBody)\n\nOpen System Settings > Notifications and allow Everby."
                    )
                    self?.openNotificationSettings()
                }
                return
            }

            center.add(request) { error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error {
                        NSLog("Failed to fire notification: \(error.localizedDescription)")
                        self.showNotificationFallback(
                            title: fallbackTitle,
                            body: "Native notification failed: \(error.localizedDescription)\n\n\(fallbackBody)"
                        )
                    }
                }
            }
        }
    }

    private func showNotificationFallback(title: String, body: String) {
        NSAlert.showInfo(message: title, detail: body)
    }

    private static func replyNotificationCategory() -> UNNotificationCategory {
        let replyAction = UNTextInputNotificationAction(
            identifier: everbyReplyActionIdentifier,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Reply to Everby"
        )

        let snoozeAction = UNNotificationAction(
            identifier: everbySnoozeActionIdentifier,
            title: "Remind me in 1 hour",
            options: []
        )

        return UNNotificationCategory(
            identifier: everbyNotificationCategoryIdentifier,
            actions: [replyAction, snoozeAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
    }

    /// Re-delivers the same notification an hour later. The chat message stays in
    /// place; only the Notification Center prompt comes back, with the same
    /// actions, so the user can snooze again or reply when they are free.
    private nonisolated func snoozeNotification(_ response: UNNotificationResponse) {
        let original = response.notification.request
        let content = (original.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: everbySnoozeInterval, repeats: false)
        let request = UNNotificationRequest(identifier: original.identifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("Failed to snooze notification: \(error.localizedDescription)")
            }
        }
        AppLog.write("notification snoozed for 1 hour id=\(original.identifier)")
    }

    @objc private func systemDidWake() {
        observedScreenIsAwake = true
        observedSessionIsActive = true
        AppLog.write("system wake: checking regular cadence")
        Task { @MainActor in
            await schedulerTick(now: Date())
        }
    }

    @objc private func systemWillSleep() {
        observedScreenIsAwake = false
        observedSessionIsActive = false
        AppLog.write("system sleep: pausing regular cadence")
    }

    @objc private func screensDidWake() {
        observedScreenIsAwake = true
        AppLog.write("screens wake: checking regular cadence")
        Task { @MainActor in
            await schedulerTick(now: Date())
        }
    }

    @objc private func screensDidSleep() {
        observedScreenIsAwake = false
        AppLog.write("screens sleep: pausing regular cadence")
    }

    @objc private func sessionDidBecomeActive() {
        observedSessionIsActive = true
        AppLog.write("session active: checking regular cadence")
        Task { @MainActor in
            await schedulerTick(now: Date())
        }
    }

    @objc private func sessionDidResignActive() {
        observedSessionIsActive = false
        AppLog.write("session inactive: pausing regular cadence")
    }

    @objc private func startMorningCheckIn() {
        AppLog.write("menu: Morning Intent")
        openCheckIn(type: .morning)
    }

    @objc private func startMiddayCheckIn() {
        AppLog.write("menu: Midday Pulse")
        openCheckIn(type: .midday)
    }

    @objc private func startEveningCheckIn() {
        AppLog.write("menu: Evening Reflection")
        openCheckIn(type: .evening)
    }

    @objc private func startAdhocCheckIn() {
        AppLog.write("menu: Start Check-In")
        openCheckIn(type: .adhoc)
    }

    @objc private func sendTestNotification() {
        AppLog.write("menu: Send Test Notification")
        Task { @MainActor in
            await fireTestNotification()
        }
    }

    @objc private func testReminderInOneMinute() {
        AppLog.write("menu: Test Reminder In 1 Minute")
        do {
            _ = try store.addReminder(
                message: "Everby notification timing test",
                scheduledAt: Date().addingTimeInterval(60),
                originalRequest: "Generate a test reminder notification so the user can verify one-minute reminder delivery."
            )
            NSAlert.showInfo(
                message: "Test reminder scheduled",
                detail: "Everby will notify you in about one minute while the app is running."
            )
        } catch {
            NSAlert.showCritical(message: "Could not schedule test reminder", detail: error.localizedDescription)
        }
    }

    private func openCheckIn(type: CheckInType, notificationId: UUID? = nil, promptOverride: String? = nil) {
        AppLog.write("openCheckIn begin type=\(type.rawValue)")
        let controller = conversationController()
        let prompt = notificationPromptAlreadyInChat(promptOverride) ? nil : promptOverride
        controller.startCheckIn(type: type, notificationId: notificationId, promptOverride: prompt)
        AppLog.write("openCheckIn end type=\(type.rawValue)")
    }

    private func notificationPromptAlreadyInChat(_ prompt: String?) -> Bool {
        guard let text = prompt?.trimmedAndCollapsedWhitespace(), !text.isEmpty else {
            return false
        }
        return store.recentChatMessages(limit: 20).contains { message in
            message.role == .assistant && message.text == text
        }
    }

    private func conversationController() -> ChatWindowController {
        if let chatWindow {
            return chatWindow
        }

        let controller = ChatWindowController(store: store, brain: brain)
        controller.onClose = { [weak self] in
            self?.chatWindow = nil
        }
        controller.onAssistantReplyWhileAway = { [weak self] reply in
            self?.deliverAssistantReplyNotification(reply)
        }
        chatWindow = controller
        return controller
    }

    private func handleNotificationReply(
        text: String,
        type: CheckInType,
        notificationId: UUID?,
        promptText: String?
    ) async {
        AppLog.write("notification reply type=\(type.rawValue)")
        let controller = conversationController()
        await controller.processExternalUserMessage(
            text,
            type: type,
            notificationId: notificationId,
            promptText: promptText
        )
    }

    @objc private func openPreferences() {
        let controller = PreferencesWindowController(store: store)
        preferencesWindow = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openMemory() {
        let controller = MemoryWindowController(store: store)
        memoryWindow = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openNotificationSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.notifications",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        ]

        for value in urls {
            guard let url = URL(string: value) else { continue }
            if NSWorkspace.shared.open(url) {
                return
            }
        }

        NSAlert.showInfo(
            message: "Open Notification Settings",
            detail: "Open System Settings > Notifications, find Everby, and allow notifications."
        )
    }

    @objc private func installLoginItem() {
        do {
            try LaunchAgentInstaller.installCurrentExecutable()
            NSAlert.showInfo(
                message: "Login item installed",
                detail: "Everby will start automatically the next time you log in."
            )
        } catch {
            NSAlert.showCritical(message: "Could not install login item", detail: error.localizedDescription)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }

        let userInfo = response.notification.request.content.userInfo
        guard let typeRaw = userInfo["type"] as? String,
              let type = CheckInType(rawValue: typeRaw)
        else {
            return
        }

        let notificationId = (userInfo["notificationId"] as? String).flatMap(UUID.init(uuidString:))
        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            Task { @MainActor [weak self] in
                if let notificationId {
                    try? self?.store.markNotificationDismissed(id: notificationId)
                }
            }
            return
        }

        if response.actionIdentifier == everbySnoozeActionIdentifier {
            snoozeNotification(response)
            return
        }

        let promptText: String?
        if userInfo["promptAlreadyInChat"] as? Bool == true {
            promptText = nil
        } else {
            promptText = (userInfo["prompt"] as? String) ?? response.notification.request.content.body
        }

        if response.actionIdentifier == everbyReplyActionIdentifier,
           let textResponse = response as? UNTextInputNotificationResponse {
            let replyText = textResponse.userText.trimmedAndCollapsedWhitespace()
            guard !replyText.isEmpty else {
                return
            }

            Task { @MainActor [weak self] in
                await self?.handleNotificationReply(
                    text: replyText,
                    type: type,
                    notificationId: notificationId,
                    promptText: promptText
                )
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.openCheckIn(type: type, notificationId: notificationId, promptOverride: promptText)
        }
    }
}
