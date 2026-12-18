import AppKit
import GubuCore

/// Edits one custom theme: name, light or dark, and its four colors.
///
/// Every color can be the default, a macOS color (which follows the user's
/// accent and light or dark mode), or an own color picked from the palette
/// or typed as a hex code. Changes show live through `onPreview`; Cancel
/// previews the original again.
@MainActor
public final class ThemeEditorWindowController: NSWindowController, NSTextFieldDelegate {
    /// Called with the edited theme after Save.
    public var onSave: ((Theme) -> Void)?
    /// Called with the theme to show while editing (and the original on Cancel).
    public var onPreview: ((Theme) -> Void)?
    /// Called with the theme's identifier after Delete.
    public var onDelete: ((String) -> Void)?

    private var theme: Theme
    private let original: Theme
    private let isNew: Bool

    private let nameField = NSTextField()
    private let appearancePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private var rows: [ColorRow] = []

    /// `theme` is the custom theme to edit; `isNew` hides Delete.
    public init(theme: Theme, original: Theme, isNew: Bool) {
        self.theme = theme
        self.original = original
        self.isNew = isNew
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 470),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = isNew
            ? NSLocalizedString("New Theme", comment: "Theme editor window title")
            : NSLocalizedString("Edit Theme", comment: "Theme editor window title")
        super.init(window: window)
        buildContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }

        nameField.stringValue = theme.name
        nameField.placeholderString = NSLocalizedString("Theme name", comment: "Theme editor placeholder")
        nameField.delegate = self
        nameField.widthAnchor.constraint(equalToConstant: 240).isActive = true

        for (title, value) in [
            (NSLocalizedString("Follow macOS", comment: "Theme appearance"), ThemeAppearance.system),
            (NSLocalizedString("Light", comment: "Theme appearance"), .light),
            (NSLocalizedString("Dark", comment: "Theme appearance"), .dark)
        ] {
            appearancePopUp.addItem(withTitle: title)
            appearancePopUp.lastItem?.representedObject = value.rawValue
        }
        appearancePopUp.selectItem(at: [ThemeAppearance.system, .light, .dark].firstIndex(of: theme.appearance) ?? 0)
        appearancePopUp.target = self
        appearancePopUp.action = #selector(appearanceChanged(_:))
        appearancePopUp.toolTip = NSLocalizedString("Light or dark windows, or whatever macOS uses", comment: "Theme editor tooltip")

        let grid = NSGridView(views: [
            [label(NSLocalizedString("Name:", comment: "Theme editor label")), nameField],
            [label(NSLocalizedString("Mode:", comment: "Theme editor label")), appearancePopUp]
        ])

        let specs: [(String, String, String, KeyPath<Theme, String?>, WritableKeyPath<Theme, String?>)] = [
            (NSLocalizedString("List background:", comment: "Theme editor label"),
             NSLocalizedString("Default (macOS)", comment: "Theme color default"),
             NSLocalizedString("Background of the file lists", comment: "Theme editor tooltip"),
             \Theme.background, \Theme.background),
            (NSLocalizedString("Alternate rows:", comment: "Theme editor label"),
             NSLocalizedString("Default (macOS)", comment: "Theme color default"),
             NSLocalizedString("Every second row of the file lists", comment: "Theme editor tooltip"),
             \Theme.alternateBackground, \Theme.alternateBackground),
            (NSLocalizedString("Selection:", comment: "Theme editor label"),
             NSLocalizedString("Default (macOS accent)", comment: "Theme color default"),
             NSLocalizedString("Fill of the selected rows", comment: "Theme editor tooltip"),
             \Theme.selection, \Theme.selection),
            (NSLocalizedString("Window:", comment: "Theme editor label"),
             NSLocalizedString("Default (macOS)", comment: "Theme color default"),
             NSLocalizedString("Background of the window: tab bars, path bars and status lines", comment: "Theme editor tooltip"),
             \Theme.windowBackground, \Theme.windowBackground),
            (NSLocalizedString("Tabs:", comment: "Theme editor label"),
             NSLocalizedString("Default (none)", comment: "Theme color default"),
             NSLocalizedString("Fill of the tabs; the selected tab mixes in the accent", comment: "Theme editor tooltip"),
             \Theme.tabBackground, \Theme.tabBackground),
            (NSLocalizedString("Preview:", comment: "Theme editor label"),
             NSLocalizedString("Default (macOS)", comment: "Theme color default"),
             NSLocalizedString("Background of the preview area under each pane", comment: "Theme editor tooltip"),
             \Theme.previewBackground, \Theme.previewBackground),
            (NSLocalizedString("Sidebar:", comment: "Theme editor label"),
             NSLocalizedString("Default (translucent)", comment: "Theme color default"),
             NSLocalizedString("Background of the sidebar with favorites, locations and tags", comment: "Theme editor tooltip"),
             \Theme.sidebarBackground, \Theme.sidebarBackground),
            (NSLocalizedString("Gubu accent:", comment: "Theme editor label"),
             NSLocalizedString("Default (Gubu orange)", comment: "Theme color default"),
             NSLocalizedString("Bar under the active pane, tab tint and drop highlights", comment: "Theme editor tooltip"),
             \Theme.accent, \Theme.accent)
        ]
        for (title, defaultTitle, tip, read, write) in specs {
            let row = ColorRow(value: theme[keyPath: read], defaultTitle: defaultTitle, fallback: fallbackColor(for: read))
            row.onChange = { [weak self] value in
                guard let self else { return }
                self.theme[keyPath: write] = value
                self.onPreview?(self.theme)
            }
            row.toolTip = tip
            rows.append(row)
            let rowLabel = label(title)
            rowLabel.toolTip = tip
            grid.addRow(with: [rowLabel, row.view])
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 10
        grid.columnSpacing = 10

        let note = NSTextField(wrappingLabelWithString: NSLocalizedString(
            "Pick a macOS color to follow your accent and light or dark mode, or Own Color to choose from the palette or type a hex code like F98110.",
            comment: "Theme editor explanation"
        ))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 450

        let deleteButton = NSButton(title: NSLocalizedString("Delete Theme", comment: "Theme editor button"), target: self, action: #selector(deleteTheme(_:)))
        deleteButton.isHidden = isNew
        let cancelButton = NSButton(title: NSLocalizedString("Cancel", comment: "Alert button"), target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton(title: NSLocalizedString("Save", comment: "Theme editor button"), target: self, action: #selector(save(_:)))
        saveButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [deleteButton, spacer, cancelButton, saveButton])
        buttons.orientation = .horizontal

        let stack = NSStackView(views: [grid, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40)
        ])
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func fallbackColor(for key: KeyPath<Theme, String?>) -> NSColor {
        switch key {
        case \Theme.background: return .controlBackgroundColor
        case \Theme.alternateBackground: return NSColor.alternatingContentBackgroundColors.last ?? .controlBackgroundColor
        case \Theme.selection: return .selectedContentBackgroundColor
        case \Theme.previewBackground: return .textBackgroundColor
        case \Theme.windowBackground: return .windowBackgroundColor
        case \Theme.tabBackground: return .controlBackgroundColor
        case \Theme.sidebarBackground: return .windowBackgroundColor
        default: return .gubuOrange
        }
    }

    // MARK: - Actions

    public func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === nameField else { return }
        theme.name = nameField.stringValue
    }

    @objc private func appearanceChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let value = ThemeAppearance(rawValue: raw) else { return }
        theme.appearance = value
        onPreview?(theme)
    }

    @objc private func save(_ sender: Any?) {
        NSColorPanel.shared.orderOut(nil)
        theme.name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if theme.name.isEmpty {
            theme.name = NSLocalizedString("My Theme", comment: "Default name of a custom theme")
        }
        onSave?(theme)
        close(sender)
    }

    @objc private func cancel(_ sender: Any?) {
        NSColorPanel.shared.orderOut(nil)
        onPreview?(original)
        close(sender)
    }

    @objc private func deleteTheme(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Delete the theme “%@”?", comment: "Alert title; theme name"), theme.name)
        alert.addButton(withTitle: NSLocalizedString("Delete", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSColorPanel.shared.orderOut(nil)
        onDelete?(theme.id)
        close(sender)
    }

    private func close(_ sender: Any?) {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.close()
        }
    }
}

/// One color slot: a popup (default / macOS colors / own color), a color well
/// and a hex field, kept in step.
@MainActor
private final class ColorRow: NSObject, NSTextFieldDelegate {
    var onChange: ((String?) -> Void)?
    var toolTip: String? {
        didSet { [popUp, well, hexField].forEach { $0.toolTip = toolTip } }
    }

    let view: NSStackView
    private let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let well = NSColorWell(style: .minimal)
    private let hexField = NSTextField()
    private let fallback: NSColor
    private var value: String?

    private static let ownTag = -1
    private static let defaultTag = -2
    /// System colors are tagged from here on; separators keep tag 0.
    private static let systemTagBase = 100

    init(value: String?, defaultTitle: String, fallback: NSColor) {
        self.value = value
        self.fallback = fallback
        view = NSStackView()
        super.init()

        popUp.addItem(withTitle: defaultTitle)
        popUp.lastItem?.tag = Self.defaultTag
        popUp.menu?.addItem(.separator())
        for (index, name) in SystemColorName.allCases.enumerated() {
            if index > 0, !name.isRole, SystemColorName.allCases[index - 1].isRole {
                popUp.menu?.addItem(.separator())
            }
            let item = NSMenuItem(title: name.localizedName, action: nil, keyEquivalent: "")
            item.tag = Self.systemTagBase + index
            item.image = Self.swatch(name.color)
            popUp.menu?.addItem(item)
        }
        popUp.menu?.addItem(.separator())
        popUp.addItem(withTitle: NSLocalizedString("Own Color…", comment: "Theme color choice: palette or hex code"))
        popUp.lastItem?.tag = Self.ownTag
        popUp.target = self
        popUp.action = #selector(popUpChanged(_:))
        popUp.widthAnchor.constraint(equalToConstant: 175).isActive = true

        well.target = self
        well.action = #selector(wellChanged(_:))
        well.widthAnchor.constraint(equalToConstant: 40).isActive = true

        hexField.placeholderString = "RRGGBB"
        hexField.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        hexField.delegate = self
        hexField.widthAnchor.constraint(equalToConstant: 76).isActive = true

        view.orientation = .horizontal
        view.spacing = 8
        [popUp, well, hexField].forEach { view.addArrangedSubview($0) }
        refresh()
    }

    private func refresh() {
        let color = Theme.color(from: value) ?? fallback
        well.color = color
        if let value, let name = SystemColorName(reference: value),
           let index = SystemColorName.allCases.firstIndex(of: name) {
            popUp.selectItem(withTag: Self.systemTagBase + index)
        } else if value != nil {
            popUp.selectItem(withTag: Self.ownTag)
        } else {
            popUp.selectItem(withTag: Self.defaultTag)
        }
        hexField.stringValue = Theme.hex(from: color)
    }

    private func set(_ newValue: String?) {
        value = newValue
        refresh()
        onChange?(newValue)
    }

    @objc private func popUpChanged(_ sender: NSPopUpButton) {
        switch sender.selectedTag() {
        case Self.defaultTag:
            set(nil)
        case Self.ownTag:
            // Keep the color shown now as the starting point and open the palette.
            set(Theme.hex(from: well.color))
            well.activate(true)
            NSColorPanel.shared.makeKeyAndOrderFront(nil)
        default:
            let index = sender.selectedTag() - Self.systemTagBase
            guard SystemColorName.allCases.indices.contains(index) else { return }
            set(SystemColorName.allCases[index].reference)
        }
    }

    @objc private func wellChanged(_ sender: NSColorWell) {
        set(Theme.hex(from: sender.color))
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        var text = hexField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, UInt32(text, radix: 16) != nil else {
            NSSound.beep()
            refresh()
            return
        }
        set(text)
    }

    private static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3).fill()
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3).stroke()
            return true
        }
    }
}
