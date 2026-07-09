import AppKit
import EverbyCore
import Foundation

final class CheckInWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    private let store: EverbyStore
    private let brain: EverbyBrain
    private let type: CheckInType
    private let prompt: String
    private let notificationId: UUID?
    private let startedAt = Date()
    private let responseTextView = NSTextView()
    private var commitmentStatusControls: [UUID: NSPopUpButton] = [:]
    private var saveButton: NSButton?

    init(
        store: EverbyStore,
        brain: EverbyBrain,
        type: CheckInType,
        prompt: String,
        notificationId: UUID?
    ) {
        self.store = store
        self.brain = brain
        self.type = type
        self.prompt = prompt
        self.notificationId = notificationId

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = type.displayName
        window.minSize = NSSize(width: 520, height: 420)

        super.init(window: window)
        window.delegate = self
        buildContent()
        WindowPositioning.placeTopRight(window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    private func buildContent() {
        guard let window else {
            return
        }

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20)
        ])

        let title = NSTextField(labelWithString: type.displayName)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        stack.addArrangedSubview(title)

        let promptLabel = wrappingLabel(prompt, font: .systemFont(ofSize: 15))
        stack.addArrangedSubview(promptLabel)

        addOpenCommitments(to: stack)

        let responseLabel = NSTextField(labelWithString: "What happened?")
        responseLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(responseLabel)

        let responseScrollView = NSScrollView()
        responseScrollView.translatesAutoresizingMaskIntoConstraints = false
        responseScrollView.borderType = .bezelBorder
        responseScrollView.hasVerticalScroller = true
        responseTextView.font = .systemFont(ofSize: 14)
        responseTextView.isAutomaticQuoteSubstitutionEnabled = false
        responseTextView.isAutomaticDashSubstitutionEnabled = false
        responseTextView.textContainerInset = NSSize(width: 8, height: 8)
        responseScrollView.documentView = responseTextView
        stack.addArrangedSubview(responseScrollView)
        responseScrollView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        responseScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10
        footer.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        footer.addArrangedSubview(spacer)
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 1).isActive = true

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelCheckIn))
        let save = NSButton(title: "Save Check-In", target: self, action: #selector(saveCheckIn))
        save.keyEquivalent = "\r"
        saveButton = save
        footer.addArrangedSubview(cancel)
        footer.addArrangedSubview(save)
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func addOpenCommitments(to stack: NSStackView) {
        let commitments = store.openCommitments(limit: 8)
        guard !commitments.isEmpty else {
            return
        }

        let label = NSTextField(labelWithString: "Open commitments")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(label)

        for commitment in commitments {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false

            let commitmentLabel = wrappingLabel(commitment.description, font: .systemFont(ofSize: 13))
            row.addArrangedSubview(commitmentLabel)

            let popup = NSPopUpButton()
            popup.addItems(withTitles: ["Keep open", "Done", "Slipped", "Cancelled"])
            popup.widthAnchor.constraint(equalToConstant: 120).isActive = true
            commitmentStatusControls[commitment.id] = popup
            row.addArrangedSubview(popup)

            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func wrappingLabel(_ text: String, font: NSFont) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    @objc private func cancelCheckIn() {
        close()
    }

    @objc private func saveCheckIn() {
        saveButton?.isEnabled = false
        saveButton?.title = "Saving..."

        Task { @MainActor in
            await saveCheckInAsync()
        }
    }

    private func saveCheckInAsync() async {
        let userText = responseTextView.string.trimmedAndCollapsedWhitespace()
        let openCommitments = store.openCommitments(limit: 50)
        let processingResult = await processUserText(userText, openCommitments: openCommitments)
        let analysis = processingResult.analysis

        do {
            let checkIn = try store.saveCheckIn(
                type: type,
                userText: userText,
                modelText: [prompt, processingResult.modelReply].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                summary: analysis.summary,
                startedAt: startedAt,
                userEngaged: !userText.isEmpty
            )

            if let notificationId {
                try store.markNotificationResponded(id: notificationId, checkInId: checkIn.id)
            }

            try applyManualStatusUpdates(checkInId: checkIn.id)
            try applyInferredOutcomes(analysis.inferredOutcomes, checkInId: checkIn.id)
            for commitment in analysis.newCommitments {
                try store.addCommitment(
                    description: commitment.description,
                    dueBy: commitment.dueBy,
                    sourceCheckInId: checkIn.id
                )
            }
            try applyGeminiActions(processingResult.actions, checkInId: checkIn.id, originalRequest: userText)

            close()
        } catch {
            saveButton?.isEnabled = true
            saveButton?.title = "Save Check-In"
            NSAlert.showCritical(message: "Could not save check-in", detail: error.localizedDescription)
        }
    }

    private func processUserText(_ userText: String, openCommitments: [Commitment]) async -> GeminiProcessingResult {
        if let response = SafetySupport.immediateResponse(for: userText) {
            return GeminiProcessingResult(
                analysis: brain.analyzeResponse(userText, type: type, openCommitments: openCommitments),
                modelReply: response,
                actions: GeminiPlannedActions()
            )
        }
        let settings = store.settings()
        guard settings.useGemini,
              !settings.geminiApiKey.trimmedAndCollapsedWhitespace().isEmpty,
              !userText.isEmpty else {
            return localProcessingResult(userText, openCommitments: openCommitments)
        }

        do {
            let service = OpenRouterCheckInService(
                apiKey: settings.geminiApiKey,
                model: settings.geminiModel,
                fallbackModel: settings.openRouterFallbackModel,
                providerSlug: settings.openRouterProviderSlug,
                allowProviderFallbacks: settings.openRouterAllowProviderFallbacks,
                state: store.snapshot(),
                originalRequest: userText
            )
            return try await service.process(type: type, prompt: prompt, userText: userText)
        } catch {
            let fallback = localProcessingResult(userText, openCommitments: openCommitments)
            NSAlert.showCritical(
                message: "Saved locally; OpenRouter failed",
                detail: error.localizedDescription
            )
            return fallback
        }
    }

    private func localProcessingResult(_ userText: String, openCommitments: [Commitment]) -> GeminiProcessingResult {
        GeminiProcessingResult(
            analysis: brain.analyzeResponse(userText, type: type, openCommitments: openCommitments),
            modelReply: "",
            actions: GeminiPlannedActions()
        )
    }

    private func applyManualStatusUpdates(checkInId: UUID) throws {
        for (id, popup) in commitmentStatusControls {
            let status: CommitmentStatus?
            switch popup.indexOfSelectedItem {
            case 1: status = .done
            case 2: status = .slipped
            case 3: status = .cancelled
            default: status = nil
            }

            if let status {
                try store.updateCommitment(
                    id: id,
                    status: status,
                    notes: "Marked during \(type.displayName.lowercased()).",
                    resolutionCheckInId: checkInId
                )
            }
        }
    }

    private func applyInferredOutcomes(_ outcomes: [CommitmentOutcome], checkInId: UUID) throws {
        let manuallyUpdatedIds = Set(
            commitmentStatusControls
                .filter { $0.value.indexOfSelectedItem != 0 }
                .map(\.key)
        )

        for outcome in outcomes where !manuallyUpdatedIds.contains(outcome.id) {
            try store.updateCommitment(
                id: outcome.id,
                status: outcome.status,
                notes: outcome.notes,
                resolutionCheckInId: checkInId
            )
        }
    }

    private func applyGeminiActions(
        _ actions: GeminiPlannedActions,
        checkInId: UUID,
        originalRequest: String
    ) throws {
        for update in actions.memoryUpdates {
            try store.updateMemory(id: update.id, fact: update.fact, category: update.category)
        }
        for memory in actions.memories {
            try store.addMemory(
                fact: memory.fact,
                category: memory.category,
                sourceCheckInId: checkInId
            )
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

}
