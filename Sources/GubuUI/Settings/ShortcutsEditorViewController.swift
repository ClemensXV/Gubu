import AppKit
import GubuCore
import UniformTypeIdentifiers

/// Formats and captures menu shortcuts.
@MainActor
public enum ShortcutFormatting {
    /// The key macOS makes of a menu key on the keyboard layout in use: ⌘[
    /// is ⌘Ö on a German one, where [ needs ⌥.
    public static func localized(_ shortcut: KeyboardShortcut) -> KeyboardShortcut {
        if let known = localizedKeys[shortcut] { return known }
        final class Nothing: NSObject { @objc func run(_ sender: Any?) {} }
        let nothing = Nothing()
        let item = NSMenuItem(title: "", action: #selector(Nothing.run(_:)), keyEquivalent: shortcut.key)
        item.target = nothing
        item.keyEquivalentModifierMask = shortcut.modifiers.eventFlags
        let menu = NSMenu()
        menu.addItem(item)
        // macOS translates a menu's keys when it is first asked for one.
        if let press = CGEvent(keyboardEventSource: nil, virtualKey: 38, keyDown: true) {
            press.flags = .maskCommand
            if let event = NSEvent(cgEvent: press) { _ = menu.performKeyEquivalent(with: event) }
        }
        let result = item.keyEquivalent.isEmpty
            ? shortcut
            : KeyboardShortcut(key: item.keyEquivalent, modifiers: ShortcutModifiers(flags: item.keyEquivalentModifierMask))
        localizedKeys[shortcut] = result
        return result
    }

    private static var localizedKeys: [KeyboardShortcut: KeyboardShortcut] = [:]

    /// Another keyboard layout was chosen.
    public static func forgetLocalizedKeys() {
        localizedKeys = [:]
    }

    static func displayString(for shortcut: KeyboardShortcut?) -> String {
        guard let shortcut else { return "—" }
        var text = ""
        if shortcut.modifiers.contains(.control) { text += "⌃" }
        if shortcut.modifiers.contains(.option) { text += "⌥" }
        if shortcut.modifiers.contains(.shift) { text += "⇧" }
        if shortcut.modifiers.contains(.command) { text += "⌘" }
        return text + keyName(shortcut.key)
    }

    private static func keyName(_ key: String) -> String {
        if let function = functionKeyNames[key] { return function }
        switch key {
        case "\r": return "↩"
        case "\u{8}": return "⌫"
        case ShortcutKey.forwardDelete: return "⌦"
        case ShortcutKey.upArrow: return "↑"
        case ShortcutKey.downArrow: return "↓"
        case ShortcutKey.leftArrow: return "←"
        case ShortcutKey.rightArrow: return "→"
        case "\u{F729}": return "↖"
        case "\u{F72B}": return "↘"
        case "\u{F72C}": return "⇞"
        case "\u{F72D}": return "⇟"
        case "\t": return "⇥"
        case " ": return NSLocalizedString("Space", comment: "Name of the space bar in a shortcut")
        case "\u{1b}": return "⎋"
        case "ß": return key // uppercased it would be SS
        default: return key.uppercased()
        }
    }

    private static let functionKeyNames: [String: String] = [
        ShortcutKey.f1: "F1", ShortcutKey.f2: "F2", ShortcutKey.f3: "F3",
        ShortcutKey.f4: "F4", ShortcutKey.f5: "F5", ShortcutKey.f6: "F6",
        ShortcutKey.f7: "F7", ShortcutKey.f8: "F8", ShortcutKey.f9: "F9",
        ShortcutKey.f10: "F10", ShortcutKey.f11: "F11", ShortcutKey.f12: "F12"
    ]

    private static let functionKeyCodes: [UInt16: String] = [
        122: ShortcutKey.f1, 120: ShortcutKey.f2, 99: ShortcutKey.f3,
        118: ShortcutKey.f4, 96: ShortcutKey.f5, 97: ShortcutKey.f6,
        98: ShortcutKey.f7, 100: ShortcutKey.f8, 101: ShortcutKey.f9,
        109: ShortcutKey.f10, 103: ShortcutKey.f11, 111: ShortcutKey.f12
    ]

    /// Converts a key event into a menu shortcut, or `nil` for a modifier-only
    /// or unsupported key.
    static func shortcut(from event: NSEvent) -> KeyboardShortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: ShortcutModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }

        let key: String
        switch event.keyCode {
        case 36, 76: key = "\r"
        case 48: key = "\t"
        case 49: key = " "
        case 51: key = "\u{8}"
        case 117: key = ShortcutKey.forwardDelete
        case 53: return nil
        default:
            if let function = functionKeyCodes[event.keyCode] {
                key = function
            } else if let typed = ShortcutKey.recorded(
                typed: event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers, code: event.keyCode
            ) {
                key = typed
            } else {
                return nil
            }
        }

        // Bare letters would swallow typing everywhere; Return and Delete are
        // useful without modifiers, as in the default Rename shortcut.
        if modifiers.isEmpty,
           key != "\r",
           key != "\u{8}",
           key != ShortcutKey.forwardDelete,
           !ShortcutKey.isFunctionKey(key) {
            return nil
        }
        return KeyboardShortcut(key: key, modifiers: modifiers)
    }
}

extension ShortcutModifiers {
    public init(flags: NSEvent.ModifierFlags) {
        var value: ShortcutModifiers = []
        if flags.contains(.command) { value.insert(.command) }
        if flags.contains(.shift) { value.insert(.shift) }
        if flags.contains(.option) { value.insert(.option) }
        if flags.contains(.control) { value.insert(.control) }
        self = value
    }

    public var eventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.option) { flags.insert(.option) }
        if contains(.control) { flags.insert(.control) }
        return flags
    }
}

/// A tiny first-responder view used inside the shortcut sheet.
private final class ShortcutRecorderView: NSView {
    private let label = NSTextField(labelWithString: NSLocalizedString("Press a key combination", comment: "Shortcut recorder placeholder"))
    private(set) var captured: KeyboardShortcut?
    var onCapture: ((KeyboardShortcut) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        toolTip = NSLocalizedString("Press the new shortcut here; Escape cancels", comment: "Shortcut recorder tooltip")

        label.alignment = .center
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func keyDown(with event: NSEvent) {
        handle(event)
    }

    /// Called from the modal alert's local key monitor.
    func handle(_ event: NSEvent) {
        guard let shortcut = ShortcutFormatting.shortcut(from: event) else {
            NSSound.beep()
            return
        }
        captured = shortcut
        label.stringValue = ShortcutFormatting.displayString(for: shortcut)
        label.textColor = .labelColor
        onCapture?(shortcut)
    }
}

/// One menu command as the shortcut window lists it.
public struct ShortcutEntry: Sendable {
    public let id: String
    public let title: String
    public let builtIn: KeyboardShortcut?

    public init(id: String, title: String, builtIn: KeyboardShortcut?) {
        self.id = id
        self.title = title
        self.builtIn = builtIn
    }
}

/// Lists every menu command, edits its key, and keeps layouts under names.
/// It is the Keyboard tab of the Settings window.
@MainActor
public final class ShortcutsEditorViewController: NSViewController, NSSearchFieldDelegate {
    public var onChange: (() -> Void)?
    /// Supplies the menu commands, in menu order.
    public var entries: (() -> [ShortcutEntry])?

    private let store: ShortcutStore
    private let layoutPopup = NSPopUpButton()
    private let saveAsButton = NSButton()
    private let renameButton = NSButton()
    private let deleteButton = NSButton()
    private let importButton = NSButton()
    private let exportButton = NSButton()
    private let layoutDescription = NSTextField(wrappingLabelWithString: "")
    /// What ⌥ with a digit does; Classic Commander layouts only.
    private let numberKeysPopup = NSPopUpButton()
    private let numberKeysRow = NSStackView()
    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private var allEntries: [ShortcutEntry] = []
    private var shown: [ShortcutEntry] = []
    /// The keys every command has now, each key with one command only.
    private var resolved: [String: [KeyboardShortcut]] = [:]

    /// The tab is wider than the others: the layout row holds six controls.
    static let size = NSSize(width: 780, height: 560)

    public init(store: ShortcutStore = ShortcutStore()) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = NSLocalizedString("Keyboard", comment: "Settings tab")
    }

    public override func loadView() {
        let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
        view = content
        preferredContentSize = Self.size
        configureContent(in: content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the layout in use again, after it was changed from outside.
    public func refresh() {
        guard isViewLoaded, view.window?.isVisible == true else { return }
        reloadAll()
    }

    /// Reads the commands and keys again; called when the tab is shown.
    public func reload() {
        _ = view
        reloadAll()
    }

    // MARK: - Layout

    private func configureContent(in content: NSView) {

        let layoutLabel = NSTextField(labelWithString: NSLocalizedString("Layout:", comment: "Shortcuts window label before the layout menu"))
        layoutLabel.textColor = .secondaryLabelColor
        layoutLabel.toolTip = NSLocalizedString("A layout is a complete set of keys. Ready-made ones come with Gubu; your own are saved under a name.", comment: "Shortcuts window tooltip")

        layoutPopup.target = self
        layoutPopup.action = #selector(layoutChanged(_:))
        layoutPopup.toolTip = NSLocalizedString("Choose a ready-made layout or one you saved", comment: "Shortcuts window tooltip")

        for (button, title, tip, action) in [
            (saveAsButton, NSLocalizedString("Save As…", comment: "Shortcuts window button"),
             NSLocalizedString("Save the keys shown here as a layout with its own name", comment: "Shortcuts window tooltip"), #selector(saveLayoutAs(_:))),
            (renameButton, NSLocalizedString("Rename…", comment: "Shortcuts window button"),
             NSLocalizedString("Give the saved layout another name", comment: "Shortcuts window tooltip"), #selector(renameLayout(_:))),
            (deleteButton, NSLocalizedString("Delete", comment: "Shortcuts window button"),
             NSLocalizedString("Delete your layout and go back to the one it is based on", comment: "Shortcuts window tooltip"), #selector(deleteLayout(_:))),
            (importButton, NSLocalizedString("Import…", comment: "Shortcuts window button"),
             NSLocalizedString("Add a layout from a file and use it", comment: "Shortcuts window tooltip"), #selector(importLayout(_:))),
            (exportButton, NSLocalizedString("Export…", comment: "Shortcuts window button"),
             NSLocalizedString("Save the layout in use as a file, to keep it or use it on another Mac", comment: "Shortcuts window tooltip"), #selector(exportLayout(_:)))
        ] {
            button.title = title
            button.toolTip = tip
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            button.controlSize = .small
        }

        let layoutRow = NSStackView(views: [layoutLabel, layoutPopup, saveAsButton, renameButton, deleteButton, importButton, exportButton])
        layoutRow.orientation = .horizontal
        layoutRow.spacing = 8
        layoutRow.translatesAutoresizingMaskIntoConstraints = false
        // A long name gives way to the buttons beside it.
        layoutPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        layoutDescription.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        layoutDescription.textColor = .secondaryLabelColor
        let numberKeysLabel = NSTextField(labelWithString: NSLocalizedString("⌥ with a digit:", comment: "Settings label before a menu, Keyboard tab"))
        for (use, title) in [
            (NumberKeys.Use.functionKeys, NSLocalizedString("Function key, without fn", comment: "Settings menu item: what ⌥ with a digit does")),
            (.tabs, NSLocalizedString("Go to the tab of that number", comment: "Settings menu item: what ⌥ with a digit does")),
            (.off, NSLocalizedString("Nothing", comment: "Settings menu item: what ⌥ with a digit does"))
        ] {
            numberKeysPopup.addItem(withTitle: title)
            numberKeysPopup.lastItem?.representedObject = use.rawValue
        }
        numberKeysPopup.target = self
        numberKeysPopup.action = #selector(numberKeysChanged(_:))
        numberKeysPopup.toolTip = NSLocalizedString("Function key: ⌥3 is F3, ⌥5 is F5, ⌥0 is F10; with ⌘ as well it is the key with ⌥ (⌥⌘7 is ⌥F7). The function keys go on working.\n\nTab: ⌥1 to ⌥9 go to the first to ninth tab of the active side, ⌥0 to the last.\n\nNot while you type text, and not in a terminal.", comment: "Settings tooltip, Keyboard tab")
        numberKeysRow.setViews([numberKeysLabel, numberKeysPopup], in: .leading)
        numberKeysRow.spacing = 8
        // A hidden row takes no room in a stack.
        let descriptionStack = NSStackView(views: [layoutDescription, numberKeysRow])
        descriptionStack.orientation = .vertical
        descriptionStack.alignment = .leading
        descriptionStack.spacing = 6
        descriptionStack.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = NSLocalizedString("Search commands or keys", comment: "Shortcuts window search placeholder")
        searchField.toolTip = NSLocalizedString("Show only commands whose name or key contains this text", comment: "Shortcuts window tooltip")
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 22
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.style = .inset
        tableView.target = self
        tableView.doubleAction = #selector(changeShortcut(_:))

        let commandColumn = NSTableColumn(identifier: .init("Command"))
        commandColumn.title = NSLocalizedString("Command", comment: "Shortcuts table column title")
        commandColumn.width = 340
        commandColumn.headerToolTip = NSLocalizedString("Where the command is in the menu bar", comment: "Shortcuts window tooltip")
        tableView.addTableColumn(commandColumn)

        let shortcutColumn = NSTableColumn(identifier: .init("Shortcut"))
        shortcutColumn.title = NSLocalizedString("Shortcut", comment: "Shortcuts table column title")
        shortcutColumn.width = 110
        shortcutColumn.headerToolTip = NSLocalizedString("The key shown in the menu. Bold keys were changed in this layout.", comment: "Shortcuts window tooltip")
        tableView.addTableColumn(shortcutColumn)

        let secondColumn = NSTableColumn(identifier: .init("Second"))
        secondColumn.title = NSLocalizedString("Second Key", comment: "Shortcuts table column title")
        secondColumn.width = 110
        secondColumn.headerToolTip = NSLocalizedString("Another key that does the same. It works like the first but is not shown in the menu.", comment: "Shortcuts window tooltip")
        tableView.addTableColumn(secondColumn)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let changeButton = NSButton(title: NSLocalizedString("Change…", comment: "Shortcuts window button"), target: self, action: #selector(changeShortcut(_:)))
        let secondButton = NSButton(title: NSLocalizedString("Second Key…", comment: "Shortcuts window button"), target: self, action: #selector(changeSecondShortcut(_:)))
        let removeButton = NSButton(title: NSLocalizedString("Remove", comment: "Shortcuts window button: clear a shortcut"), target: self, action: #selector(removeShortcut(_:)))
        let resetButton = NSButton(title: NSLocalizedString("Reset", comment: "Shortcuts window button: one command back to its default"), target: self, action: #selector(resetShortcut(_:)))
        let restoreButton = NSButton(title: NSLocalizedString("Reset All", comment: "Shortcuts window button"), target: self, action: #selector(restoreDefaults(_:)))
        for button in [changeButton, secondButton, removeButton, resetButton, restoreButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        changeButton.toolTip = NSLocalizedString("Record a new shortcut for the selected command", comment: "Shortcuts window tooltip")
        secondButton.toolTip = NSLocalizedString("Record a second key for the selected command", comment: "Shortcuts window tooltip")
        removeButton.toolTip = NSLocalizedString("Remove both keys from the selected command", comment: "Shortcuts window tooltip")
        resetButton.toolTip = NSLocalizedString("Give the selected command its default key again", comment: "Shortcuts window tooltip")
        restoreButton.toolTip = NSLocalizedString("Give every command its default key again", comment: "Shortcuts window tooltip")

        let hint = NSTextField(labelWithString: NSLocalizedString("Double-click a key to record a new one.", comment: "Shortcuts window hint"))
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor

        let bottomRow = NSStackView(views: [hint, NSView(), changeButton, secondButton, removeButton, resetButton, restoreButton])
        bottomRow.orientation = .horizontal
        bottomRow.spacing = 8
        bottomRow.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(layoutRow)
        content.addSubview(descriptionStack)
        content.addSubview(searchField)
        content.addSubview(scrollView)
        content.addSubview(bottomRow)

        NSLayoutConstraint.activate([
            layoutRow.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            layoutRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            layoutRow.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -12),

            descriptionStack.topAnchor.constraint(equalTo: layoutRow.bottomAnchor, constant: 6),
            descriptionStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            descriptionStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),

            searchField.topAnchor.constraint(equalTo: descriptionStack.bottomAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomRow.topAnchor, constant: -8),

            bottomRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bottomRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bottomRow.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)
        ])
    }

    @objc private func numberKeysChanged(_ sender: NSPopUpButton) {
        guard let use = (sender.selectedItem?.representedObject as? String).flatMap(NumberKeys.Use.init) else { return }
        NumberKeys.setUse(use)
    }

    // MARK: - State

    private func reloadAll() {
        allEntries = entries?() ?? []
        rebuildLayoutPopup()
        applyFilter()
    }

    private func keys(_ entry: ShortcutEntry) -> [KeyboardShortcut] {
        resolved[entry.id] ?? []
    }

    private func rebuildLayoutPopup() {
        layoutPopup.removeAllItems()
        let active = store.activeLayoutName
        for preset in ShortcutPreset.allCases {
            layoutPopup.addItem(withTitle: preset.title)
            layoutPopup.lastItem?.representedObject = "preset:" + preset.rawValue
            layoutPopup.lastItem?.toolTip = preset.detail
            if #available(macOS 14.4, *) { layoutPopup.lastItem?.subtitle = preset.summary }
        }
        let names = store.layoutNames
        if !names.isEmpty {
            layoutPopup.menu?.addItem(.separator())
            for name in names {
                layoutPopup.addItem(withTitle: name)
                layoutPopup.lastItem?.representedObject = "layout:" + name
                layoutPopup.lastItem?.toolTip = NSLocalizedString("A layout you saved", comment: "Shortcuts window tooltip")
            }
        }
        if let active, let index = layoutPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == "layout:" + active }) {
            layoutPopup.selectItem(at: index)
        } else {
            layoutPopup.selectItem(at: ShortcutPreset.allCases.firstIndex(of: store.preset) ?? 0)
        }
        numberKeysRow.isHidden = !store.preset.isCommander
        let use = NumberKeys.use().rawValue
        numberKeysPopup.select(numberKeysPopup.itemArray.first { $0.representedObject as? String == use })
        renameButton.isEnabled = active != nil
        deleteButton.isEnabled = active != nil

        if let active {
            layoutDescription.stringValue = String(
                format: NSLocalizedString("Your layout “%@”, based on “%@”. Changes are saved into it right away.", comment: "Shortcuts window description; layout name, preset name"),
                active, store.preset.title
            )
        } else {
            layoutDescription.stringValue = store.preset.detail + " "
                + NSLocalizedString("Change a key, and Gubu makes a copy of your own; this layout stays as it is.", comment: "Shortcuts window description")
        }
    }

    private func applyFilter() {
        resolved = store.resolvedKeys(for: allEntries.map { ($0.id, $0.builtIn) })
        let query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        shown = query.isEmpty ? allEntries : allEntries.filter { entry in
            entry.title.localizedCaseInsensitiveContains(query)
                || keys(entry).contains { ShortcutFormatting.displayString(for: $0).localizedCaseInsensitiveContains(query) }
        }
        tableView.reloadData()
    }

    public func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    private func changed() {
        rebuildLayoutPopup()
        applyFilter()
        onChange?()
    }

    private var selectedEntry: ShortcutEntry? {
        let row = tableView.selectedRow
        guard row >= 0, row < shown.count else { return nil }
        return shown[row]
    }

    // MARK: - Layouts

    @objc private func layoutChanged(_ sender: NSPopUpButton) {
        guard let tag = sender.selectedItem?.representedObject as? String else { return }
        if tag.hasPrefix("preset:"), let preset = ShortcutPreset(rawValue: String(tag.dropFirst(7))) {
            store.setPreset(preset)
        } else if tag.hasPrefix("layout:") {
            store.useLayout(named: String(tag.dropFirst(7)))
        }
        changed()
    }

    /// Asks for a layout's name until it is one that can be used. The names
    /// of the ready-made layouts cannot, nor those in `taken`.
    private func askForName(title: String, text: String = "", initial: String, taken: [String] = []) -> String? {
        var text = text
        var initial = initial
        while true {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = text
            // Wide enough for “Copy of” and the longest ready-made name; a
            // longer one scrolls instead of going on in a second line.
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
            field.usesSingleLineMode = true
            field.cell?.wraps = false
            field.cell?.isScrollable = true
            field.stringValue = initial
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: NSLocalizedString("Save", comment: "Alert button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
            #if DEBUG
            testNameAsked?(alert, field)
            #endif
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            guard taken.contains(name) || ShortcutPreset.allCases.contains(where: { $0.title == name }) else { return name }
            text = String(format: NSLocalizedString("There is already a layout named “%@”. Choose another name.", comment: "Alert text; layout name"), name)
            initial = name
        }
    }

    /// Changes keys. The first change to a ready-made layout goes into a
    /// copy of it, which gets its name here; Cancel takes the change back.
    private func edit(_ change: () -> Void) {
        let before = store.activeLayoutName
        let original = store.preset.title
        change()
        if before == nil, let copy = store.activeLayoutName {
            if let name = askForName(
                title: NSLocalizedString("Save your keys as a copy", comment: "Alert title, after the first change to a ready-made shortcut layout"),
                text: String(format: NSLocalizedString("“%@” stays as it is, and you can go back to it at any time. What should your copy be called?", comment: "Alert text; name of a ready-made shortcut layout"), original),
                initial: copy, taken: store.layoutNames.filter { $0 != copy }
            ) {
                store.renameLayout(copy, to: name)
            } else {
                store.deleteLayout(named: copy)
            }
        }
        changed()
    }

    @objc private func saveLayoutAs(_ sender: Any?) {
        guard let name = askForName(
            title: NSLocalizedString("Save Layout As", comment: "Alert title"),
            initial: store.activeLayoutName ?? NSLocalizedString("My Shortcuts", comment: "Default name for a saved shortcut layout")
        ) else { return }
        if store.layoutNames.contains(name), name != store.activeLayoutName {
            let alert = NSAlert()
            alert.messageText = String(format: NSLocalizedString("Replace the layout “%@”?", comment: "Alert title; layout name"), name)
            alert.addButton(withTitle: NSLocalizedString("Replace", comment: "Alert button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        store.saveLayout(named: name)
        changed()
    }

    @objc private func renameLayout(_ sender: Any?) {
        guard let active = store.activeLayoutName,
              let name = askForName(title: NSLocalizedString("Rename Layout", comment: "Alert title"), initial: active,
                                    taken: store.layoutNames.filter { $0 != active }) else { return }
        store.renameLayout(active, to: name)
        changed()
    }

    @objc private func deleteLayout(_ sender: Any?) {
        guard let active = store.activeLayoutName else { return }
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Delete the layout “%@”?", comment: "Alert title; layout name"), active)
        alert.informativeText = String(format: NSLocalizedString("The keys go back to those of “%@”.", comment: "Alert text; name of a ready-made shortcut layout"), store.preset.title)
        alert.addButton(withTitle: NSLocalizedString("Delete", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.deleteLayout(named: active)
        changed()
    }

    // MARK: - Layout files

    @objc private func exportLayout(_ sender: Any?) {
        var file = store.exportedLayout()
        // Every command goes into the file, changed or not, so it shows
        // what there is to change.
        reloadAll()
        file.commands = allEntries.map { entry in
            ShortcutLayoutFile.Command(
                id: entry.id,
                menu: entry.title,
                // As the layout names them, so that they fit another keyboard too.
                keys: store.isCustomized(id: entry.id) ? keys(entry) : store.namedKeys(forID: entry.id, builtIn: entry.builtIn).filter {
                    keys(entry).contains(ShortcutFormatting.localized($0))
                },
                changed: store.isCustomized(id: entry.id)
            )
        }
        let panel = NSSavePanel()
        panel.title = NSLocalizedString("Export Layout", comment: "Save panel title")
        panel.prompt = NSLocalizedString("Export", comment: "Save panel button")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = file.name.replacingOccurrences(of: "/", with: "-") + "." + ShortcutLayoutFile.fileExtension
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try file.data().write(to: url, options: .atomic)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc private func importLayout(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("Import Layout", comment: "Open panel title")
        panel.prompt = NSLocalizedString("Import", comment: "Open panel button")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let file: ShortcutLayoutFile
        do {
            file = try ShortcutLayoutFile(data: Data(contentsOf: url))
        } catch {
            showImportError(error, file: url)
            return
        }
        // A file exported from a ready-made layout carries its title, which
        // a saved layout cannot have.
        let isPresetTitle = ShortcutPreset.allCases.contains { $0.title == file.name }
        let suggested = isPresetTitle ? url.deletingPathExtension().lastPathComponent : file.name
        guard let name = askForName(
            title: NSLocalizedString("Import Layout As", comment: "Alert title"),
            initial: suggested
        ) else { return }
        if store.layoutNames.contains(name) {
            let alert = NSAlert()
            alert.messageText = String(format: NSLocalizedString("Replace the layout “%@”?", comment: "Alert title; layout name"), name)
            alert.addButton(withTitle: NSLocalizedString("Replace", comment: "Alert button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        // Commands whose keys are those the preset gives anyway stay
        // unchanged, so a later change of the preset reaches them.
        let builtIn = Dictionary(allEntries.map { ($0.id, $0.builtIn) }, uniquingKeysWith: { first, _ in first })
        var own = file
        own.keys = file.changedKeys { id in
            file.preset.keys[id] ?? (builtIn[id].flatMap { $0 }.map { [$0] } ?? [])
        }
        own.commands = []
        store.importLayout(own, named: name)
        changed()
    }

    private func showImportError(_ error: Error, file url: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
            format: NSLocalizedString("“%@” could not be imported.", comment: "Alert title; file name"),
            url.lastPathComponent
        )
        switch error as? ShortcutLayoutFile.ReadError {
        case .notALayout:
            alert.informativeText = NSLocalizedString("It is not a shortcut layout exported from Gubu.", comment: "Import error")
        case .newerVersion, .unknownPreset:
            alert.informativeText = NSLocalizedString("It was exported from a newer Gubu. Update Gubu to import it.", comment: "Import error")
        case .unknownKey(let key):
            alert.informativeText = String(
                format: NSLocalizedString("It contains a key Gubu cannot read: %@", comment: "Import error; the key as written in the file"),
                key
            )
        case nil:
            alert.informativeText = error.localizedDescription
        }
        alert.runModal()
    }

    // MARK: - Editing keys

    /// Double-click and Change… record the first key; a double-click in
    /// the Second Key column records the second.
    @objc private func changeShortcut(_ sender: Any?) {
        let onSecond = (sender as? NSTableView) === tableView
            && tableView.clickedColumn >= 0
            && tableView.tableColumns[tableView.clickedColumn].identifier.rawValue == "Second"
        record(slot: onSecond ? 1 : 0)
    }

    @objc private func changeSecondShortcut(_ sender: Any?) {
        record(slot: 1)
    }

    private func record(slot: Int) {
        guard let entry = selectedEntry else { return }
        var current = keys(entry)
        var takenFrom: [ShortcutEntry] = []
        // A second key needs a first one: without it this becomes the first.
        let slot = min(slot, current.count)

        let recorder = ShortcutRecorderView(frame: NSRect(x: 0, y: 0, width: 280, height: 46))
        let alert = NSAlert()
        alert.messageText = String(
            format: slot == 0
                ? NSLocalizedString("Shortcut for “%@”", comment: "Shortcut recorder alert title; argument is a command name")
                : NSLocalizedString("Second key for “%@”", comment: "Shortcut recorder alert title; argument is a command name"),
            entry.title
        )
        alert.informativeText = NSLocalizedString("Press the key combination you want to use, including F-keys.", comment: "Shortcut recorder alert text")
        alert.accessoryView = recorder
        alert.addButton(withTitle: NSLocalizedString("Save", comment: "Shortcut recorder alert button"))
        alert.addButton(withTitle: NSLocalizedString("Remove", comment: "Shortcuts window button: clear a shortcut"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons[0].isEnabled = false
        recorder.onCapture = { _ in
            alert.buttons[0].isEnabled = true
        }
        alert.window.initialFirstResponder = recorder

        // Accessory views do not reliably become first responder inside an
        // NSAlert modal loop, so capture keys before they reach the alert.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { return event } // Escape cancels the alert
            // Return saves the key just pressed. To have Return itself as
            // the key, press it first.
            if recorder.captured != nil, event.keyCode == 36 || event.keyCode == 76,
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                alert.buttons[0].performClick(nil)
                return nil
            }
            recorder.handle(event)
            return nil
        }
        #if DEBUG
        testAlertShown?(alert)
        #endif
        let response = alert.runModal()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        switch response {
        case .alertFirstButtonReturn:
            guard let shortcut = recorder.captured else { return }
            let others = allEntries.filter { $0.id != entry.id && keys($0).contains(shortcut) }
            if !others.isEmpty {
                let warning = NSAlert()
                warning.messageText = String(
                    format: NSLocalizedString("%@ is already used by %@", comment: "Alert title; a key, then command names"),
                    ShortcutFormatting.displayString(for: shortcut),
                    others.map { "„\($0.title)“" }.joined(separator: ", ")
                )
                warning.informativeText = NSLocalizedString("Use it here and take it away from there?", comment: "Shortcut conflict alert text")
                warning.addButton(withTitle: NSLocalizedString("Use Here", comment: "Alert button"))
                warning.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
                #if DEBUG
                testAlertShown?(warning)
                #endif
                guard warning.runModal() == .alertFirstButtonReturn else { return }
                takenFrom = others
            }
            current.removeAll { $0 == shortcut }
            if slot < current.count { current[slot] = shortcut } else { current.append(shortcut) }
            // The key it had already is no change.
            guard current != keys(entry) else { return }
            edit {
                for other in takenFrom { store.setKeys(keys(other).filter { $0 != shortcut }, forID: other.id) }
                store.setKeys(current, forID: entry.id)
            }
        case .alertSecondButtonReturn:
            guard slot < current.count else { return }
            current.remove(at: slot)
            edit { store.setKeys(current, forID: entry.id) }
        default:
            return
        }
    }

    #if DEBUG
    private var testAlertShown: ((NSAlert) -> Void)?
    private var testNameAsked: ((NSAlert, NSTextField) -> Void)?

    /// The layout in use and the saved ones; `clear` deletes those first.
    public func testLayouts(clear: Bool) -> String {
        if clear { store.layoutNames.forEach(store.deleteLayout) }
        changed()
        return "\(store.currentLayout.title) of [\(store.layoutNames.joined(separator: ", "))] shown=\(layoutPopup.titleOfSelectedItem ?? "")"
    }

    /// Test runs: records a key for a command in the real recorder. The key
    /// goes through the event queue as a press does; then the first button
    /// is clicked, and in the question about a key in use `conflictButton`.
    /// A copy made by this is called `copyName`, or as proposed if empty;
    /// "(cancel)" cancels it. With `confirm` Return saves the key.
    /// Answers with the command's keys, with who had the key before, and
    /// with the name proposed for the copy.
    public func testRecord(id: String, slot: Int, key: String, code: UInt16, flags: NSEvent.ModifierFlags, conflictButton: Int, showing: String, copyName: String, confirm: Bool = false) -> String {
        reload()
        guard let row = shown.firstIndex(where: { $0.id == id }) else { return "no command" }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        var question = ""
        var alerts = 0
        func later(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
            let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(action) }
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .modalPanel)
        }
        testAlertShown = { alert in
            alerts += 1
            alert.window.alphaValue = 0
            if alerts > 1 {
                question = alert.messageText
                later(0.1) { alert.buttons[conflictButton].performClick(nil) }
                return
            }
            later(0.1) {
                if let press = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: alert.window.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
                ) { NSApp.postEvent(press, atStart: false) }
            }
            later(0.3) {
                if confirm, let press = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: alert.window.windowNumber, context: nil, characters: "\r",
                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
                ) { return NSApp.postEvent(press, atStart: false) }
                // Save stays off when the key was refused.
                alert.buttons[alert.buttons[0].isEnabled ? 0 : 2].performClick(nil)
            }
        }
        var copy = ""
        testNameAsked = { alert, field in
            alert.window.alphaValue = 0
            copy = field.stringValue
            if field.cell.map({ $0.cellSize.width > field.frame.width }) ?? true { copy += " (cut off)" }
            let cancels = copyName == "(cancel)"
            if !copyName.isEmpty, !cancels { field.stringValue = copyName }
            later(0.1) { alert.buttons[cancels ? 1 : 0].performClick(nil) }
        }
        record(slot: slot)
        testAlertShown = nil
        testNameAsked = nil
        let keys = resolved[showing.isEmpty ? id : showing, default: []].map { ShortcutFormatting.displayString(for: $0) }.joined(separator: " ")
        return keys + (question.isEmpty ? "" : " | " + question) + (copy.isEmpty ? "" : " | copy: " + copy)
    }
    #endif

    @objc private func removeShortcut(_ sender: Any?) {
        guard let entry = selectedEntry, !keys(entry).isEmpty else { return }
        edit { store.setKeys([], forID: entry.id) }
    }

    @objc private func resetShortcut(_ sender: Any?) {
        guard let entry = selectedEntry else { return }
        store.reset(id: entry.id)
        changed()
    }

    @objc private func restoreDefaults(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Give every command its default key again?", comment: "Alert title")
        alert.informativeText = String(
            format: NSLocalizedString("All keys you changed go back to those of “%@”.", comment: "Alert text; preset name"),
            store.preset.title
        )
        alert.addButton(withTitle: NSLocalizedString("Reset All", comment: "Shortcuts window button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.resetAll()
        changed()
    }
}

// MARK: - Table

extension ShortcutsEditorViewController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        shown.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < shown.count else { return nil }
        let entry = shown[row]
        let column = tableColumn?.identifier.rawValue
        let slot = column == "Shortcut" ? 0 : (column == "Second" ? 1 : nil)
        let entryKeys = keys(entry)
        let customized = store.isCustomized(id: entry.id)
        let text: String
        if let slot {
            // The second column stays empty rather than showing a dash in every row.
            // A layout's extra keys stand behind the second one.
            let shownKeys = slot == 0 ? entryKeys.prefix(1) : entryKeys.dropFirst()
            text = shownKeys.isEmpty && slot == 0
                ? "—"
                : shownKeys.map { ShortcutFormatting.displayString(for: $0) }.joined(separator: ", ")
        } else {
            text = entry.title
        }
        let field = NSTextField(labelWithString: text)
        field.font = slot != nil
            ? (customized ? .boldSystemFont(ofSize: NSFont.smallSystemFontSize) : .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular))
            : .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = slot != nil && entryKeys.isEmpty ? .tertiaryLabelColor : .labelColor
        field.lineBreakMode = .byTruncatingTail
        if slot != nil, customized {
            let defaults = store.defaultKeys(forID: entry.id, builtIn: entry.builtIn)
            field.toolTip = String(
                format: NSLocalizedString("Changed in this layout; default: %@", comment: "Shortcuts window tooltip; default key"),
                defaults.isEmpty ? "—" : defaults.map { ShortcutFormatting.displayString(for: $0) }.joined(separator: ", ")
            )
        }
        return field
    }
}
