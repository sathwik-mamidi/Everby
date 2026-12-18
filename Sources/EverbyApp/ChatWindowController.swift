import AppKit
import EverbyCore
import Foundation

@MainActor
final class ChatWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate {
    var onClose: (() -> Void)?
    /// Called when the assistant produces a reply while the user is not looking
    /// at the chat, so the app delegate can deliver it as a notification.
    var onAssistantReplyWhileAway: ((String) -> Void)?

    /// True when the user is currently looking at the chat (its window is key).
    /// Key status implies the app is active, so this is a reliable "is viewing"
    /// signal without the NSApp.isActive race.
    var isUserViewingChat: Bool {
        window?.isKeyWindow == true
    }

    /// Reflect a freshly appended assistant message: if the user is viewing the
    /// chat, mark it read (no badge); otherwise show the unread Dock badge.
    func reflectAppendedAssistantMessage() {
        if isUserViewingChat {
            UnreadTracker.markRead(store: store)
        } else {
            UnreadTracker.updateBadge(store: store)
        }
    }

    private let store: EverbyStore
    private let brain: EverbyBrain
    private let messagesScrollView = NSScrollView()
    private let messageStack = FlippedStackView()
    private let inputTextView = MessageInputTextView()
    private let inputPlaceholderLabel = NSTextField(labelWithString: "What's on your mind…")
    private let sendButton = CircleSendButton()
    private let micButton = MicCircleButton()
    private let typingLabel = NSTextField(labelWithString: "")
    private let composerArea = NSView()
    private let settingsButton = SettingsCircleButton()
    private var transcriber: SpeechTranscriber?
    private var dictationBaseText = ""
    /// Set when a message is sent mid-dictation so the recognizer's late final
    /// result cannot refill the composer with text that was just sent.
    private var ignoreDictationResults = false
    private var isProcessingMessage = false
    private var currentType: CheckInType = .adhoc
    private var currentNotificationId: UUID?
    private static let frameAutosaveNameValue = "EverbyChatWindow"

    init(store: EverbyStore, brain: EverbyBrain) {
        AppLog.write("ChatWindowController init begin")
        self.store = store
        self.brain = brain

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Everby"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 380, height: 560)
        window.isReleasedWhenClosed = false
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        super.init(window: window)
        window.delegate = self
        seedLastReadAssistantMessageIfNeeded()
        buildContent()
        reloadTranscript()
        if !window.setFrameUsingName(Self.frameAutosaveNameValue) {
            // First launch: keep the tall default on big displays but fit
            // smaller laptop screens instead of spanning top to bottom.
            if let visibleFrame = (NSScreen.main ?? window.screen)?.visibleFrame {
                let height = min(window.frame.height, visibleFrame.height - 40)
                window.setContentSize(NSSize(width: window.frame.width, height: height))
            }
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveNameValue)
        AppLog.write("ChatWindowController init end")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Opening or focusing the window means the user is genuinely looking at
        // the thread, so clear the Dock badge the way a messaging app clears
        // unread when you open the conversation. This fires only for a real
        // foreground focus, not for a window sitting in the background, so it
        // won't wipe the badge before the user has actually seen the message.
        markChatRead()
    }

    func windowDidResize(_ notification: Notification) {
        // Re-wrapping bubbles changes the content height on every resize tick;
        // keep the newest message in view instead of letting it drift upward.
        scrollTranscriptToBottom()
    }

    func startCheckIn(type: CheckInType, notificationId: UUID? = nil, promptOverride: String? = nil) {
        AppLog.write("startCheckIn type=\(type.rawValue)")
        currentType = type
        currentNotificationId = notificationId
        revealWindow()

        Task { @MainActor in
            await appendOpeningMessage(type: type, promptOverride: promptOverride)
        }
    }

    func processExternalUserMessage(
        _ text: String,
        type: CheckInType,
        notificationId: UUID?,
        promptText: String?
    ) async {
        currentType = type
        currentNotificationId = notificationId

        do {
            try appendNotificationPromptIfNeeded(type: type, promptText: promptText)
        } catch {
            NSAlert.showCritical(message: "Could not save notification prompt", detail: error.localizedDescription)
        }

        if window?.isVisible == true {
            typingLabel.stringValue = "Everby is typing…"
        }
        await processUserMessage(text)
    }

    func reloadAfterExternalChange() {
        reloadTranscript()
    }

    private func buildContent() {
        guard let window else {
            return
        }

        let root = ColoredView(backgroundColor: .everbyContentBackground)
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root

        // ── Header ──
        let header = ColoredView(backgroundColor: .everbyHeaderBackground)
        header.translatesAutoresizingMaskIntoConstraints = false

        let headerDivider = ColoredView(backgroundColor: .everbyDivider)
        headerDivider.translatesAutoresizingMaskIntoConstraints = false

        let wordmark = NSTextField(labelWithString: "Everby")
        wordmark.translatesAutoresizingMaskIntoConstraints = false
        wordmark.font = Self.brandFont(size: 22)
        wordmark.textColor = .everbyWordmark
        wordmark.alignment = .center

        let tagDot = ColoredView(backgroundColor: .everbyAccentGreen)
        tagDot.translatesAutoresizingMaskIntoConstraints = false
        tagDot.wantsLayer = true
        tagDot.layer?.cornerRadius = 3

        let tagLabel = NSTextField(labelWithString: "Always by your side")
        tagLabel.translatesAutoresizingMaskIntoConstraints = false
        tagLabel.font = .systemFont(ofSize: 11, weight: .regular)
        tagLabel.textColor = .everbyTagline

        let tagRow = NSStackView(views: [tagDot, tagLabel])
        tagRow.translatesAutoresizingMaskIntoConstraints = false
        tagRow.orientation = .horizontal
        tagRow.alignment = .centerY
        tagRow.spacing = 6

        let brandStack = NSStackView(views: [wordmark, tagRow])
        brandStack.translatesAutoresizingMaskIntoConstraints = false
        brandStack.orientation = .vertical
        brandStack.alignment = .centerX
        brandStack.spacing = 5

        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.onClick = { [weak self] in
            self?.showSettingsMenu()
        }
        settingsButton.setAccessibilityLabel("Settings")

        // ── Messages ──
        messagesScrollView.translatesAutoresizingMaskIntoConstraints = false
        messagesScrollView.hasVerticalScroller = true
        messagesScrollView.autohidesScrollers = true
        messagesScrollView.hasHorizontalScroller = false
        messagesScrollView.borderType = .noBorder
        messagesScrollView.drawsBackground = false
        messagesScrollView.scrollerStyle = .overlay

        messageStack.translatesAutoresizingMaskIntoConstraints = false
        messageStack.orientation = .vertical
        messageStack.alignment = .width
        messageStack.distribution = .fill
        messageStack.spacing = 4
        messageStack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 12, right: 18)
        messagesScrollView.documentView = messageStack

        // ── Composer ──
        composerArea.translatesAutoresizingMaskIntoConstraints = false

        let composerPill = RoundedContainerView(
            backgroundColor: .everbyInputBackground,
            borderColor: .everbyDivider,
            cornerRadius: 26
        )
        composerPill.translatesAutoresizingMaskIntoConstraints = false

        let inputScroll = NSScrollView()
        inputScroll.translatesAutoresizingMaskIntoConstraints = false
        inputScroll.hasVerticalScroller = true
        inputScroll.autohidesScrollers = true
        inputScroll.hasHorizontalScroller = false
        inputScroll.borderType = .noBorder
        inputScroll.drawsBackground = false
        inputTextView.delegate = self
        inputTextView.onSubmit = { [weak self] in
            Task { @MainActor in
                self?.sendMessage()
            }
        }
        inputTextView.onFocus = { [weak self] in
            self?.markChatRead()
        }
        inputTextView.isEditable = true
        inputTextView.isSelectable = true
        inputTextView.allowsUndo = true
        inputTextView.font = .systemFont(ofSize: 14)
        inputTextView.textColor = .everbyPrimaryText
        inputTextView.drawsBackground = false
        inputTextView.textContainerInset = NSSize(width: 4, height: 14)
        inputTextView.isAutomaticQuoteSubstitutionEnabled = false
        inputTextView.isAutomaticDashSubstitutionEnabled = false
        inputTextView.setAccessibilityLabel("Everby message input")
        inputTextView.setAccessibilityRole(.textArea)
        configureTextViewWrapping(inputTextView)
        inputScroll.documentView = inputTextView

        inputPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        inputPlaceholderLabel.font = .systemFont(ofSize: 14)
        inputPlaceholderLabel.textColor = .everbyPlaceholderText
        inputPlaceholderLabel.isSelectable = false

        typingLabel.translatesAutoresizingMaskIntoConstraints = false
        typingLabel.font = .systemFont(ofSize: 11, weight: .medium)
        typingLabel.textColor = .everbySecondaryText

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.target = self
        sendButton.action = #selector(sendMessage)
        sendButton.isEnabled = false
        sendButton.setAccessibilityLabel("Send")

        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.target = self
        micButton.action = #selector(toggleDictation)
        micButton.setAccessibilityLabel("Dictate")

        root.addSubview(header)
        root.addSubview(headerDivider)
        root.addSubview(messagesScrollView)
        root.addSubview(typingLabel)
        root.addSubview(composerArea)
        header.addSubview(brandStack)
        header.addSubview(settingsButton)
        composerArea.addSubview(composerPill)
        composerPill.addSubview(inputScroll)
        composerPill.addSubview(inputPlaceholderLabel)
        composerPill.addSubview(sendButton)
        composerPill.addSubview(micButton)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 88),

            headerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            headerDivider.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),

            brandStack.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            brandStack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -14),

            tagDot.widthAnchor.constraint(equalToConstant: 6),
            tagDot.heightAnchor.constraint(equalToConstant: 6),

            settingsButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -18),
            settingsButton.centerYAnchor.constraint(equalTo: brandStack.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 34),
            settingsButton.heightAnchor.constraint(equalToConstant: 34),

            messagesScrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            messagesScrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            messagesScrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            messagesScrollView.bottomAnchor.constraint(equalTo: typingLabel.topAnchor, constant: -2),

            messageStack.leadingAnchor.constraint(equalTo: messagesScrollView.contentView.leadingAnchor),
            messageStack.trailingAnchor.constraint(equalTo: messagesScrollView.contentView.trailingAnchor),
            messageStack.topAnchor.constraint(equalTo: messagesScrollView.contentView.topAnchor),
            messageStack.widthAnchor.constraint(equalTo: messagesScrollView.contentView.widthAnchor),

            typingLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            typingLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            typingLabel.bottomAnchor.constraint(equalTo: composerArea.topAnchor, constant: -2),
            typingLabel.heightAnchor.constraint(equalToConstant: 14),

            composerArea.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            composerArea.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            composerArea.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -22),
            composerArea.heightAnchor.constraint(equalToConstant: 54),

            composerPill.leadingAnchor.constraint(equalTo: composerArea.leadingAnchor),
            composerPill.trailingAnchor.constraint(equalTo: composerArea.trailingAnchor),
            composerPill.topAnchor.constraint(equalTo: composerArea.topAnchor),
            composerPill.bottomAnchor.constraint(equalTo: composerArea.bottomAnchor),

            sendButton.trailingAnchor.constraint(equalTo: composerPill.trailingAnchor, constant: -8),
            sendButton.centerYAnchor.constraint(equalTo: composerPill.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 38),
            sendButton.heightAnchor.constraint(equalToConstant: 38),

            micButton.leadingAnchor.constraint(equalTo: composerPill.leadingAnchor, constant: 8),
            micButton.centerYAnchor.constraint(equalTo: composerPill.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 38),
            micButton.heightAnchor.constraint(equalToConstant: 38),

            inputScroll.leadingAnchor.constraint(equalTo: micButton.trailingAnchor, constant: 8),
            inputScroll.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),
            inputScroll.topAnchor.constraint(equalTo: composerPill.topAnchor),
            inputScroll.bottomAnchor.constraint(equalTo: composerPill.bottomAnchor),

            inputPlaceholderLabel.leadingAnchor.constraint(equalTo: micButton.trailingAnchor, constant: 12),
            inputPlaceholderLabel.centerYAnchor.constraint(equalTo: composerPill.centerYAnchor)
        ])

        updatePlaceholderVisibility()
    }

    private func reloadTranscript() {
        clearTranscript()

        let messages = store.recentChatMessages(limit: 200)
        if messages.isEmpty {
            addRow(EmptyConversationView())
        } else {
            let calendar = Calendar.current
            var lastDay: Date?
            for message in messages {
                let day = calendar.startOfDay(for: message.createdAt)
                if lastDay != day {
                    addRow(DateSeparatorView(text: dateSeparatorText(for: message.createdAt)))
                    lastDay = day
                }
                addRow(MessageRowView(message: message))
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.scrollTranscriptToBottom()
        }
        // markChatRead() now guards on app-active + key-window itself, so this is
        // a no-op while reloadTranscript() runs for a background check-in and only
        // marks read when the user is actually viewing the window.
        markChatRead()
    }

    private func clearTranscript() {
        messageStack.arrangedSubviews.forEach { view in
            messageStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func addRow(_ row: NSView) {
        messageStack.addArrangedSubview(row)
        let horizontalInset = messageStack.edgeInsets.left + messageStack.edgeInsets.right
        let width = row.widthAnchor.constraint(equalTo: messageStack.widthAnchor, constant: -horizontalInset)
        width.priority = .required
        width.isActive = true
    }

    private func showSettingsMenu() {
        let menu = NSMenu()
        let current = store.settings().appearanceMode

        for mode in AppearanceMode.allCases {
            let item = NSMenuItem(
                title: mode.displayName,
                action: #selector(selectAppearanceMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == current) ? .on : .off
            menu.addItem(item)
        }

        let origin = NSPoint(x: 0, y: settingsButton.bounds.height + 6)
        menu.popUp(positioning: nil, at: origin, in: settingsButton)
    }

    @objc private func selectAppearanceMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = AppearanceMode(rawValue: raw) else {
            return
        }
        var settings = store.settings()
        guard settings.appearanceMode != mode else {
            return
        }
        settings.appearanceMode = mode
        do {
            try store.updateSettings(settings)
            EverbyAppearance.apply(mode)
            reloadTranscript()
        } catch {
            NSAlert.showCritical(message: "Could not update appearance", detail: error.localizedDescription)
        }
    }

    private func dateSeparatorText(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "Today"
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d"
        return formatter.string(from: date)
    }

    private func seedLastReadAssistantMessageIfNeeded() {
        UnreadTracker.seedIfNeeded(store: store)
    }

    private func markChatRead() {
        // Treat the chat as read only when this window is genuinely the key
        // window. Key status already implies the app is active (only the active
        // app has a key window), so checking isKeyWindow alone is both correct
        // and race-free — unlike also requiring NSApp.isActive, which can still
        // be false for a moment inside windowDidBecomeKey and would wrongly skip
        // the clear. Background first-responder churn (onFocus firing while
        // reloadTranscript() rebuilds views for a background check-in) is blocked
        // because the window is not key in the background.
        guard window?.isKeyWindow == true else { return }
        UnreadTracker.markRead(store: store)
    }

    /// Called when the app becomes active. If the chat window is on screen the
    /// user is looking at it, so clear unread even if windowDidBecomeKey did not
    /// fire (e.g. the window was already key when the app was reactivated).
    func markChatReadOnForeground() {
        guard let window, window.isVisible, !window.isMiniaturized else { return }
        UnreadTracker.markRead(store: store)
    }

    private func configureTextViewWrapping(_ textView: NSTextView) {
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.minSize = NSSize(width: 0, height: 52)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    private func revealWindow() {
        guard let window else {
            AppLog.write("revealWindow failed: missing window")
            NSAlert.showCritical(message: "Could not open Everby", detail: "The chat window was not available.")
            return
        }

        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(inputTextView)
        DispatchQueue.main.async { [weak self] in
            self?.markChatRead()
        }
        AppLog.write("window visible=\(window.isVisible) key=\(window.isKeyWindow) frame=\(window.frame)")
    }

    private func scrollTranscriptToBottom() {
        messageStack.layoutSubtreeIfNeeded()
        let clipView = messagesScrollView.contentView
        let y = max(0, messageStack.frame.height - clipView.bounds.height)
        clipView.scroll(to: NSPoint(x: 0, y: y))
        messagesScrollView.reflectScrolledClipView(clipView)
    }

    nonisolated func textDidChange(_ notification: Notification) {
        Task { @MainActor in
            updateSendButtonState()
            updatePlaceholderVisibility()
        }
    }

    private func updatePlaceholderVisibility() {
        inputPlaceholderLabel.isHidden = !inputTextView.string.isEmpty
    }

    private func appendOpeningMessage(type: CheckInType, promptOverride: String?) async {
        let cleanPromptOverride = cleanedPromptOverride(promptOverride)
        let shouldAppendOpening = cleanPromptOverride != nil || store.recentChatMessages(limit: 1).isEmpty
        guard shouldAppendOpening else {
            reloadTranscript()
            return
        }

        typingLabel.stringValue = "Everby is typing…"
        let settings = store.settings()
        let apiKey = effectiveAPIKey(settings)

        if settings.useGemini, !apiKey.isEmpty {
            do {
                let service = OpenRouterCheckInService(
                    apiKey: apiKey,
                    model: settings.geminiModel,
                    fallbackModel: settings.openRouterFallbackModel,
                    providerSlug: settings.openRouterProviderSlug,
                    allowProviderFallbacks: settings.openRouterAllowProviderFallbacks,
                    state: store.snapshot(),
                    originalRequest: cleanPromptOverride ?? type.rawValue
                )
                let generated = try await service.openingMessage(type: type, promptOverride: cleanPromptOverride)
                try appendAssistantMessageIfPresent(generated, type: type)
            } catch {
                AppLog.write("opening OpenRouter failed: \(error.localizedDescription)")
                NSAlert.showCritical(message: "OpenRouter failed", detail: error.localizedDescription)
            }
        } else {
            AppLog.write("opening skipped: OpenRouter is disabled or missing an API key")
            reloadTranscript()
        }
        typingLabel.stringValue = ""
    }

    private func appendAssistantMessageIfPresent(_ text: String, type: CheckInType) throws {
        let cleanText = text.trimmedAndCollapsedWhitespace()
        guard !cleanText.isEmpty else {
            reloadTranscript()
            return
        }
        try store.appendChatMessage(role: .assistant, text: cleanText, checkInType: type)
        reloadTranscript()
        reflectAppendedAssistantMessage()
    }

    private func cleanedPromptOverride(_ value: String?) -> String? {
        guard var text = value?.trimmedAndCollapsedWhitespace(), !text.isEmpty else {
            return nil
        }
        if text.lowercased().hasPrefix("reminder:") {
            text = String(text.dropFirst("reminder:".count)).trimmedAndCollapsedWhitespace()
        }
        return text.isEmpty ? nil : text
    }

    private func appendNotificationPromptIfNeeded(type: CheckInType, promptText: String?) throws {
        guard let cleanPrompt = cleanedPromptOverride(promptText) else {
            return
        }

        let assistantText = cleanPrompt
        if let lastMessage = store.recentChatMessages(limit: 1).first,
           lastMessage.role == .assistant,
           lastMessage.text == assistantText {
            return
        }

        try store.appendChatMessage(role: .assistant, text: assistantText, checkInType: type)
    }

    @objc private func toggleDictation() {
        let transcriber = ensureTranscriber()
        if transcriber.isRecording {
            transcriber.stop()
        } else {
            dictationBaseText = inputTextView.string
            ignoreDictationResults = false
            transcriber.start()
        }
    }

    private func ensureTranscriber() -> SpeechTranscriber {
        if let transcriber {
            return transcriber
        }

        let transcriber = SpeechTranscriber()
        transcriber.onRecordingChanged = { [weak self] isRecording in
            self?.micButton.isRecording = isRecording
        }
        transcriber.onTranscript = { [weak self] text, isFinal in
            self?.applyDictation(text, isFinal: isFinal)
        }
        transcriber.onError = { [weak self] message in
            self?.micButton.isRecording = false
            NSAlert.showInfo(message: "Dictation", detail: message)
        }
        self.transcriber = transcriber
        return transcriber
    }

    private func applyDictation(_ text: String, isFinal: Bool) {
        guard !ignoreDictationResults else {
            return
        }
        let base = dictationBaseText
        let needsSpace = !base.isEmpty && !base.hasSuffix(" ") && !base.hasSuffix("\n")
        inputTextView.string = base + (needsSpace ? " " : "") + text
        updatePlaceholderVisibility()
        updateSendButtonState()

        if isFinal {
            window?.makeFirstResponder(inputTextView)
            inputTextView.setSelectedRange(NSRange(location: (inputTextView.string as NSString).length, length: 0))
        }
    }

    @objc private func sendMessage() {
        guard !isProcessingMessage else {
            return
        }

        transcriber?.stop()
        let text = inputTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.trimmedAndCollapsedWhitespace().isEmpty else {
            return
        }

        ignoreDictationResults = true
        inputTextView.string = ""
        updatePlaceholderVisibility()
        isProcessingMessage = true
        updateSendButtonState()
        typingLabel.stringValue = "Everby is typing…"

        Task { @MainActor in
            await processUserMessage(text)
        }
    }

    private func processUserMessage(_ text: String) async {
        isProcessingMessage = true
        updateSendButtonState()

        do {
            let pendingNotificationId = store.pendingProactiveCheckInMessage()?.sourceNotificationId
            try store.appendChatMessage(role: .user, text: text, checkInType: currentType)
            reloadTranscript()
            markChatRead()

            let openCommitments = store.openCommitments(limit: 50)
            let result = await processWithGeminiOrFallback(text, openCommitments: openCommitments)
            let reply = result.modelReply.trimmedAndCollapsedWhitespace()

            let checkIn = try store.saveCheckIn(
                type: currentType,
                userText: text,
                modelText: reply,
                summary: result.analysis.summary,
                startedAt: Date(),
                userEngaged: true
            )

            if let currentNotificationId {
                try store.markNotificationResponded(id: currentNotificationId, checkInId: checkIn.id)
                self.currentNotificationId = nil
            } else if let pendingNotificationId {
                try store.markNotificationResponded(id: pendingNotificationId, checkInId: checkIn.id)
            }
            ProactiveNotificationCleanup.run()

            try applyOutcomes(result.analysis.inferredOutcomes, checkInId: checkIn.id)
            for commitment in result.analysis.newCommitments {
                try store.addCommitment(
                    description: commitment.description,
                    dueBy: commitment.dueBy,
                    sourceCheckInId: checkIn.id
                )
            }
            try applyGeminiActions(result.actions, checkInId: checkIn.id, originalRequest: text)
            try applyCheckInCadenceAction(result.actions.checkInCadence)
            if !reply.isEmpty {
                try store.appendChatMessage(role: .assistant, text: reply, checkInType: currentType, sourceCheckInId: checkIn.id)
            }
            try applyLayeredMemoryActions(result.actions, fallbackSummary: result.analysis.summary)
            reloadTranscript()
            if isUserViewingChat {
                markChatRead()
            } else if !reply.isEmpty {
                // The user switched away while the reply was generating. Treat the
                // reply like any other check-in: show the unread badge and deliver
                // it as a notification so it is not silently buried in the chat.
                UnreadTracker.updateBadge(store: store)
                onAssistantReplyWhileAway?(reply)
            }
        } catch {
            NSAlert.showCritical(message: "Could not process message", detail: error.localizedDescription)
        }

        typingLabel.stringValue = ""
        isProcessingMessage = false
        updateSendButtonState()
    }

    private func updateSendButtonState() {
        sendButton.isEnabled = !isProcessingMessage && !inputTextView.string.trimmedAndCollapsedWhitespace().isEmpty
    }

    private func processWithGeminiOrFallback(_ text: String, openCommitments: [Commitment]) async -> GeminiProcessingResult {
        if let response = SafetySupport.immediateResponse(for: text) {
            return GeminiProcessingResult(
                analysis: brain.analyzeResponse(text, type: currentType, openCommitments: openCommitments),
                modelReply: response,
                actions: GeminiPlannedActions()
            )
        }
        let settings = store.settings()
        let apiKey = effectiveAPIKey(settings)
        guard settings.useGemini, !apiKey.isEmpty else {
            // Without a model the app would otherwise save the message and say
            // nothing, which looks broken on a fresh install.
            var local = localProcessingResult(text, openCommitments: openCommitments)
            local.modelReply = "I saved that, but I can't reply yet. Add an OpenRouter API key in Everby > Preferences and make sure OpenRouter is turned on."
            return local
        }

        do {
            let service = OpenRouterCheckInService(
                apiKey: apiKey,
                model: settings.geminiModel,
                fallbackModel: settings.openRouterFallbackModel,
                providerSlug: settings.openRouterProviderSlug,
                allowProviderFallbacks: settings.openRouterAllowProviderFallbacks,
                state: store.snapshot(),
                originalRequest: text
            )
            return try await service.process(type: currentType, prompt: "", userText: text)
        } catch {
            AppLog.write("OpenRouter failed: \(error.localizedDescription)")
            var fallback = localProcessingResult(text, openCommitments: openCommitments)
            fallback.modelReply = "I saved that locally, but I could not reach the language model just now. We can pick it up when the connection is back."
            return fallback
        }
    }

    private func localProcessingResult(_ text: String, openCommitments: [Commitment]) -> GeminiProcessingResult {
        GeminiProcessingResult(
            analysis: brain.analyzeResponse(text, type: currentType, openCommitments: openCommitments),
            modelReply: "",
            actions: GeminiPlannedActions()
        )
    }

    private func applyOutcomes(_ outcomes: [CommitmentOutcome], checkInId: UUID) throws {
        for outcome in outcomes {
            try store.updateCommitment(
                id: outcome.id,
                status: outcome.status,
                notes: outcome.notes,
                resolutionCheckInId: checkInId
            )
        }
    }

    private func applyGeminiActions(_ actions: GeminiPlannedActions, checkInId: UUID, originalRequest: String) throws {
        for update in actions.memoryUpdates {
            try store.updateMemory(id: update.id, fact: update.fact, category: update.category)
        }
        for memory in actions.memories {
            try store.addMemory(fact: memory.fact, category: memory.category, sourceCheckInId: checkInId)
        }

        for reminder in actions.reminders {
            try store.addReminder(
                message: reminder.message,
                scheduledAt: reminder.scheduledAt,
                sourceCheckInId: checkInId,
                originalRequest: reminder.originalRequest.isEmpty ? originalRequest : reminder.originalRequest
            )
        }
    }

    private func applyCheckInCadenceAction(_ action: PendingCheckInCadenceAction?) throws {
        guard let action else {
            return
        }

        var settings = store.settings()
        if let intervalMinutes = action.intervalMinutes {
            settings.regularCheckInIntervalMinutes = min(24 * 60, max(30, intervalMinutes))
        }
        if let maxPerCycle = action.maxPerCycle {
            settings.regularCheckInLimit = min(8, max(1, maxPerCycle))
        }
        if let restGapMinutes = action.restGapMinutes {
            settings.regularCheckInRestGapMinutes = min(24 * 60, max(60, restGapMinutes))
        }
        if let eveningTime = action.eveningTime,
           RegularCheckInScheduler.parseMinuteOfDay(eveningTime) != nil {
            settings.eveningCheckInTime = eveningTime
        }
        try store.updateSettings(settings)
    }

    private func applyLayeredMemoryActions(_ actions: GeminiPlannedActions, fallbackSummary: String) throws {
        let conversation = actions.conversationDigest ?? PendingConversationDigestAction(
            summary: fallbackSummary,
            topics: [currentType.displayName],
            memoryNotes: []
        )
        let savedConversation = try store.upsertCurrentConversationDigest(
            summary: conversation.summary,
            topics: conversation.topics,
            memoryNotes: conversation.memoryNotes
        )

        let daily = actions.dailyDigest ?? PendingDailyDigestAction(
            summary: fallbackSummary,
            highlights: conversation.memoryNotes,
            openLoops: []
        )
        let savedDaily = try store.upsertDailyDigest(
            summary: daily.summary,
            highlights: daily.highlights,
            openLoops: daily.openLoops,
            conversationIds: savedConversation.map { [$0.id] } ?? []
        )

        if let weekly = actions.weeklyDigest {
            _ = try store.upsertWeeklyDigest(
                summary: weekly.summary,
                themes: weekly.themes,
                openLoops: weekly.openLoops,
                dayIds: savedDaily.map { [$0.id] } ?? []
            )
        }
    }

    private func effectiveAPIKey(_ settings: EverbySettings) -> String {
        if let keychainKey = KeychainStore.loadAPIKey() {
            return keychainKey
        }
        let stored = settings.geminiApiKey.trimmedAndCollapsedWhitespace()
        return stored.isEmpty ? LocalSecrets.bundledOpenRouterAPIKey : stored
    }

    private static func brandFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .bold).fontDescriptor
        if let serif = base.withDesign(.serif), let font = NSFont(descriptor: serif, size: size) {
            return font
        }
        return .boldSystemFont(ofSize: size)
    }
}

// MARK: - Helper views

private final class ColoredView: NSView {
    private let backgroundColor: NSColor

    init(backgroundColor: NSColor) {
        self.backgroundColor = backgroundColor
        super.init(frame: .zero)
        wantsLayer = true
        updateLayerColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    private func updateLayerColors() {
        layer?.backgroundColor = backgroundColor.everbyResolvedCGColor(with: effectiveAppearance)
    }
}

private final class RoundedContainerView: NSView {
    private let backgroundColor: NSColor
    private let borderColor: NSColor?
    private let cornerRadius: CGFloat

    init(backgroundColor: NSColor, borderColor: NSColor? = nil, cornerRadius: CGFloat) {
        self.backgroundColor = backgroundColor
        self.borderColor = borderColor
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = cornerRadius
        updateLayerColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    private func updateLayerColors() {
        layer?.backgroundColor = backgroundColor.everbyResolvedCGColor(with: effectiveAppearance)
        if let borderColor {
            layer?.borderColor = borderColor.everbyResolvedCGColor(with: effectiveAppearance)
            layer?.borderWidth = 1
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class FlippedStackView: NSStackView {
    override var isFlipped: Bool { true }
}

private final class MessageInputTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            onFocus?()
        }
        return result
    }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasCommandLikeModifier = modifierFlags.contains(.command)
            || modifierFlags.contains(.option)
            || modifierFlags.contains(.control)
        let isReturn = event.keyCode == 36 || event.keyCode == 76

        guard isReturn, !hasCommandLikeModifier else {
            super.keyDown(with: event)
            return
        }

        if modifierFlags.contains(.shift) {
            insertNewline(nil)
            return
        }

        if let onSubmit {
            onSubmit()
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class EmptyConversationView: NSView {
    private let label = NSTextField(labelWithString: "Start anywhere. The conversation stays here.")

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .everbySecondaryText
        label.alignment = .center
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class DateSeparatorView: NSView {
    init(text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let leftLine = ColoredView(backgroundColor: .everbyDivider)
        leftLine.translatesAutoresizingMaskIntoConstraints = false
        let rightLine = ColoredView(backgroundColor: .everbyDivider)
        rightLine.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text.uppercased())
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = .everbyDateSeparatorText
        label.alignment = .center

        addSubview(leftLine)
        addSubview(label)
        addSubview(rightLine)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 38),

            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),

            leftLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            leftLine.trailingAnchor.constraint(equalTo: label.leadingAnchor, constant: -12),
            leftLine.centerYAnchor.constraint(equalTo: centerYAnchor),
            leftLine.heightAnchor.constraint(equalToConstant: 1),

            rightLine.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 12),
            rightLine.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            rightLine.centerYAnchor.constraint(equalTo: centerYAnchor),
            rightLine.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class MessageRowView: NSView {
    init(message: ChatMessage) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let isUser = message.role == .user
        let bubble = RoundedContainerView(
            backgroundColor: isUser ? .everbyUserBubble : .everbyAssistantBubble,
            borderColor: isUser ? nil : .everbyAssistantBubbleBorder,
            cornerRadius: 17
        )
        bubble.translatesAutoresizingMaskIntoConstraints = false

        let bodyLabel = NSTextField(wrappingLabelWithString: message.text)
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.font = .systemFont(ofSize: 14.5)
        bodyLabel.textColor = isUser ? .everbyUserBubbleText : .everbyAssistantBubbleText
        bodyLabel.isSelectable = true
        bodyLabel.lineBreakMode = .byWordWrapping
        bodyLabel.maximumNumberOfLines = 0
        bodyLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let timestampLabel = NSTextField(labelWithString: Self.timestampText(for: message.createdAt))
        timestampLabel.translatesAutoresizingMaskIntoConstraints = false
        timestampLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        timestampLabel.textColor = .everbyTimestamp
        timestampLabel.isSelectable = true

        addSubview(bubble)
        bubble.addSubview(bodyLabel)
        addSubview(timestampLabel)

        let bubbleMaxWidth = bubble.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.78)
        bubbleMaxWidth.priority = .required

        var constraints: [NSLayoutConstraint] = [
            bubble.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            bubbleMaxWidth,

            bodyLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 15),
            bodyLabel.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -15),
            bodyLabel.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 11),
            bodyLabel.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -12),

            timestampLabel.topAnchor.constraint(equalTo: bubble.bottomAnchor, constant: 5),
            timestampLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ]

        if isUser {
            constraints.append(contentsOf: [
                bubble.trailingAnchor.constraint(equalTo: trailingAnchor),
                bubble.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 60),
                timestampLabel.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -4)
            ])
        } else {
            constraints.append(contentsOf: [
                bubble.leadingAnchor.constraint(equalTo: leadingAnchor),
                bubble.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -60),
                timestampLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 4)
            ])
        }

        NSLayoutConstraint.activate(constraints)
    }

    private static func timestampText(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class CircleSendButton: NSButton {
    init() {
        super.init(frame: .zero)
        title = ""
        bezelStyle = .regularSquare
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        // A circular corner curve keeps the button a true circle; the continuous
        // (squircle) curve bulges into an oval at full corner radius.
        layer?.cornerCurve = .circular
        layer?.masksToBounds = true

        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "Send")?
            .withSymbolConfiguration(config)
        imagePosition = .imageOnly
        contentTintColor = .everbySendIcon
        updateBackground()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    override var isEnabled: Bool {
        didSet { updateBackground() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        let color: NSColor = isEnabled ? .everbySendBackground : .everbySendBackgroundMuted
        layer?.backgroundColor = color.everbyResolvedCGColor(with: effectiveAppearance)
        contentTintColor = .everbySendIcon
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class MicCircleButton: NSButton {
    var isRecording = false {
        didSet { updateStyle() }
    }

    init() {
        super.init(frame: .zero)
        title = ""
        bezelStyle = .regularSquare
        isBordered = false
        focusRingType = .none
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerCurve = .circular
        layer?.masksToBounds = true
        updateStyle()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    private func updateStyle() {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let symbolName = isRecording ? "stop.fill" : "mic"
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: isRecording ? "Stop dictation" : "Dictate")?
            .withSymbolConfiguration(config)

        if isRecording {
            layer?.backgroundColor = NSColor.everbyRecordingRed.everbyResolvedCGColor(with: effectiveAppearance)
            layer?.borderWidth = 0
            contentTintColor = .white
        } else {
            layer?.backgroundColor = NSColor.everbyIconButtonBackground.everbyResolvedCGColor(with: effectiveAppearance)
            layer?.borderColor = NSColor.everbyDivider.everbyResolvedCGColor(with: effectiveAppearance)
            layer?.borderWidth = 1
            contentTintColor = .everbySecondaryText
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class SettingsCircleButton: NSView {
    var onClick: (() -> Void)?

    private let iconView = NSImageView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .circular
        layer?.borderWidth = 1

        iconView.translatesAutoresizingMaskIntoConstraints = false
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        iconView.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")?
            .withSymbolConfiguration(config)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.contentTintColor = .everbySecondaryText
        addSubview(iconView)

        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16)
        ])

        updateAppearance()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        layer?.backgroundColor = NSColor.everbyIconButtonBackground.everbyResolvedCGColor(with: effectiveAppearance)
        layer?.borderColor = NSColor.everbyDivider.everbyResolvedCGColor(with: effectiveAppearance)
        iconView.contentTintColor = .everbySecondaryText
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onClick?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Colors

private extension NSColor {
    func everbyResolvedCGColor(with appearance: NSAppearance) -> CGColor {
        var resolvedColor = self
        appearance.performAsCurrentDrawingAppearance {
            resolvedColor = self.usingColorSpace(.deviceRGB) ?? self
        }
        return resolvedColor.cgColor
    }

    /// Outer chat backdrop (also used as window backdrop where it shows).
    static var everbyContentBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.115, green: 0.110, blue: 0.105, alpha: 1)
                : NSColor(srgbRed: 0.957, green: 0.945, blue: 0.921, alpha: 1) // #F4F1EB
        }
    }

    static var everbyHeaderBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.150, green: 0.145, blue: 0.140, alpha: 1)
                : NSColor(srgbRed: 0.984, green: 0.980, blue: 0.965, alpha: 1) // #FBFAF6
        }
    }

    static var everbyDivider: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08)
                : NSColor(srgbRed: 0.165, green: 0.125, blue: 0.086, alpha: 0.08) // rgba(42,32,22,0.08)
        }
    }

    static var everbyDateSeparatorText: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.55, green: 0.53, blue: 0.50, alpha: 1)
                : NSColor(srgbRed: 0.760, green: 0.737, blue: 0.690, alpha: 1) // #C2BCB0
        }
    }

    static var everbyWordmark: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 1)
                : NSColor(srgbRed: 0.153, green: 0.141, blue: 0.122, alpha: 1) // #27241F
        }
    }

    static var everbyTagline: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.605, green: 0.580, blue: 0.533, alpha: 1)
                : NSColor(srgbRed: 0.604, green: 0.580, blue: 0.533, alpha: 1) // #9A9488
        }
    }

    static var everbyAccentGreen: NSColor {
        NSColor(srgbRed: 0.180, green: 0.659, blue: 0.416, alpha: 1) // #2EA86A
    }

    static var everbyAssistantBubble: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.220, green: 0.210, blue: 0.200, alpha: 1)
                : NSColor.white
        }
    }

    static var everbyAssistantBubbleBorder: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.05)
                : NSColor(srgbRed: 0.165, green: 0.125, blue: 0.086, alpha: 0.07)
        }
    }

    static var everbyAssistantBubbleText: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 1)
                : NSColor(srgbRed: 0.169, green: 0.153, blue: 0.137, alpha: 1) // #2B2723
        }
    }

    static var everbyUserBubble: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 1) // light cream in dark mode
                : NSColor(srgbRed: 0.153, green: 0.141, blue: 0.122, alpha: 1) // #27241F
        }
    }

    static var everbyUserBubbleText: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.153, green: 0.141, blue: 0.122, alpha: 1)
                : NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 1) // #EAE4D9
        }
    }

    static var everbyTimestamp: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.55, green: 0.53, blue: 0.50, alpha: 1)
                : NSColor(srgbRed: 0.635, green: 0.612, blue: 0.565, alpha: 1) // #A29C90
        }
    }

    static var everbyInputBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.180, green: 0.170, blue: 0.160, alpha: 1)
                : NSColor.white
        }
    }

    static var everbyPrimaryText: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 1)
                : NSColor(srgbRed: 0.169, green: 0.153, blue: 0.137, alpha: 1)
        }
    }

    static var everbySecondaryText: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.65, green: 0.62, blue: 0.58, alpha: 1)
                : NSColor(srgbRed: 0.486, green: 0.463, blue: 0.424, alpha: 1) // #7C766C
        }
    }

    static var everbyPlaceholderText: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.55, green: 0.53, blue: 0.50, alpha: 1)
                : NSColor(srgbRed: 0.714, green: 0.690, blue: 0.643, alpha: 1) // #B6B0A4
        }
    }

    static var everbySendBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 1)
                : NSColor(srgbRed: 0.153, green: 0.141, blue: 0.122, alpha: 1) // #27241F
        }
    }

    static var everbySendBackgroundMuted: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.918, green: 0.894, blue: 0.851, alpha: 0.35)
                : NSColor(srgbRed: 0.153, green: 0.141, blue: 0.122, alpha: 0.35)
        }
    }

    static var everbySendIcon: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.153, green: 0.141, blue: 0.122, alpha: 1)
                : NSColor(srgbRed: 0.957, green: 0.945, blue: 0.921, alpha: 1) // #F4F1EB
        }
    }

    static var everbyRecordingRed: NSColor {
        NSColor(srgbRed: 0.886, green: 0.290, blue: 0.255, alpha: 1) // #E24A41
    }

    static var everbyIconButtonBackground: NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDarkMode
                ? NSColor(srgbRed: 0.180, green: 0.170, blue: 0.160, alpha: 1)
                : NSColor.white
        }
    }
}

private extension NSAppearance {
    var isDarkMode: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
