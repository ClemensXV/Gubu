import AppKit
import GubuCore

/// Side-by-side folder comparison with one-click copies in either direction.
@MainActor
public final class FolderCompareWindowController: NSWindowController {
    public var onReload: (() -> Void)?

    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let summaryLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let copyRightButton = NSButton(title: NSLocalizedString("Copy → Right", comment: "Folder compare button"), target: nil, action: nil)
    private let copyLeftButton = NSButton(title: NSLocalizedString("Copy ← Left", comment: "Folder compare button"), target: nil, action: nil)
    private let rescanButton = NSButton(title: NSLocalizedString("Rescan", comment: "Folder compare button"), target: nil, action: nil)
    private let syncButton = NSPopUpButton(frame: .zero, pullsDown: true)

    private var leftRoot = URL(fileURLWithPath: "/")
    private var rightRoot = URL(fileURLWithPath: "/")
    private var result: FolderComparisonResult?
    private var isBusy = false

    public init() {
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("Compare Folders", comment: "Folder compare window title")
        window.minSize = NSSize(width: 700, height: 380)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        TestWindowPlacement.place(window)
        super.init(window: window)
        configureContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(left: URL, right: URL) {
        leftRoot = left
        rightRoot = right
        window?.title = String(
            format: NSLocalizedString("Compare “%1$@” ↔ “%2$@”", comment: "Folder compare window title; left and right folder names"),
            left.lastPathComponent,
            right.lastPathComponent
        )
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        compare()
    }

    // MARK: - Layout

    private func configureContent() {
        guard let content = window?.contentView else { return }

        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 22
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.style = .inset
        addColumn("Relative Path", title: NSLocalizedString("Relative Path", comment: "Folder compare column"), width: 320)
        addColumn("Left", title: NSLocalizedString("Left", comment: "Folder compare column"), width: 180)
        addColumn("Right", title: NSLocalizedString("Right", comment: "Folder compare column"), width: 180)
        addColumn("Status", title: NSLocalizedString("Status", comment: "Folder compare column"), width: 130)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        copyRightButton.target = self
        copyRightButton.action = #selector(copyRight(_:))
        copyLeftButton.target = self
        copyLeftButton.action = #selector(copyLeft(_:))
        rescanButton.target = self
        rescanButton.action = #selector(rescan(_:))
        for button in [copyRightButton, copyLeftButton, rescanButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        copyRightButton.isEnabled = false
        copyLeftButton.isEnabled = false
        syncButton.isEnabled = false
        copyRightButton.toolTip = NSLocalizedString(
            "Copy the selected items from the left folder to the right folder",
            comment: "Tooltip"
        )
        copyLeftButton.toolTip = NSLocalizedString(
            "Copy the selected items from the right folder to the left folder",
            comment: "Tooltip"
        )
        rescanButton.toolTip = NSLocalizedString("Compare both folders again", comment: "Tooltip")

        let closeButton = NSButton(
            title: NSLocalizedString("Close", comment: "Folder compare button"),
            target: self,
            action: #selector(closeWindow(_:))
        )
        closeButton.toolTip = NSLocalizedString("Close this window", comment: "Tooltip")
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.bezelStyle = .rounded

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [
            summaryLabel,
            spinner,
            spacer,
            rescanButton,
            copyLeftButton,
            copyRightButton,
            syncButton,
            closeButton
        ])
        configureSyncButton()
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(scrollView)
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),

            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
    }

    private func configureSyncButton() {
        syncButton.removeAllItems()
        syncButton.addItem(withTitle: NSLocalizedString("Sync…", comment: "Folder compare button"))
        for (index, mode) in FolderSyncPlan.Mode.allCases.enumerated() {
            if index == 2 || index == 3 { syncButton.menu?.addItem(.separator()) }
            let item = NSMenuItem(title: mode.title, action: #selector(syncChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.toolTip = mode.explanation
            syncButton.menu?.addItem(item)
        }
        syncButton.bezelStyle = .rounded
        syncButton.isEnabled = false
        syncButton.toolTip = NSLocalizedString("Bring both folders up to date: choose a direction, see what will happen and confirm", comment: "Tooltip")
    }

    @objc private func syncChosen(_ sender: NSMenuItem) {
        guard !isBusy, let result,
              let raw = sender.representedObject as? String,
              let mode = FolderSyncPlan.Mode(rawValue: raw) else { return }
        let plan = FolderSyncPlan(result: result, mode: mode)

        let alert = NSAlert()
        alert.messageText = mode.title
        var lines = [mode.explanation, ""]
        if plan.steps.isEmpty {
            lines.append(NSLocalizedString("There is nothing to do in this direction.", comment: "Folder sync confirmation"))
        } else {
            if plan.copyCount > 0 {
                lines.append(String(format: NSLocalizedString("• %ld new items are copied", comment: "Folder sync confirmation; count"), plan.copyCount))
            }
            if plan.replaceCount > 0 {
                lines.append(String(format: NSLocalizedString("• %ld files are replaced (the old versions go to the Trash)", comment: "Folder sync confirmation; count"), plan.replaceCount))
            }
            if plan.trashCount > 0 {
                lines.append(String(format: NSLocalizedString("• %ld items are moved to the Trash", comment: "Folder sync confirmation; count"), plan.trashCount))
            }
        }
        if !plan.skipped.isEmpty {
            lines.append(String(format: NSLocalizedString("• %ld differences are left alone (newer on the other side, or a file against a folder)", comment: "Folder sync confirmation; count"), plan.skipped.count))
        }
        alert.informativeText = lines.joined(separator: "\n")
        if plan.steps.isEmpty {
            alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        alert.alertStyle = plan.trashCount > 0 ? .warning : .informational
        alert.addButton(withTitle: NSLocalizedString("Sync", comment: "Folder sync confirm button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.run(plan)
        }
    }

    private func run(_ plan: FolderSyncPlan) {
        guard !isBusy else { return }
        isBusy = true
        updateButtons()
        spinner.startAnimation(nil)
        summaryLabel.stringValue = NSLocalizedString("Syncing…", comment: "Folder compare status")
        let left = leftRoot
        let right = rightRoot
        let activityID = ActivityLog.shared.begin(title: plan.mode.title, detail: "\(left.lastPathComponent) ↔ \(right.lastPathComponent)")

        Task { [weak self] in
            let syncResult = await Task.detached {
                FolderSync().run(plan, leftRoot: left, rightRoot: right)
            }.value
            guard let self else { return }
            self.isBusy = false
            self.spinner.stopAnimation(nil)
            ActivityLog.shared.finish(
                activityID,
                status: syncResult.failures.isEmpty ? .completed : .failed,
                message: syncResult.failures.first.map { "\($0.path): \($0.reason)" }
            )
            if let first = syncResult.failures.first {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(
                    format: NSLocalizedString("%ld items could not be synced", comment: "Folder sync alert title; count"),
                    syncResult.failures.count
                )
                alert.informativeText = "\(first.path): \(first.reason)"
                alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
                alert.runModal()
            }
            self.onReload?()
            self.compare()
        }
    }

    private func addColumn(_ identifier: String, title: String, width: CGFloat) {
        let column = NSTableColumn(identifier: .init(identifier))
        column.title = title
        column.width = width
        column.minWidth = 60
        tableView.addTableColumn(column)
    }

    // MARK: - Compare

    @objc private func rescan(_ sender: Any?) {
        compare()
    }

    private func compare() {
        guard !isBusy else { return }
        isBusy = true
        spinner.startAnimation(nil)
        summaryLabel.stringValue = NSLocalizedString("Comparing…", comment: "Folder compare status")
        copyRightButton.isEnabled = false
        copyLeftButton.isEnabled = false
        syncButton.isEnabled = false
        let left = leftRoot
        let right = rightRoot

        Task { [weak self] in
            let outcome: Result<FolderComparisonResult, Error> = await Task.detached {
                do {
                    return .success(try FolderComparator().compare(left: left, right: right))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.isBusy = false
            self.spinner.stopAnimation(nil)

            switch outcome {
            case .success(let result):
                self.result = result
                self.tableView.reloadData()
                self.summaryLabel.stringValue = String(
                    format: NSLocalizedString(
                        "%1$ld only left · %2$ld only right · %3$ld different · %4$ld same",
                        comment: "Folder compare summary; counts"
                    ),
                    result.leftOnlyCount,
                    result.rightOnlyCount,
                    result.differentCount,
                    result.sameCount
                )
                self.updateButtons()
            case .failure(let error):
                self.result = nil
                self.tableView.reloadData()
                self.summaryLabel.stringValue = NSLocalizedString("Comparison failed", comment: "Folder compare status")
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("Could not compare folders", comment: "Folder compare alert title")
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
                alert.runModal()
            }
        }
    }

    private var selectedEntries: [FolderDiffEntry] {
        guard let result else { return [] }
        return tableView.selectedRowIndexes.compactMap { row in
            row < result.entries.count ? result.entries[row] : nil
        }
    }

    private func updateButtons() {
        let selected = selectedEntries
        copyRightButton.isEnabled = !isBusy && selected.contains { $0.left != nil }
        copyLeftButton.isEnabled = !isBusy && selected.contains { $0.right != nil }
        syncButton.isEnabled = !isBusy && !(result?.entries.isEmpty ?? true)
    }

    // MARK: - Sync

    @objc private func copyRight(_ sender: Any?) {
        copy(direction: .leftToRight)
    }

    @objc private func copyLeft(_ sender: Any?) {
        copy(direction: .rightToLeft)
    }

    private func copy(direction: FolderSync.Direction) {
        let entries = selectedEntries.filter {
            direction == .leftToRight ? $0.left != nil : $0.right != nil
        }
        guard !entries.isEmpty, !isBusy else { return }
        isBusy = true
        copyRightButton.isEnabled = false
        copyLeftButton.isEnabled = false
        syncButton.isEnabled = false
        spinner.startAnimation(nil)
        summaryLabel.stringValue = String(
            format: NSLocalizedString("Copying %ld items…", comment: "Folder compare status; item count"),
            entries.count
        )

        let left = leftRoot
        let right = rightRoot
        let title: String
        switch direction {
        case .leftToRight:
            title = entries.count == 1
                ? NSLocalizedString("Copy to right", comment: "Activity title for a folder compare copy")
                : String(
                    format: NSLocalizedString("Copy %ld items to right", comment: "Activity title; item count"),
                    entries.count
                )
        case .rightToLeft:
            title = entries.count == 1
                ? NSLocalizedString("Copy to left", comment: "Activity title for a folder compare copy")
                : String(
                    format: NSLocalizedString("Copy %ld items to left", comment: "Activity title; item count"),
                    entries.count
                )
        }
        let activityID = ActivityLog.shared.begin(title: title, detail: "")

        Task { [weak self] in
            let syncResult = await Task.detached {
                FolderSync().copy(
                    entries,
                    direction: direction,
                    leftRoot: left,
                    rightRoot: right
                )
            }.value
            guard let self else { return }
            self.isBusy = false
            self.spinner.stopAnimation(nil)
            ActivityLog.shared.finish(
                activityID,
                status: syncResult.failures.isEmpty ? .completed : .failed,
                message: syncResult.failures.first.map { "\($0.path): \($0.reason)" }
            )
            if let first = syncResult.failures.first {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = syncResult.failures.count == 1
                    ? NSLocalizedString("An item could not be copied", comment: "Folder compare alert title")
                    : String(
                        format: NSLocalizedString("%ld items could not be copied", comment: "Folder compare alert title; count"),
                        syncResult.failures.count
                    )
                alert.informativeText = "\(first.path): \(first.reason)"
                alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
                alert.runModal()
            }
            self.onReload?()
            self.compare()
        }
    }

    @objc private func closeWindow(_ sender: Any?) {
        window?.close()
    }
}

// MARK: - Table

extension FolderCompareWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        result?.entries.count ?? 0
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let result, row < result.entries.count, let column = tableColumn else { return nil }
        let entry = result.entries[row]

        let text: String
        let color: NSColor
        switch column.identifier.rawValue {
        case "Relative Path":
            (text, color) = (entry.relativePath, .labelColor)
        case "Left":
            (text, color) = (describe(entry.left, root: leftRoot), .secondaryLabelColor)
        case "Right":
            (text, color) = (describe(entry.right, root: rightRoot), .secondaryLabelColor)
        case "Status":
            (text, color) = (statusTitle(entry.status), statusColor(entry.status))
        default:
            (text, color) = ("", .labelColor)
        }

        let field = NSTextField(labelWithString: text)
        field.font = column.identifier.rawValue == "Relative Path"
            ? .systemFont(ofSize: NSFont.smallSystemFontSize)
            : .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = color
        field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = text
        return field
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    private func describe(_ snapshot: FolderSnapshot?, root: URL) -> String {
        guard let snapshot else { return "—" }
        if snapshot.isDirectory { return NSLocalizedString("Folder", comment: "Folder compare cell for a folder") }
        var parts = [ByteCountFormatter.string(fromByteCount: snapshot.size, countStyle: .file)]
        if let modified = snapshot.modified {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            parts.append(formatter.string(from: modified))
        }
        return parts.joined(separator: " · ")
    }

    private func statusTitle(_ status: FolderDiffStatus) -> String {
        switch status {
        case .leftOnly: return NSLocalizedString("Only left", comment: "Folder compare row status")
        case .rightOnly: return NSLocalizedString("Only right", comment: "Folder compare row status")
        case .different: return NSLocalizedString("Different", comment: "Folder compare row status")
        }
    }

    private func statusColor(_ status: FolderDiffStatus) -> NSColor {
        switch status {
        case .leftOnly, .rightOnly: return .systemBlue
        case .different: return .systemOrange
        }
    }
}
