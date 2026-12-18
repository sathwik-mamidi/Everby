import AppKit
import EverbyCore
import Foundation

final class PreferencesWindowController: NSWindowController {
    private let store: EverbyStore
    private let eveningCheckInField = NSTextField()
    private let useGeminiCheckbox = NSButton(checkboxWithTitle: "Use OpenRouter for text understanding", target: nil, action: nil)
    private let geminiApiKeyField = NSSecureTextField()
    private let geminiModelField = NSTextField()
    private let fallbackModelField = NSTextField()
    private let providerSlugField = NSTextField()
    private let allowProviderFallbacksCheckbox = NSButton(checkboxWithTitle: "Allow OpenRouter to use another provider when the preferred provider fails", target: nil, action: nil)
    private let connectionStatusLabel = NSTextField(labelWithString: "")
    private let testConnectionButton = NSButton(title: "Test connection", target: nil, action: nil)

    init(store: EverbyStore) {
        self.store = store
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 450),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Everby Preferences"
        super.init(window: window)
        buildContent()
        loadSettings()
        WindowPositioning.placeTopRight(window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18)
        ])

        stack.addArrangedSubview(row(label: "Evening check-in", field: eveningCheckInField, placeholder: "Automatic"))

        let eveningHint = NSTextField(wrappingLabelWithString: "Leave blank to let Everby learn your wind-down time from your usual activity. Enter a 24-hour time like 19:00 to fix it.")
        eveningHint.font = .systemFont(ofSize: 11)
        eveningHint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(eveningHint)
        eveningHint.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(row(label: "Primary model", field: geminiModelField, placeholder: EverbySettings.defaultPrimaryModel, fieldWidth: 360))
        stack.addArrangedSubview(row(label: "Backup model", field: fallbackModelField, placeholder: EverbySettings.defaultFallbackModel, fieldWidth: 360))
        stack.addArrangedSubview(row(label: "Preferred provider", field: providerSlugField, placeholder: "Automatic", fieldWidth: 220))
        stack.addArrangedSubview(row(label: "OpenRouter API key", field: geminiApiKeyField, placeholder: "sk-or-v1-...", fieldWidth: 360))

        let modelHint = NSTextField(wrappingLabelWithString: "Leave the provider blank so OpenRouter can route to an available supplier. Everby tries the backup model only after the primary model request fails.")
        modelHint.font = .systemFont(ofSize: 11)
        modelHint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(modelHint)
        modelHint.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        connectionStatusLabel.font = .systemFont(ofSize: 11)
        connectionStatusLabel.textColor = .secondaryLabelColor
        connectionStatusLabel.lineBreakMode = .byWordWrapping
        connectionStatusLabel.maximumNumberOfLines = 2
        stack.addArrangedSubview(connectionStatusLabel)
        connectionStatusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        useGeminiCheckbox.target = self
        stack.addArrangedSubview(useGeminiCheckbox)
        stack.addArrangedSubview(allowProviderFallbacksCheckbox)

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10

        let recommendedModels = NSButton(title: "Use recommended models", target: self, action: #selector(restoreRecommendedModels))
        footer.addArrangedSubview(recommendedModels)

        testConnectionButton.target = self
        testConnectionButton.action = #selector(testConnection)
        footer.addArrangedSubview(testConnectionButton)

        let spacer = NSView()
        footer.addArrangedSubview(spacer)
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 1).isActive = true

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        let save = NSButton(title: "Save", target: self, action: #selector(save))
        save.keyEquivalent = "\r"
        footer.addArrangedSubview(cancel)
        footer.addArrangedSubview(save)
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func row(label: String, field: NSTextField, placeholder: String, fieldWidth: CGFloat = 100) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12

        let labelView = NSTextField(labelWithString: label)
        labelView.widthAnchor.constraint(equalToConstant: 130).isActive = true
        row.addArrangedSubview(labelView)

        field.placeholderString = placeholder
        field.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        row.addArrangedSubview(field)

        return row
    }

    private func loadSettings() {
        let settings = store.settings()
        eveningCheckInField.stringValue = settings.eveningCheckInTime ?? ""
        geminiApiKeyField.stringValue = KeychainStore.loadAPIKey() ?? settings.geminiApiKey
        geminiModelField.stringValue = settings.geminiModel
        fallbackModelField.stringValue = settings.openRouterFallbackModel
        providerSlugField.stringValue = settings.openRouterProviderSlug
        allowProviderFallbacksCheckbox.state = settings.openRouterAllowProviderFallbacks ? .on : .off
        useGeminiCheckbox.state = settings.useGemini ? .on : .off
    }

    @objc private func cancel() {
        close()
    }

    @objc private func save() {
        let eveningTime = eveningCheckInField.stringValue.trimmedAndCollapsedWhitespace()
        guard eveningTime.isEmpty || RegularCheckInScheduler.parseMinuteOfDay(eveningTime) != nil else {
            NSAlert.showCritical(message: "Use a 24-hour time", detail: "The evening check-in should look like 19:00 or 21:30, or stay blank for automatic.")
            return
        }

        let apiKey = geminiApiKeyField.stringValue.trimmedAndCollapsedWhitespace()
        let primaryModel = geminiModelField.stringValue.trimmedAndCollapsedWhitespace().isEmpty
            ? EverbySettings.defaultPrimaryModel
            : geminiModelField.stringValue.trimmedAndCollapsedWhitespace()
        let fallbackModel = fallbackModelField.stringValue.trimmedAndCollapsedWhitespace()
        guard isOpenRouterModelIdentifier(primaryModel),
              (fallbackModel.isEmpty || isOpenRouterModelIdentifier(fallbackModel)) else {
            NSAlert.showCritical(
                message: "Use OpenRouter model IDs",
                detail: "Model IDs should use provider/model format, for example \(EverbySettings.defaultPrimaryModel)."
            )
            return
        }
        var settings = store.settings()
        settings.eveningCheckInTime = eveningTime.isEmpty ? nil : eveningTime
        settings.useGemini = useGeminiCheckbox.state == .on
        settings.geminiApiKey = ""
        settings.geminiModel = primaryModel
        settings.openRouterFallbackModel = fallbackModel
        settings.openRouterProviderSlug = providerSlugField.stringValue.trimmedAndCollapsedWhitespace().lowercased()
        settings.openRouterAllowProviderFallbacks = allowProviderFallbacksCheckbox.state == .on

        do {
            if apiKey.isEmpty {
                KeychainStore.deleteAPIKey()
            } else if !KeychainStore.saveAPIKey(apiKey) {
                NSAlert.showCritical(
                    message: "Could not save the API key",
                    detail: "macOS did not let Everby write to the Keychain. Unlock the Keychain or allow access, then save again."
                )
                return
            }
            try store.updateSettings(settings)
            NSAlert.showInfo(message: "Preferences saved", detail: "Everby is using the updated settings.")
            close()
        } catch {
            NSAlert.showCritical(message: "Could not save preferences", detail: error.localizedDescription)
        }
    }

    @objc private func restoreRecommendedModels() {
        geminiModelField.stringValue = EverbySettings.defaultPrimaryModel
        fallbackModelField.stringValue = EverbySettings.defaultFallbackModel
        connectionStatusLabel.stringValue = "Recommended models restored. Save to apply them."
        connectionStatusLabel.textColor = .secondaryLabelColor
    }

    @objc private func testConnection() {
        guard useGeminiCheckbox.state == .on else {
            showConnectionStatus("Turn on OpenRouter text understanding before testing.", isError: true)
            return
        }

        let apiKey = geminiApiKeyField.stringValue.trimmedAndCollapsedWhitespace()
        guard !apiKey.isEmpty else {
            showConnectionStatus("Add an OpenRouter API key before testing.", isError: true)
            return
        }

        let primaryModel = geminiModelField.stringValue.trimmedAndCollapsedWhitespace().isEmpty
            ? EverbySettings.defaultPrimaryModel
            : geminiModelField.stringValue.trimmedAndCollapsedWhitespace()
        let fallbackModel = fallbackModelField.stringValue.trimmedAndCollapsedWhitespace()
        guard isOpenRouterModelIdentifier(primaryModel),
              (fallbackModel.isEmpty || isOpenRouterModelIdentifier(fallbackModel)) else {
            showConnectionStatus("Use provider/model identifiers before testing.", isError: true)
            return
        }

        testConnectionButton.isEnabled = false
        showConnectionStatus("Testing the current model and provider settings…", isError: false)
        let service = OpenRouterCheckInService(
            apiKey: apiKey,
            model: primaryModel,
            fallbackModel: fallbackModel,
            providerSlug: providerSlugField.stringValue.trimmedAndCollapsedWhitespace(),
            allowProviderFallbacks: allowProviderFallbacksCheckbox.state == .on,
            state: store.snapshot(),
            originalRequest: "Preferences connection test"
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.testConnectionButton.isEnabled = true }
            do {
                let successfulModel = try await service.testConnection()
                self.showConnectionStatus("Connected successfully with \(successfulModel). These values have not been saved yet.", isError: false)
            } catch {
                self.showConnectionStatus("Connection failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func showConnectionStatus(_ text: String, isError: Bool) {
        connectionStatusLabel.stringValue = text
        connectionStatusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    private func isOpenRouterModelIdentifier(_ value: String) -> Bool {
        let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
    }
}
