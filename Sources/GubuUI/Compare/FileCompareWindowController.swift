import AppKit
import GubuCore

/// Side-by-side, line-by-line comparison of two files.
///
/// Rows are aligned so both sides scroll together. As in diff-so-fancy, the
/// old side of a difference is tinted red and the new side green, and inside
/// a changed line the characters that actually differ are marked stronger.
/// Arrows in the gap between the sides copy a block of differences to the
/// other file; the changes are kept in memory until that side is saved.
@MainActor
public final class FileCompareWindowController: NSWindowController, NSWindowDelegate {
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let leftPathLabel = NSTextField(labelWithString: "")
    private let rightPathLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let rescanButton = NSButton(title: NSLocalizedString("Rescan", comment: "Folder compare button"), target: nil, action: nil)
    private let leftSaveButton = NSButton()
    private let rightSaveButton = NSButton()

    private var leftURL = URL(fileURLWithPath: "/")
    private var rightURL = URL(fileURLWithPath: "/")
    private var rows: [FileComparison.Row] = []
    /// Row indexes where a block of differences starts, for Previous/Next
    /// and the arrows; the position in the list is the block's number.
    private var differenceStarts: [Int] = []
    /// The two text files with the blocks copied between them; nil for
    /// files that are not text.
    public private(set) var session: FileMergeSession?
    /// Gubu's undo history, where copied blocks and saves go.
    public weak var history: OperationHistory?
    /// The side last clicked, which ⌘S saves.
    public private(set) var focusedSide: FileComparison.Side?
    /// Counts comparisons, so a slow one that finishes late is dropped.
    private var generation = 0

    private static let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)

    public init() {
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("Compare Files", comment: "File compare window title")
        window.minSize = NSSize(width: 640, height: 360)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        TestWindowPlacement.place(window)
        super.init(window: window)
        window.delegate = self
        configureContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(left: URL, right: URL) {
        // Other files: unsaved copied blocks are saved or dropped first.
        if let session, !session.confirmDiscard(window: window) {
            window?.makeKeyAndOrderFront(nil)
            return
        }
        setFiles(left: left, right: right)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        compare()
    }

    /// Takes over a comparison with its copied blocks, e.g. from the
    /// preview areas. The caller has asked about this window's unsaved
    /// changes first (`session`).
    public func present(session newSession: FileMergeSession) {
        if let session, session !== newSession { session.close() }
        setFiles(left: newSession.leftURL, right: newSession.rightURL)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        generation += 1
        adopt(newSession)
        if let first = differenceStarts.first { reveal(row: first) }
    }

    private func setFiles(left: URL, right: URL) {
        leftURL = left
        rightURL = right
        window?.title = String(
            format: NSLocalizedString("Compare “%1$@” ↔ “%2$@”", comment: "Folder compare window title; left and right folder names"),
            left.lastPathComponent,
            right.lastPathComponent
        )
        leftPathLabel.stringValue = (left.path as NSString).abbreviatingWithTildeInPath
        leftPathLabel.toolTip = left.path
        rightPathLabel.stringValue = (right.path as NSString).abbreviatingWithTildeInPath
        rightPathLabel.toolTip = right.path
        focusedSide = nil
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        session?.confirmDiscard(window: sender) ?? true
    }

    public func windowWillClose(_ notification: Notification) {
        // Closed: the next Compare Files starts afresh.
        session?.close()
        session = nil
    }

    // MARK: - Layout

    private func configureContent() {
        guard let content = window?.contentView else { return }

        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 18
        tableView.intercellSpacing = NSSize(width: 4, height: 0)
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        addColumn("leftNumber", title: "", width: 44, resizable: false)
        addColumn("leftText", title: NSLocalizedString("Left", comment: "Folder compare column"), width: 420, resizable: true)
        addColumn("merge", title: "", width: 44, resizable: false)
        addColumn("rightNumber", title: "", width: 44, resizable: false)
        addColumn("rightText", title: NSLocalizedString("Right", comment: "Folder compare column"), width: 420, resizable: true)

        tableView.target = self
        tableView.action = #selector(tableClicked(_:))

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        for label in [leftPathLabel, rightPathLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        previousButton.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: NSLocalizedString("Previous Difference", comment: "File compare button"))
        previousButton.bezelStyle = .rounded
        previousButton.target = self
        previousButton.action = #selector(previousDifference(_:))
        previousButton.toolTip = NSLocalizedString("Jump to the previous difference", comment: "File compare tooltip")
        nextButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: NSLocalizedString("Next Difference", comment: "File compare button"))
        nextButton.bezelStyle = .rounded
        nextButton.target = self
        nextButton.action = #selector(nextDifference(_:))
        nextButton.toolTip = NSLocalizedString("Jump to the next difference", comment: "File compare tooltip")
        rescanButton.target = self
        rescanButton.action = #selector(rescan(_:))
        rescanButton.toolTip = NSLocalizedString("Read both files again and compare them", comment: "File compare tooltip")
        for (button, side) in [(leftSaveButton, FileComparison.Side.left), (rightSaveButton, .right)] {
            button.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: NSLocalizedString("Save", comment: "File compare button"))
            button.title = NSLocalizedString("Save", comment: "File compare button")
            button.imagePosition = .imageLeading
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.target = self
            button.action = side == .left ? #selector(saveLeft(_:)) : #selector(saveRight(_:))
            button.toolTip = side == .left
                ? NSLocalizedString("Save the blocks copied into the left file", comment: "File compare tooltip")
                : NSLocalizedString("Save the blocks copied into the right file", comment: "File compare tooltip")
            button.isHidden = true
            button.translatesAutoresizingMaskIntoConstraints = false
        }

        let bottomBar = NSStackView(views: [summaryLabel, NSView(), previousButton, nextButton, rescanButton])
        bottomBar.orientation = .horizontal
        bottomBar.spacing = 8
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(leftPathLabel)
        content.addSubview(rightPathLabel)
        content.addSubview(leftSaveButton)
        content.addSubview(rightSaveButton)
        content.addSubview(scrollView)
        content.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            leftPathLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            leftPathLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            leftSaveButton.leadingAnchor.constraint(equalTo: leftPathLabel.trailingAnchor, constant: 8),
            leftSaveButton.centerYAnchor.constraint(equalTo: leftPathLabel.centerYAnchor),
            leftSaveButton.trailingAnchor.constraint(lessThanOrEqualTo: content.centerXAnchor, constant: -8),
            rightPathLabel.topAnchor.constraint(equalTo: leftPathLabel.topAnchor),
            rightPathLabel.leadingAnchor.constraint(equalTo: content.centerXAnchor, constant: 8),
            rightSaveButton.leadingAnchor.constraint(equalTo: rightPathLabel.trailingAnchor, constant: 8),
            rightSaveButton.centerYAnchor.constraint(equalTo: rightPathLabel.centerYAnchor),
            rightSaveButton.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -14),

            scrollView.topAnchor.constraint(equalTo: leftPathLabel.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -8),

            bottomBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            bottomBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            bottomBar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
    }

    private func addColumn(_ identifier: String, title: String, width: CGFloat, resizable: Bool) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.title = title
        column.width = width
        column.minWidth = resizable ? 120 : width
        column.resizingMask = resizable ? [.autoresizingMask, .userResizingMask] : []
        tableView.addTableColumn(column)
    }

    // MARK: - Comparing

    private func compare() {
        let left = leftURL
        let right = rightURL
        generation += 1
        let current = generation
        session?.close()
        session = nil
        summaryLabel.stringValue = NSLocalizedString("Comparing…", comment: "Folder compare status")
        Task.detached(priority: .userInitiated) {
            // Text files load for merging; others are compared byte for byte.
            let loaded = Result { () throws -> (TextFile, TextFile)? in
                guard let leftFile = try FileComparison.loadText(left),
                      let rightFile = try FileComparison.loadText(right) else { return nil }
                return (leftFile, rightFile)
            }
            let binary: Swift.Result<FileComparison.Result, Error>? = (try? loaded.get()) == nil
                ? Result { try FileComparison.compare(left: left, right: right) }
                : nil
            let merge = (try? loaded.get()).flatMap { $0 }.map { FileMerge(left: $0.0, right: $0.1) }
            await MainActor.run { [weak self] in
                guard let self, self.generation == current else { return }
                if let merge {
                    self.adopt(FileMergeSession(left: left, right: right, merge: merge))
                    if let first = self.differenceStarts.first { self.reveal(row: first) }
                } else if let binary {
                    self.show(binary)
                } else if case .failure(let error) = loaded {
                    self.show(.failure(error))
                }
            }
        }
    }

    private func adopt(_ newSession: FileMergeSession) {
        session = newSession
        if newSession.history == nil { newSession.history = history }
        newSession.onChange = { [weak self, weak newSession] in
            guard let self, let newSession, newSession === self.session else { return }
            self.showSession()
        }
        showSession()
    }

    /// Shows the session's rows; the table stays where it is scrolled.
    private func showSession() {
        guard let session else { return }
        let merge = session.merge
        rows = merge.rows
        differenceStarts = merge.hunks.map(\.rows.lowerBound)
        let summary = merge.summary
        summaryLabel.stringValue = summary.isIdentical
            ? NSLocalizedString("The files are identical.", comment: "File compare summary")
            : String(
                format: NSLocalizedString("%1$ld changed, %2$ld only left, %3$ld only right", comment: "File compare summary: line counts"),
                summary.changed,
                summary.removed,
                summary.added
            )
        previousButton.isEnabled = !differenceStarts.isEmpty
        nextButton.isEnabled = !differenceStarts.isEmpty
        leftSaveButton.isHidden = !session.isModified(.left)
        rightSaveButton.isHidden = !session.isModified(.right)
        leftPathLabel.stringValue = (session.isModified(.left) ? "● " : "") + (leftURL.path as NSString).abbreviatingWithTildeInPath
        rightPathLabel.stringValue = (session.isModified(.right) ? "● " : "") + (rightURL.path as NSString).abbreviatingWithTildeInPath
        window?.isDocumentEdited = session.hasChanges
        tableView.reloadData()
    }

    private func show(_ result: Swift.Result<FileComparison.Result, Error>) {
        switch result {
        case .failure(let error):
            rows = []
            summaryLabel.stringValue = error.localizedDescription
        case .success(.binary(let identical, let leftSize, let rightSize)):
            rows = []
            let sizes = String(
                format: NSLocalizedString("%1$@ ↔ %2$@", comment: "File compare: left and right file size"),
                Formatting.size(Int64(leftSize)),
                Formatting.size(Int64(rightSize))
            )
            summaryLabel.stringValue = identical
                ? String(format: NSLocalizedString("The files are not text. Their contents are identical (%@).", comment: "File compare summary for binary files"), sizes)
                : String(format: NSLocalizedString("The files are not text. Their contents differ (%@).", comment: "File compare summary for binary files"), sizes)
        case .success(.text(let newRows, _)):
            rows = newRows
        }
        differenceStarts = FileComparison.hunks(in: rows).map(\.rows.lowerBound)
        previousButton.isEnabled = !differenceStarts.isEmpty
        nextButton.isEnabled = !differenceStarts.isEmpty
        leftSaveButton.isHidden = true
        rightSaveButton.isHidden = true
        window?.isDocumentEdited = false
        tableView.reloadData()
        if let first = differenceStarts.first {
            reveal(row: first)
        }
    }

    private func reveal(row: Int) {
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        // Leave a few lines of context above the difference.
        tableView.scrollRowToVisible(max(row - 3, 0))
        tableView.scrollRowToVisible(min(row + 3, rows.count - 1))
        tableView.scrollRowToVisible(row)
    }

    @objc private func nextDifference(_ sender: Any?) {
        let current = tableView.selectedRow
        let target = differenceStarts.first { $0 > current } ?? differenceStarts.first
        if let target { reveal(row: target) }
    }

    @objc private func previousDifference(_ sender: Any?) {
        let current = tableView.selectedRow < 0 ? rows.count : tableView.selectedRow
        let target = differenceStarts.last { $0 < current } ?? differenceStarts.last
        if let target { reveal(row: target) }
    }

    @objc private func rescan(_ sender: Any?) {
        if let session, !session.confirmDiscard(window: window) { return }
        compare()
    }

    @objc private func saveLeft(_ sender: Any?) {
        session?.save(.left, window: window)
    }

    @objc private func saveRight(_ sender: Any?) {
        session?.save(.right, window: window)
    }

    /// A click in a side's columns makes it the side ⌘S saves.
    @objc private func tableClicked(_ sender: Any?) {
        let column = tableView.clickedColumn
        guard column >= 0 else { return }
        switch tableView.tableColumns[column].identifier.rawValue {
        case "leftNumber", "leftText": focusedSide = .left
        case "rightNumber", "rightText": focusedSide = .right
        default: break
        }
    }

    @objc private func copyBlockRight(_ sender: NSButton) {
        session?.copyHunk(at: sender.tag, to: .right)
    }

    @objc private func copyBlockLeft(_ sender: NSButton) {
        session?.copyHunk(at: sender.tag, to: .left)
    }

    /// The arrows of the first row of a block: → copies it into the right
    /// file, ← into the left one. Off, with the reason, for a read-only file.
    private func mergeButtons(forRow row: Int) -> NSView? {
        guard let session, let hunk = differenceStarts.firstIndex(of: row) else { return nil }
        func button(_ symbol: String, label: String, tip: String, target side: FileComparison.Side, action: Selector) -> NSButton {
            let button = NSButton()
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.isBordered = false
            button.bezelStyle = .texturedRounded
            button.contentTintColor = .controlAccentColor
            button.tag = hunk
            button.target = self
            button.action = action
            if let reason = session.blockedReason(into: side) {
                button.isEnabled = false
                button.toolTip = reason
            } else {
                button.toolTip = tip
            }
            return button
        }
        let toRight = button("arrow.right.circle.fill",
                             label: NSLocalizedString("Copy Block to the Right", comment: "Compare arrow accessibility label"),
                             tip: NSLocalizedString("Copy this block into the right file, replacing what is there", comment: "File compare tooltip"),
                             target: .right, action: #selector(copyBlockRight(_:)))
        let toLeft = button("arrow.left.circle.fill",
                            label: NSLocalizedString("Copy Block to the Left", comment: "Compare arrow accessibility label"),
                            tip: NSLocalizedString("Copy this block into the left file, replacing what is there", comment: "File compare tooltip"),
                            target: .left, action: #selector(copyBlockLeft(_:)))
        let stack = NSStackView(views: [toLeft, toRight])
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsetsZero
        return stack
    }
}

extension FileCompareWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = DiffRowView()
        view.kind = row < rows.count ? rows[row].kind : .same
        // The right half starts in the middle of the gap with the arrows.
        let gapColumn = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("merge"))
        view.splitX = gapColumn >= 0 ? tableView.rect(ofColumn: gapColumn).midX : tableView.bounds.midX
        return view
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, row < rows.count else { return nil }
        let identifier = column.identifier
        if identifier.rawValue == "merge" { return mergeButtons(forRow: row) }
        let field: NSTextField
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField {
            field = reused
        } else {
            field = NSTextField(labelWithString: "")
            field.identifier = identifier
            field.font = Self.font
            field.lineBreakMode = .byClipping
            field.cell?.truncatesLastVisibleLine = false
        }
        let entry = rows[row]
        switch identifier.rawValue {
        case "leftNumber":
            field.stringValue = entry.leftNumber.map(String.init) ?? ""
            field.alignment = .right
            field.textColor = .tertiaryLabelColor
        case "rightNumber":
            field.stringValue = entry.rightNumber.map(String.init) ?? ""
            field.alignment = .right
            field.textColor = .tertiaryLabelColor
        case "leftText":
            field.textColor = .labelColor
            field.attributedStringValue = Self.text(entry.leftText, other: entry.rightText, isOld: true, kind: entry.kind)
        default:
            field.textColor = .labelColor
            field.attributedStringValue = Self.text(entry.rightText, other: entry.leftText, isOld: false, kind: entry.kind)
        }
        return field
    }

    /// One side of a row; in changed rows the differing characters get a
    /// stronger red (old) or green (new) background.
    private static func text(_ line: String?, other: String?, isOld: Bool, kind: FileComparison.RowKind) -> NSAttributedString {
        let raw = line ?? ""
        let attributed = NSMutableAttributedString(
            string: visible(raw),
            attributes: [.font: font, .foregroundColor: NSColor.labelColor]
        )
        guard kind == .changed, let other else { return attributed }
        let spans = isOld
            ? FileComparison.changedSpans(old: raw, new: other).old
            : FileComparison.changedSpans(old: other, new: raw).new
        guard !spans.isEmpty else { return attributed }

        // Offsets are in characters of the raw line; tabs widen to 4 spaces.
        let characters = Array(raw)
        let start = characters[..<spans.lowerBound].reduce(0) { $0 + ($1 == "\t" ? 4 : $1.utf16.count) }
        let length = characters[spans].reduce(0) { $0 + ($1 == "\t" ? 4 : $1.utf16.count) }
        let color = isOld ? NSColor.systemRed : NSColor.systemGreen
        attributed.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.45), range: NSRange(location: start, length: length))
        return attributed
    }

    /// Tabs are expanded so columns line up in the label.
    private static func visible(_ text: String?) -> String {
        (text ?? "").replacingOccurrences(of: "\t", with: "    ")
    }
}

/// Tints a row by its diff kind.
private final class DiffRowView: NSTableRowView {
    var kind: FileComparison.RowKind = .same
    /// Where the right file's half of the row begins.
    var splitX: CGFloat = 0

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        let red = NSColor.systemRed.withAlphaComponent(0.14)
        let green = NSColor.systemGreen.withAlphaComponent(0.14)
        var left = bounds
        left.size.width = splitX
        var right = bounds
        right.origin.x = splitX
        right.size.width = bounds.width - splitX
        switch kind {
        case .same:
            break
        case .changed:
            red.setFill()
            left.fill()
            green.setFill()
            right.fill()
        case .removed:
            red.setFill()
            left.fill()
        case .added:
            green.setFill()
            right.fill()
        }
    }
}
