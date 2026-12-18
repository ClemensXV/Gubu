import AppKit
import GubuCore

/// Side-by-side, line-by-line comparison of two files.
///
/// Rows are aligned so both sides scroll together. As in diff-so-fancy, the
/// old side of a difference is tinted red and the new side green, and inside
/// a changed line the characters that actually differ are marked stronger.
@MainActor
public final class FileCompareWindowController: NSWindowController {
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let leftPathLabel = NSTextField(labelWithString: "")
    private let rightPathLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let rescanButton = NSButton(title: NSLocalizedString("Rescan", comment: "Folder compare button"), target: nil, action: nil)

    private var leftURL = URL(fileURLWithPath: "/")
    private var rightURL = URL(fileURLWithPath: "/")
    private var rows: [FileComparison.Row] = []
    /// Row indexes where a block of differences starts, for Previous/Next.
    private var differenceStarts: [Int] = []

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
        configureContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(left: URL, right: URL) {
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
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        compare()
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
        addColumn("rightNumber", title: "", width: 44, resizable: false)
        addColumn("rightText", title: NSLocalizedString("Right", comment: "Folder compare column"), width: 420, resizable: true)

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

        let bottomBar = NSStackView(views: [summaryLabel, NSView(), previousButton, nextButton, rescanButton])
        bottomBar.orientation = .horizontal
        bottomBar.spacing = 8
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(leftPathLabel)
        content.addSubview(rightPathLabel)
        content.addSubview(scrollView)
        content.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            leftPathLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            leftPathLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            leftPathLabel.trailingAnchor.constraint(lessThanOrEqualTo: content.centerXAnchor, constant: -8),
            rightPathLabel.topAnchor.constraint(equalTo: leftPathLabel.topAnchor),
            rightPathLabel.leadingAnchor.constraint(equalTo: content.centerXAnchor, constant: 8),
            rightPathLabel.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -14),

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
        summaryLabel.stringValue = NSLocalizedString("Comparing…", comment: "Folder compare status")
        Task.detached(priority: .userInitiated) {
            let result = Result { try FileComparison.compare(left: left, right: right) }
            await MainActor.run { [weak self] in self?.show(result) }
        }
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
        case .success(.text(let newRows, let summary)):
            rows = newRows
            summaryLabel.stringValue = summary.isIdentical
                ? NSLocalizedString("The files are identical.", comment: "File compare summary")
                : String(
                    format: NSLocalizedString("%1$ld changed, %2$ld only left, %3$ld only right", comment: "File compare summary: line counts"),
                    summary.changed,
                    summary.removed,
                    summary.added
                )
        }
        differenceStarts = rows.indices.filter { index in
            rows[index].kind != .same && (index == 0 || rows[index - 1].kind == .same)
        }
        previousButton.isEnabled = !differenceStarts.isEmpty
        nextButton.isEnabled = !differenceStarts.isEmpty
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
        compare()
    }
}

extension FileCompareWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = DiffRowView()
        view.kind = row < rows.count ? rows[row].kind : .same
        // The right half starts at the right line-number column.
        let rightColumn = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("rightNumber"))
        view.splitX = rightColumn >= 0 ? tableView.rect(ofColumn: rightColumn).minX - 2 : tableView.bounds.midX
        return view
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, row < rows.count else { return nil }
        let identifier = column.identifier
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
