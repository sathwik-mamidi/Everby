import AppKit
import EverbyCore
import Foundation
import UniformTypeIdentifiers

@MainActor
final class MemoryWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: EverbyStore
    private let tableView = NSTableView()
    private var memories: [Memory] = []

    init(store: EverbyStore) {
        self.store = store
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Everby Memory"
        window.minSize = NSSize(width: 620, height: 360)
        super.init(window: window)
        buildContent()
        reloadMemories()
        WindowPositioning.placeTopRight(window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildContent() {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16)
        ])

        let explanation = NSTextField(wrappingLabelWithString: "Everby uses active memories in future conversations. Edit incorrect facts, deactivate context you want to keep but not use, or delete it permanently.")
        explanation.textColor = .secondaryLabelColor
        explanation.font = .systemFont(ofSize: 12)
        root.addArrangedSubview(explanation)
        explanation.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let activeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("active"))
        activeColumn.title = "Use"
        activeColumn.width = 54
        let categoryColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("category"))
        categoryColumn.title = "Category"
        categoryColumn.width = 105
        let factColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("fact"))
        factColumn.title = "Memory"
        factColumn.minWidth = 380
        tableView.addTableColumn(activeColumn)
        tableView.addTableColumn(categoryColumn)
        tableView.addTableColumn(factColumn)
        tableView.headerView = NSTableHeaderView()
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.rowHeight = 34
        tableView.delegate = self
        tableView.dataSource = self
        tableView.target = self
        tableView.doubleAction = #selector(editSelectedMemory)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView
        root.addArrangedSubview(scrollView)
        scrollView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.addArrangedSubview(NSButton(title: "Add", target: self, action: #selector(addMemory)))
        buttons.addArrangedSubview(NSButton(title: "Edit", target: self, action: #selector(editSelectedMemory)))
        buttons.addArrangedSubview(NSButton(title: "Activate / Deactivate", target: self, action: #selector(toggleSelectedMemory)))
        buttons.addArrangedSubview(NSButton(title: "Delete", target: self, action: #selector(deleteSelectedMemory)))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buttons.addArrangedSubview(spacer)
        buttons.addArrangedSubview(NSButton(title: "Export Journal...", target: self, action: #selector(exportJournal)))
        root.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    private func reloadMemories(selecting id: UUID? = nil) {
        memories = store.snapshot().memories.sorted {
            if $0.active != $1.active { return $0.active && !$1.active }
            return $0.createdAt > $1.createdAt
        }
        tableView.reloadData()
        if let id, let index = memories.firstIndex(where: { $0.id == id }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        memories.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard memories.indices.contains(row), let tableColumn else { return nil }
        let memory = memories[row]
        let value: String
        switch tableColumn.identifier.rawValue {
        case "active": value = memory.active ? "On" : "Off"
        case "category": value = memory.category.rawValue.capitalized
        default: value = memory.fact
        }
        let label = NSTextField(labelWithString: value)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = memory.active ? .labelColor : .tertiaryLabelColor
        return label
    }

    @objc private func addMemory() {
        guard let edit = runMemoryEditor(title: "Add Memory", memory: nil) else { return }
        do {
            let saved = try store.addMemory(fact: edit.fact, category: edit.category)
            reloadMemories(selecting: saved.id)
        } catch {
            showError(error)
        }
    }

    @objc private func editSelectedMemory() {
        guard let memory = selectedMemory,
              let edit = runMemoryEditor(title: "Edit Memory", memory: memory) else { return }
        do {
            try store.updateMemory(id: memory.id, fact: edit.fact, category: edit.category)
            reloadMemories(selecting: memory.id)
        } catch {
            showError(error)
        }
    }

    @objc private func toggleSelectedMemory() {
        guard let memory = selectedMemory else { return }
        do {
            try store.setMemoryActive(id: memory.id, active: !memory.active)
            reloadMemories(selecting: memory.id)
        } catch {
            showError(error)
        }
    }

    @objc private func deleteSelectedMemory() {
        guard let memory = selectedMemory else { return }
        let alert = NSAlert()
        alert.messageText = "Delete this memory?"
        alert.informativeText = memory.fact
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.deleteMemory(id: memory.id)
            reloadMemories()
        } catch {
            showError(error)
        }
    }

    @objc private func exportJournal() {
        let panel = NSSavePanel()
        panel.title = "Export Everby Journal"
        panel.nameFieldStringValue = "Everby Journal.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try EverbyJournalExporter.markdown(from: store.snapshot()).write(to: url, atomically: true, encoding: .utf8)
            NSAlert.showInfo(message: "Journal exported", detail: url.path)
        } catch {
            showError(error)
        }
    }

    private var selectedMemory: Memory? {
        let row = tableView.selectedRow
        guard memories.indices.contains(row) else { return nil }
        return memories[row]
    }

    private func runMemoryEditor(title: String, memory: Memory?) -> (fact: String, category: MemoryCategory)? {
        let factField = NSTextField(string: memory?.fact ?? "")
        factField.placeholderString = "What should Everby remember?"
        let categoryPopup = NSPopUpButton()
        categoryPopup.addItems(withTitles: MemoryCategory.allCases.map { $0.rawValue.capitalized })
        if let memory, let index = MemoryCategory.allCases.firstIndex(of: memory.category) {
            categoryPopup.selectItem(at: index)
        }

        let stack = NSStackView(views: [factField, categoryPopup])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 440, height: 58)
        factField.widthAnchor.constraint(equalToConstant: 440).isActive = true

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Memories should be factual, durable, and useful in future conversations."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let fact = factField.stringValue.trimmedAndCollapsedWhitespace()
        guard !fact.isEmpty else { return nil }
        return (fact, MemoryCategory.allCases[categoryPopup.indexOfSelectedItem])
    }

    private func showError(_ error: Error) {
        NSAlert.showCritical(message: "Could not update memory", detail: error.localizedDescription)
    }
}

private enum EverbyJournalExporter {
    static func markdown(from state: EverbyState) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var lines = ["# Everby Journal", "", "Exported: \(formatter.string(from: Date()))", ""]

        lines += ["## Memory", ""]
        for memory in state.memories.sorted(by: { $0.createdAt < $1.createdAt }) {
            lines.append("- [\(memory.active ? "active" : "inactive")] **\(memory.category.rawValue)**: \(memory.fact)")
        }

        lines += ["", "## Weekly Reflections", ""]
        for digest in state.weeklyDigests.sorted(by: { $0.weekStart < $1.weekStart }) {
            lines += ["### Week of \(formatter.string(from: digest.weekStart))", "", digest.summary, ""]
        }

        lines += ["## Daily Reflections", ""]
        for digest in state.dailyDigests.sorted(by: { $0.dayStart < $1.dayStart }) {
            lines += ["### \(formatter.string(from: digest.dayStart))", "", digest.summary, ""]
        }

        lines += ["## Transcript", ""]
        for message in state.chatMessages.sorted(by: { $0.createdAt < $1.createdAt }) {
            let speaker = message.role == .user ? "You" : "Everby"
            lines += ["### \(speaker) · \(formatter.string(from: message.createdAt))", "", message.text, ""]
        }
        return lines.joined(separator: "\n")
    }
}
