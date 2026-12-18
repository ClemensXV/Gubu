import AppKit
import GubuCore

/// One command as the palette lists it.
public struct CommandPaletteItem {
    public let id: String
    /// The command's own name ("New Folder").
    public let name: String
    /// The menu it is in ("File").
    public let menu: String
    public let keys: [KeyboardShortcut]
    public let isEnabled: Bool

    public init(id: String, name: String, menu: String, keys: [KeyboardShortcut], isEnabled: Bool) {
        self.id = id
        self.name = name
        self.menu = menu
        self.keys = keys
        self.isEnabled = isEnabled
    }
}

/// A panel that takes the keyboard without a title bar.
private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The command palette: type a few letters of any menu command and run it
/// with Return. It floats over the top of the window it was opened from
/// and goes away with Escape, a click elsewhere, or once a command runs.
@MainActor
public final class CommandPaletteController: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    /// Runs the command with this ID. Called after the palette has closed,
    /// so the command finds the window as it was before.
    public var onRun: ((String) -> Void)?

    private let panel: PalettePanel
    private let field = NSTextField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: NSLocalizedString("No matching command", comment: "Command palette: nothing found"))
    private var items: [CommandPaletteItem] = []
    private var shown: [CommandPaletteItem] = []
    private weak var parent: NSWindow?

    private static let width: CGFloat = 560
    private static let rowHeight: CGFloat = 28
    private static let fieldHeight: CGFloat = 46
    private static let visibleRows = 10

    /// The commands run last, newest first, shown on top while nothing is typed.
    private static let recentKey = "Gubu.commandPalette.recent"
    private static var recent: [String] {
        get { UserDefaults.standard.stringArray(forKey: recentKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(8)), forKey: recentKey) }
    }

    public override init() {
        let height = Self.fieldHeight + CGFloat(Self.visibleRows) * Self.rowHeight + 8
        panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: height),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        // A test run keeps the app in the background, and still shows it.
        panel.hidesOnDeactivate = !TestWindowPlacement.isActive
        panel.delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.setAccessibilityLabel(NSLocalizedString("Command Palette", comment: "Accessibility label of the command palette"))

        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.blendingMode = .behindWindow
        panel.contentView = background

        field.placeholderString = NSLocalizedString("Search commands", comment: "Command palette placeholder")
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.toolTip = NSLocalizedString("Type part of a command's name. ↑ and ↓ choose, Return runs it, Escape closes.", comment: "Command palette tooltip")
        field.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: .init("Command"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = Self.rowHeight
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))
        tableView.refusesFirstResponder = true

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        for view in [field, separator, scrollView, emptyLabel] as [NSView] { background.addSubview(view) }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),

            separator.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.fieldHeight),
            separator.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: background.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -4),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 18)
        ])
    }

    public var isShown: Bool { panel.isVisible }

    /// Shows the palette over the upper part of a window, or closes it if
    /// it is open already.
    public func toggle(over window: NSWindow, items: [CommandPaletteItem]) {
        if panel.isVisible {
            close()
            return
        }
        self.items = items
        parent = window
        field.stringValue = ""
        applyFilter()

        let size = panel.frame.size
        let frame = window.frame
        let origin = NSPoint(
            x: frame.midX - size.width / 2,
            y: max(frame.maxY - size.height - min(90, frame.height * 0.15), frame.minY)
        )
        panel.setFrameOrigin(origin)
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    public func close() {
        guard panel.isVisible else { return }
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        parent?.makeKey()
    }

    /// The commands the palette lists for a query, best first. With nothing
    /// typed, the commands run last come first, then all in menu order.
    public static func filtered(_ items: [CommandPaletteItem], query: String, recent: [String]) -> [CommandPaletteItem] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            let first = recent.compactMap { id in items.first { $0.id == id } }
            return first + items.filter { !recent.contains($0.id) }
        }
        return CommandMatcher.rank(items, query: query, name: \.name, menu: \.menu)
    }

    private func applyFilter() {
        shown = Self.filtered(items, query: field.stringValue, recent: Self.recent)
        tableView.reloadData()
        emptyLabel.isHidden = !shown.isEmpty
        select(row: shown.firstIndex(where: \.isEnabled) ?? 0)
    }

    private func select(row: Int) {
        guard !shown.isEmpty else { return }
        let row = min(max(row, 0), shown.count - 1)
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    private func runSelected() {
        let row = tableView.selectedRow
        guard row >= 0, row < shown.count else { return }
        let item = shown[row]
        guard item.isEnabled else {
            NSSound.beep()
            return
        }
        Self.recent = [item.id] + Self.recent.filter { $0 != item.id }
        close()
        // The window gets the keyboard back first: commands look at what
        // has it (a text field, the terminal, the file list).
        let run = onRun
        DispatchQueue.main.async { run?(item.id) }
    }

    @objc private func rowClicked(_ sender: Any?) {
        guard tableView.clickedRow >= 0 else { return }
        select(row: tableView.clickedRow)
        runSelected()
    }

    // MARK: - Tests

    /// The palette's content, for a picture of it.
    public var testContentView: NSView? { panel.contentView }

    /// Types a query as the keyboard would.
    public func testType(_ text: String) {
        field.stringValue = text
        applyFilter()
    }

    /// What the palette lists now, best first.
    public var testShownNames: [String] { shown.map(\.name) }

    /// Presses Return.
    public func testRun() { runSelected() }

    // MARK: - Typing

    public func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            select(row: tableView.selectedRow + 1)
        case #selector(NSResponder.moveUp(_:)):
            select(row: tableView.selectedRow - 1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)):
            select(row: tableView.selectedRow + Self.visibleRows)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)):
            select(row: tableView.selectedRow - Self.visibleRows)
        case #selector(NSResponder.insertNewline(_:)):
            runSelected()
        case #selector(NSResponder.cancelOperation(_:)):
            close()
        default:
            return false
        }
        return true
    }

    public func windowDidResignKey(_ notification: Notification) {
        close()
    }

    // MARK: - Table

    public func numberOfRows(in tableView: NSTableView) -> Int {
        shown.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < shown.count else { return nil }
        let item = shown[row]

        let name = NSTextField(labelWithString: item.name)
        name.font = .systemFont(ofSize: NSFont.systemFontSize)
        name.textColor = item.isEnabled ? .labelColor : .tertiaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let menu = NSTextField(labelWithString: item.menu)
        menu.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        menu.textColor = item.isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
        menu.lineBreakMode = .byTruncatingTail
        menu.setContentCompressionResistancePriority(.init(100), for: .horizontal)

        let keys = NSTextField(labelWithString: item.keys.map { ShortcutFormatting.displayString(for: $0) }.joined(separator: "  "))
        keys.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        keys.textColor = item.isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
        keys.setContentCompressionResistancePriority(.required, for: .horizontal)
        keys.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [name, menu, spacer, keys])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .firstBaseline
        row.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        if !item.isEnabled {
            row.toolTip = NSLocalizedString("Not available right now", comment: "Command palette: tooltip of a command that cannot run")
        }

        let cell = NSTableCellView()
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}
