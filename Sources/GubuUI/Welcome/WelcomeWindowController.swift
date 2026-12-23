import AppKit
import GubuCore

/// What the welcome window reads and changes in the app. Every choice takes
/// effect at once, as in Settings.
@MainActor
public struct WelcomeHost {
    public var style: () -> WorkStyle?
    /// False when the user kept what was set.
    public var setStyle: (WorkStyle) -> Bool
    public var theme: () -> Theme
    public var setTheme: (Theme) -> Void
    public var showsHidden: () -> Bool
    public var setShowsHidden: (Bool) -> Void
    public var sizesInNetworkFolders: () -> Bool
    public var setSizesInNetworkFolders: (Bool) -> Void
    /// Whether the favorites are empty; nil once the user made them their own.
    public var favoritesStartEmpty: () -> Bool?
    public var setFavoritesStartEmpty: (Bool) -> Void
    /// A menu command's keys and its place in the menus ("View › Terminal").
    public var command: (String) -> (keys: [KeyboardShortcut], path: String)?
    /// Restarts Gubu for a new language and goes on with this page.
    public var restart: (Int) -> Void

    public init(
        style: @escaping () -> WorkStyle?, setStyle: @escaping (WorkStyle) -> Bool,
        theme: @escaping () -> Theme, setTheme: @escaping (Theme) -> Void,
        showsHidden: @escaping () -> Bool, setShowsHidden: @escaping (Bool) -> Void,
        sizesInNetworkFolders: @escaping () -> Bool, setSizesInNetworkFolders: @escaping (Bool) -> Void,
        favoritesStartEmpty: @escaping () -> Bool?, setFavoritesStartEmpty: @escaping (Bool) -> Void,
        command: @escaping (String) -> (keys: [KeyboardShortcut], path: String)?,
        restart: @escaping (Int) -> Void
    ) {
        self.style = style
        self.setStyle = setStyle
        self.theme = theme
        self.setTheme = setTheme
        self.showsHidden = showsHidden
        self.setShowsHidden = setShowsHidden
        self.sizesInNetworkFolders = sizesInNetworkFolders
        self.setSizesInNetworkFolders = setSizesInNetworkFolders
        self.favoritesStartEmpty = favoritesStartEmpty
        self.setFavoritesStartEmpty = setFavoritesStartEmpty
        self.command = command
        self.restart = restart
    }
}

/// The welcome window: a few pages with little text, shown on the very first
/// launch and from the Help menu. Continue without touching anything keeps
/// what is set; details are behind the ⓘ buttons.
@MainActor
public final class WelcomeWindowController: NSWindowController {
    enum Page: Int, CaseIterable { case language, style, appearance, access, tricks }

    private let host: WelcomeHost
    private var page: Page = .language
    /// The language picked on the first page; its texts switch at once, the
    /// rest of Gubu after the restart.
    private var language: String
    private let runningLanguage: String

    private let pageView = NSView()
    private let dots = NSStackView()
    private let skipButton = NSButton()
    private let backButton = NSButton()
    private let nextButton = NSButton()
    private static let size = NSSize(width: 640, height: 500)
    private static let textWidth: CGFloat = 520

    public init(host: WelcomeHost) {
        self.host = host
        runningLanguage = Bundle.main.preferredLocalizations.first ?? AppLanguage.defaultCode
        language = runningLanguage
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        TestWindowPlacement.place(window)
        super.init(window: window)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present(page number: Int = 0) {
        page = Page(rawValue: number) ?? .language
        showPage()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Texts in the language picked here.
    private func text(_ key: String) -> String {
        guard language != runningLanguage, let path = Bundle.main.path(forResource: language, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return Bundle.main.localizedString(forKey: key, value: key, table: nil) }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    // MARK: - Frame

    private func configure() {
        guard let content = window?.contentView else { return }
        dots.spacing = 7
        for button in [skipButton, backButton, nextButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        skipButton.action = #selector(close(_:))
        skipButton.keyEquivalent = "\u{1b}"
        backButton.action = #selector(goBack(_:))
        nextButton.action = #selector(goOn(_:))
        nextButton.keyEquivalent = "\r"
        let trailing = NSStackView(views: [backButton, nextButton])
        for view in [pageView, dots, skipButton, trailing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            pageView.topAnchor.constraint(equalTo: content.topAnchor, constant: 40),
            pageView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 30),
            pageView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
            pageView.bottomAnchor.constraint(equalTo: skipButton.topAnchor, constant: -16),
            skipButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            skipButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            trailing.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            trailing.centerYAnchor.constraint(equalTo: skipButton.centerYAnchor),
            dots.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: skipButton.centerYAnchor),
            content.widthAnchor.constraint(equalToConstant: Self.size.width),
            content.heightAnchor.constraint(equalToConstant: Self.size.height)
        ])
    }

    private func showPage() {
        window?.title = text("Welcome to Gubu")
        skipButton.title = text("Skip")
        skipButton.toolTip = text("Close this window. Everything here is in Settings too, and Help ▸ Welcome to Gubu brings it back.")
        backButton.title = text("Back")
        backButton.isHidden = page == .language
        nextButton.title = text(page == .tricks ? "Get Started" : "Continue")
        skipButton.isHidden = page == .tricks
        dots.setViews(Page.allCases.map { each in
            let dot = PageDot(isOn: each == page)
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
            return dot
        }, in: .center)
        dots.setAccessibilityLabel(String(format: text("Page %ld of %ld"), page.rawValue + 1, Page.allCases.count))

        pageView.subviews.forEach { $0.removeFromSuperview() }
        let views: [NSView]
        switch page {
        case .language: views = languagePage()
        case .style: views = stylePage()
        case .appearance: views = appearancePage()
        case .access: views = accessPage()
        case .tricks: views = tricksPage()
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        pageView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: pageView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: pageView.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: pageView.widthAnchor)
        ])
    }

    @objc private func close(_ sender: Any?) { window?.close() }

    @objc private func goBack(_ sender: Any?) {
        guard let previous = Page(rawValue: page.rawValue - 1) else { return }
        page = previous
        showPage()
    }

    @objc private func goOn(_ sender: Any?) {
        guard let next = Page(rawValue: page.rawValue + 1) else {
            window?.close()
            return
        }
        if page == .language, language != runningLanguage {
            host.restart(next.rawValue)
            return
        }
        page = next
        showPage()
    }

    // MARK: - Building blocks

    private func headline(_ title: String, _ info: String? = nil) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 24, weight: .semibold)
        guard let info else { return label }
        let row = NSStackView(views: [label, InfoButton(info)])
        row.spacing = 8
        return row
    }

    private func small(_ string: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.preferredMaxLayoutWidth = Self.textWidth
        return label
    }

    private func symbol(_ name: String, size: CGFloat, color: NSColor = .gubuAccent) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        view.contentTintColor = color
        return view
    }

    private func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let row = NSStackView(views: views)
        row.spacing = spacing
        return row
    }

    /// A key as drawn on a keyboard.
    private func keyCap(_ string: String) -> NSView {
        let label = NSTextField(labelWithString: string)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        let cap = CardBackground()
        cap.radius = 5
        cap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: cap.topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: cap.bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: cap.leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: cap.trailingAnchor, constant: -7)
        ])
        return cap
    }

    /// The keys a command has in the layout in use; its menu path if none.
    private func keys(of id: String) -> [String] {
        guard let command = host.command(id) else { return [] }
        guard let first = command.keys.first else { return [command.path] }
        var shown = [ShortcutFormatting.displayString(for: first)]
        if host.style() == .commander, NumberKeys.use() == .functionKeys, let digit = NumberKeys.digitKey(for: first) {
            shown.append(ShortcutFormatting.displayString(for: digit))
        }
        return shown
    }

    // MARK: - 1 Language

    private func languagePage() -> [NSView] {
        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.widthAnchor.constraint(equalToConstant: 120).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 120).isActive = true
        let cards = AppLanguage.available().map { code in
            ChoiceCard(title: AppLanguage.displayName(for: code), isOn: code == language, width: 150, height: 44) { [weak self] in
                guard let self else { return }
                self.language = code
                AppLanguage.setCurrent(code)
                self.showPage()
            }
        }
        let note = small(text("Gubu restarts briefly for this."))
        // It keeps its room, so nothing jumps when a language is picked.
        note.alphaValue = language == runningLanguage ? 0 : 1
        return [icon, headline(text("Welcome to Gubu")), small(text("Two folders side by side.")), row(cards, spacing: 12), note]
    }

    // MARK: - 2 Style

    private func stylePage() -> [NSView] {
        let style = host.style()
        let finder = ChoiceCard(
            title: text("Finder Style"), badge: text("Default"), detail: text("Keys and selection as on the Mac"),
            symbol: "macwindow", isOn: style == .finder || style == .windowsLinux
        ) { [weak self] in self?.choose(.finder) }
        let commander = ChoiceCard(
            title: text("Commander Style"), detail: text("F-keys and marking as in Total Commander"),
            symbol: "rectangle.split.2x1", isOn: style == .commander
        ) { [weak self] in self?.choose(.commander) }

        let windows = NSButton(checkboxWithTitle: text("With the keys of Windows and Linux"), target: self, action: #selector(windowsKeysChanged(_:)))
        windows.state = style == .windowsLinux ? .on : .off
        windows.toolTip = ShortcutPreset.windowsLinux.detail
        let marksLeft = SelectionStyle.current() == .commanderLeft
        let leftButton = NSButton(checkboxWithTitle: text("Mark with the left mouse button"), target: self, action: #selector(leftButtonChanged(_:)))
        leftButton.state = marksLeft ? .on : .off
        leftButton.toolTip = text("A frame drawn with the left button marks files, and a plain click takes the marks away. Off: a right-click marks, and marks stay.")

        var options: [NSView] = [style == .commander ? leftButton : windows]
        // Total Commander's hotlist starts empty. Favorites the user made
        // their own are not offered for it.
        if style == .commander, let empty = host.favoritesStartEmpty() {
            let button = NSButton(checkboxWithTitle: text("Start with an empty favorites list"), target: self, action: #selector(emptyFavoritesChanged(_:)))
            button.state = empty ? .on : .off
            button.toolTip = text("Takes Home, Desktop, Documents, Downloads and Applications out of the favorites, in the sidebar too. ⌃D or ⌘D shows the favorites and adds the current folder.")
            options.append(button)
        }
        let choices = NSStackView(views: options)
        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 8

        let lines: [(String, [String])]
        if style == .commander {
            lines = [
                (text("Mark a file"), [marksLeft ? text("⌘-click") : text("Right-click"), text("Space")]),
                (text("Copy to the other side"), keys(of: "copyToOtherPane:")),
                (text("Move to the other side"), keys(of: "moveToOtherPane:")),
                (text("Go to a file"), [text("Type its name")])
            ]
        } else {
            lines = [
                (text("Select more files"), [text("⌘-click")]),
                (text("Copy to the other side"), keys(of: "copyToOtherPane:")),
                (text("Move to the other side"), keys(of: "moveToOtherPane:")),
                (text("Go to a file"), [text("Type its name")])
            ]
        }
        let grid = NSGridView()
        grid.rowSpacing = 6
        grid.columnSpacing = 14
        for (title, shown) in lines {
            let label = NSTextField(labelWithString: title)
            label.textColor = .secondaryLabelColor
            grid.addRow(with: [label, row(shown.map(keyCap), spacing: 6)])
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .none
        for index in 0..<grid.numberOfRows { grid.row(at: index).yPlacement = .center }

        let info = style == .commander
            ? (marksLeft
                ? text("A cursor moves over the list, and files are marked with a frame drawn around them, ⌘-click, Space, Insert or ⇧↓; a plain click takes all marks away. Commands act on the marked files, or on the one under the cursor.\n\nF3 views, F4 edits, F5 copies, F6 moves, F7 makes a folder, F8 deletes. ⌥ with a digit does the same without fn: ⌥5 is F5, ⌥⌘7 is ⌥F7.\n\nKeys, selection and the digits can each be changed in Settings.")
                : text("A cursor moves over the list, and files stay marked: with a right-click, Space, Insert or ⇧↓. Commands act on the marked files, or on the one under the cursor. Hold the right button for the context menu.\n\nF3 views, F4 edits, F5 copies, F6 moves, F7 makes a folder, F8 deletes. ⌥ with a digit does the same without fn: ⌥5 is F5, ⌥⌘7 is ⌥F7.\n\nKeys, selection and the digits can each be changed in Settings."))
            : text("Every command can get another key, and a second one, in Settings ▸ Keyboard. ⌃⌥⌘L switches between the layouts at any time.")
        return [headline(text("How do you like to work?"), info), row([finder, commander], spacing: 14), choices, grid]
    }

    private func choose(_ style: WorkStyle) {
        if host.style() != style { _ = host.setStyle(style) }
        showPage()
    }

    @objc private func leftButtonChanged(_ sender: NSButton) {
        SelectionStyle.setCurrent(sender.state == .on ? .commanderLeft : .commander)
        showPage()
    }

    @objc private func emptyFavoritesChanged(_ sender: NSButton) {
        host.setFavoritesStartEmpty(sender.state == .on)
        showPage()
    }

    @objc private func windowsKeysChanged(_ sender: NSButton) {
        choose(sender.state == .on ? .windowsLinux : .finder)
    }

    // MARK: - 3 Appearance

    private func appearancePage() -> [NSView] {
        let current = host.theme()
        let themes = Theme.builtIn.map { theme in
            ThemeCard(theme: theme, note: theme.id == Theme.gubu.id ? text("Default") : "", isOn: theme.id == current.id) { [weak self] in
                self?.host.setTheme(theme)
                self?.showPage()
            }
        }
        let cards = NSStackView(views: [row(Array(themes.prefix(5)), spacing: 10), row(Array(themes.dropFirst(5)), spacing: 10)])
        cards.orientation = .vertical
        cards.alignment = .centerX
        cards.spacing = 10
        let hidden = NSButton(checkboxWithTitle: text("Show hidden files"), target: self, action: #selector(hiddenChanged(_:)))
        hidden.state = host.showsHidden() ? .on : .off
        let key = keys(of: "toggleHiddenFiles:").first ?? ""
        let eye = small(String(format: text("The eye in the toolbar (%@) switches this at any time."), key))
        let sizes = NSButton(checkboxWithTitle: text("Show folder sizes in network and cloud folders too"), target: self, action: #selector(sizesChanged(_:)))
        sizes.state = host.sizesInNetworkFolders() ? .on : .off
        let options = NSStackView(views: [
            row([hidden, symbol("eye", size: 12, color: .secondaryLabelColor), eye]),
            row([sizes, InfoButton(text("Gubu shows the size of folders on this Mac by itself. On network drives and in cloud folders this can be slow and may download files."))])
        ])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 10
        return [
            headline(text("How should it look?"), text("You can make your own theme in Settings ▸ Appearance.")),
            cards, options
        ]
    }

    @objc private func hiddenChanged(_ sender: NSButton) { host.setShowsHidden(sender.state == .on) }
    @objc private func sizesChanged(_ sender: NSButton) { host.setSizesInNetworkFolders(sender.state == .on) }

    // MARK: - 4 Full Disk Access

    private func accessPage() -> [NSView] {
        let button = NSButton(title: text("Open System Settings"), target: self, action: #selector(openFullDiskAccess(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .large
        return [
            symbol("lock.open", size: 54),
            headline(text("Full Disk Access"), text("Without it, macOS asks the first time you open Documents, Downloads or a drive, and keeps some folders closed. In System Settings, switch Gubu on in the list; macOS then restarts Gubu. You can do it at any time, or never.")),
            small(text("Optional: macOS then stops asking folder by folder.")),
            button,
            small(text("Continue leaves it for later."))
        ]
    }

    @objc private func openFullDiskAccess(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 5 Tricks

    private func tricksPage() -> [NSView] {
        let tiles: [(symbol: String, title: String, command: String?, mouse: String)] = [
            ("rectangle.split.2x1", text("Open in the other pane"), "openInNewTabInOtherPane:", text("⌘-double-click a folder")),
            ("doc.text.magnifyingglass", text("Preview"), "togglePreviewArea:", text("Button in the status bar")),
            ("terminal", text("Terminal"), "addTerminal:", text("+ next to the preview")),
            ("command", text("Any command"), "showCommandPalette:", text("Type part of its name")),
            ("arrow.left.arrow.right", text("Tabs"), nil, text("Drag one to the other side")),
            ("server.rack", text("Connect to Server"), "connectToServer:", text("+ next to Network"))
        ]
        let views = tiles.map { tile -> NSView in
            let title = NSTextField(labelWithString: tile.title)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            var parts: [NSView] = [symbol(tile.symbol, size: 24), title]
            if let id = tile.command, let first = keys(of: id).first { parts.append(keyCap(first)) }
            let mouse = small(tile.mouse)
            mouse.preferredMaxLayoutWidth = 160
            parts.append(mouse)
            let stack = NSStackView(views: parts)
            stack.orientation = .vertical
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            let box = CardBackground()
            box.addSubview(stack)
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalToConstant: 182),
                box.heightAnchor.constraint(equalToConstant: 134),
                stack.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: box.centerYAnchor)
            ])
            if tile.command == "connectToServer:" {
                box.toolTip = text("SFTP, FTP, WebDAV and network shares. Cloud folders on this Mac show up in the sidebar by themselves.")
            }
            return box
        }
        let rows = NSStackView(views: [row(Array(views[0..<3]), spacing: 12), row(Array(views[3..<6]), spacing: 12)])
        rows.orientation = .vertical
        rows.spacing = 12
        return [headline(text("Good to know")), rows]
    }

    // MARK: - Tests

    /// Presses a button of the page by its title, as a click does.
    func testPress(_ title: String) -> Bool {
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title || button.accessibilityLabel() == title,
               !button.isHiddenOrHasHiddenAncestor, button.isEnabled { return button }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        guard let button = window?.contentView.flatMap(find) else { return false }
        button.performClick(nil)
        return true
    }

    /// Every text on the page, to see what it says.
    var testTexts: String {
        var texts: [String] = []
        func visit(_ view: NSView) {
            if let field = view as? NSTextField, field.alphaValue > 0 { texts.append(field.stringValue) }
            view.subviews.forEach(visit)
        }
        visit(pageView)
        return "page=\(page.rawValue) " + texts.joined(separator: " | ").replacingOccurrences(of: "\n", with: " ")
    }

    public func testRun(press title: String?) -> String {
        if let title, !testPress(title) { return "no button \(title)" }
        #if DEBUG
        if title == InfoButton.label {
            // The text in the popover, as wide as it is really drawn.
            guard let shown = InfoButton.shownText else { return "no info" }
            shown.window?.layoutIfNeeded()
            return "info width=\(Int(shown.frame.width)) \(shown.stringValue)"
        }
        #endif
        return window?.isVisible == true ? testTexts : "closed"
    }
}

/// ⓘ: the details, in a popover on a click and as a tooltip.
@MainActor
private final class InfoButton: NSButton {
    private let info: String
    static var label: String { NSLocalizedString("More information", comment: "Accessibility label of an ⓘ button") }
    #if DEBUG
    static weak var shownText: NSTextField?
    #endif

    init(_ info: String) {
        self.info = info
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        isBordered = false
        contentTintColor = .secondaryLabelColor
        toolTip = info
        setAccessibilityLabel(Self.label)
        target = self
        action = #selector(showInfo(_:))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func showInfo(_ sender: Any?) {
        // Measured here: left to constraints, the popover makes the text a
        // few points wide and looks empty.
        let label = NSTextField(wrappingLabelWithString: info)
        let size = label.sizeThatFits(NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        label.frame = NSRect(x: 14, y: 14, width: size.width.rounded(.up), height: size.height.rounded(.up))
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: label.frame.maxX + 14, height: label.frame.maxY + 14))
        controller.view.addSubview(label)
        controller.preferredContentSize = controller.view.frame.size
        #if DEBUG
        Self.shownText = label
        #endif
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }
}

/// A rounded panel that follows light and dark.
@MainActor
private final class CardBackground: NSView {
    var radius: CGFloat = 10

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = radius
        layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.06).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

/// One of a few answers, as a card that is a button: Tab and the space bar
/// reach it, and VoiceOver reads it as a radio button.
@MainActor
private class CardButton: NSButton {
    private let isOn: Bool
    private let run: () -> Void

    init(label: String, isOn: Bool, run: @escaping () -> Void) {
        self.isOn = isOn
        self.run = run
        super.init(frame: .zero)
        title = ""
        isBordered = false
        wantsLayer = true
        target = self
        action = #selector(pressed(_:))
        setAccessibilityLabel(label)
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(isOn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func pressed(_ sender: Any?) { run() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 10
        layer?.borderWidth = isOn ? 2.5 : 1
        layer?.borderColor = (isOn ? NSColor.gubuAccent : .separatorColor).cgColor
        layer?.backgroundColor = (isOn ? NSColor.gubuAccent.withAlphaComponent(0.1) : NSColor.quaternaryLabelColor.withAlphaComponent(0.06)).cgColor
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }

    /// Clicks on the labels in the card belong to the card.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// With `top`, the content starts there instead of in the middle, so
    /// cards side by side line up.
    func fill(with stack: NSStackView, width: CGFloat, height: CGFloat, top: CGFloat? = nil) {
        stack.orientation = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: height),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            top.map { stack.topAnchor.constraint(equalTo: topAnchor, constant: $0) }
                ?? stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
}

@MainActor
private final class ChoiceCard: CardButton {
    init(
        title: String, badge: String? = nil, detail: String? = nil, symbol: String? = nil, isOn: Bool,
        width: CGFloat = 250, height: CGFloat = 124, run: @escaping () -> Void
    ) {
        super.init(label: title, isOn: isOn, run: run)
        var views: [NSView] = []
        if let symbol {
            let image = NSImageView()
            image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 26, weight: .regular))
            image.contentTintColor = isOn ? .gubuAccent : .secondaryLabelColor
            views.append(image)
        }
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        var titleViews: [NSView] = [name]
        if let badge {
            let label = NSTextField(labelWithString: badge)
            label.font = .systemFont(ofSize: 10)
            label.textColor = .secondaryLabelColor
            titleViews.append(label)
        }
        let titleRow = NSStackView(views: titleViews)
        titleRow.spacing = 6
        views.append(titleRow)
        if let detail {
            let label = NSTextField(wrappingLabelWithString: detail)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            label.preferredMaxLayoutWidth = width - 24
            views.append(label)
        }
        let stack = NSStackView(views: views)
        stack.spacing = 6
        fill(with: stack, width: width, height: height)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// One of the dots for the pages. Drawn, so its gray is that of the window:
/// a layer color would keep the one macOS had when it was made.
private final class PageDot: NSView {
    private let isOn: Bool

    init(isOn: Bool) {
        self.isOn = isOn
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        (isOn ? NSColor.gubuAccent : .tertiaryLabelColor).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// A theme as a small picture of the file list.
@MainActor
private final class ThemeCard: CardButton {
    init(theme: Theme, note: String, isOn: Bool, run: @escaping () -> Void) {
        super.init(label: theme.localizedName, isOn: isOn, run: run)
        toolTip = theme.localizedName
        let picture = ThemePicture(theme: theme)
        picture.widthAnchor.constraint(equalToConstant: 58).isActive = true
        picture.heightAnchor.constraint(equalToConstant: 42).isActive = true
        let name = NSTextField(wrappingLabelWithString: theme.localizedName)
        name.font = .systemFont(ofSize: 10, weight: .medium)
        name.alignment = .center
        name.preferredMaxLayoutWidth = 66
        let label = NSTextField(labelWithString: note)
        label.font = .systemFont(ofSize: 9)
        label.textColor = .secondaryLabelColor
        let stack = NSStackView(views: note.isEmpty ? [picture, name] : [picture, name, label])
        stack.spacing = 4
        fill(with: stack, width: 74, height: 92, top: 8)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

@MainActor
private final class ThemePicture: NSView {
    private let theme: Theme

    init(theme: Theme) {
        self.theme = theme
        super.init(frame: .zero)
        appearance = theme.appearance.nsAppearance
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).addClip()
        guard theme.appearance == .system else { return drawList() }
        // Follows macOS: one half light, the other dark.
        for (name, x) in [(NSAppearance.Name.aqua, CGFloat(0)), (.darkAqua, bounds.midX)] {
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: x, y: 0, width: bounds.width / 2, height: bounds.height).clip()
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance { drawList() }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func drawList() {
        (theme.backgroundColor ?? .controlBackgroundColor).setFill()
        bounds.fill()
        (theme.sidebarBackgroundColor ?? .windowBackgroundColor).setFill()
        NSRect(x: 0, y: 0, width: 14, height: bounds.height).fill()
        (theme.accentColor).setFill()
        NSRect(x: 14, y: 0, width: bounds.width - 14, height: 4).fill()
        for line in 0..<4 {
            let top = 8 + CGFloat(line) * 8
            if line == 1 {
                (theme.selectionColor ?? .selectedContentBackgroundColor).setFill()
                NSRect(x: 14, y: top - 2, width: bounds.width - 14, height: 8).fill()
            }
            NSColor.labelColor.withAlphaComponent(0.55).setFill()
            NSRect(x: 19, y: top, width: [26, 32, 20, 29][line], height: 3).fill()
        }
    }
}
