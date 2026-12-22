import AppKit
import GubuCore
import UniformTypeIdentifiers

/// App settings: view preferences for open folders, history size and About.
///
/// One window is reused; values are pushed in from the active pane each time it
/// opens, and every change is reported back through a closure so the window
/// controller can apply it to all panes in one place.
@MainActor
public final class SettingsWindowController: NSWindowController {
    /// Notification observers; they go away with this object.
    private let observers = ObserverBag()
    public var onShowHiddenChanged: ((Bool) -> Void)?
    public var onFoldersFirstChanged: ((Bool) -> Void)?
    public var onLimitsChanged: ((Int) -> Void)?
    public var onResetFolderViews: (() -> Void)?
    public var onImportFinderFavorites: (() -> Void)?
    public var onThemeChanged: ((Theme) -> Void)?
    /// Shows a theme without choosing it (while the theme editor is open).
    public var onThemePreview: ((Theme) -> Void)?
    /// Custom themes were added, changed or deleted.
    public var onThemesEdited: (() -> Void)?

    private let showHiddenButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Show hidden files in all open folders", comment: "Settings checkbox"),
        target: nil,
        action: nil
    )
    private let foldersFirstButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Sort folders before files in all open folders", comment: "Settings checkbox"),
        target: nil,
        action: nil
    )
    private let themePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let showTrashButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Show the Trash in the sidebar", comment: "Settings checkbox"),
        target: nil,
        action: nil
    )
    private let sharesUnderNetworkButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Show network shares under their server in Network", comment: "Settings checkbox"),
        target: nil,
        action: nil
    )
    private let editThemeButton = NSButton(title: NSLocalizedString("Edit…", comment: "Settings button: edit the custom theme"), target: nil, action: nil)
    private var themeEditor: ThemeEditorWindowController?
    private let languagePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let languageNote = NSTextField(labelWithString: "")
    private let viewerPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let terminalPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let terminalTabsButton = NSButton(checkboxWithTitle: NSLocalizedString("Open in a new tab", comment: "Settings checkbox"), target: nil, action: nil)
    private let firstClickButton = NSButton(checkboxWithTitle: NSLocalizedString("First click into Gubu also works in the sidebar, tabs and buttons", comment: "Settings checkbox"), target: nil, action: nil)
    private let selectionStylePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    /// One pop-up per key (⌘, ⌥, ⌥⌘): where a folder opened with it goes.
    private var openKeyPopUps: [OpenKeyRulesStore.Key: NSPopUpButton] = [:]
    private let sequentialTransfersButton = NSButton(checkboxWithTitle: NSLocalizedString("Copy and move one after another", comment: "Settings checkbox"), target: nil, action: nil)
    private let terminalConfirmButton = NSButton(checkboxWithTitle: NSLocalizedString("Ask before running scripts", comment: "Settings checkbox"), target: nil, action: nil)
    private let comparePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let editorLabel = NSTextField(labelWithString: "")
    private let chooseEditorButton = NSButton(title: NSLocalizedString("Choose…", comment: "Settings button: pick an editor application"), target: nil, action: nil)
    private let resetEditorButton = NSButton(title: NSLocalizedString("Use TextEdit", comment: "Settings button: reset the editor to TextEdit"), target: nil, action: nil)
    private let limitLabel = NSTextField(labelWithString: "50")
    private let limitStepper = NSStepper()
    private let versionLabel = NSTextField(labelWithString: "")

    /// The Keyboard tab.
    private let shortcutsEditor: ShortcutsEditorViewController

    public init(shortcutsEditor: ShortcutsEditorViewController) {
        self.shortcutsEditor = shortcutsEditor
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 745),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("Settings", comment: "Settings window title")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        TestWindowPlacement.place(window)

        super.init(window: window)
        configureContent()
        updateEditorLabel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(
        showHidden: Bool,
        foldersFirst: Bool,
        limit: Int,
        version: String,
        theme: Theme = .gubu
    ) {
        reloadThemes(selecting: theme.id)
        updateEditorLabel()
        showHiddenButton.state = showHidden ? .on : .off
        foldersFirstButton.state = foldersFirst ? .on : .off
        limitStepper.integerValue = limit
        limitLabel.stringValue = "\(limit)"
        versionLabel.stringValue = "Gubu \(version)"
        showWindow(nil)
        (window?.contentViewController as? SettingsTabViewController)?.fitWindow()
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Layout

    private func configureContent() {
        showHiddenButton.target = self
        showHiddenButton.action = #selector(showHiddenChanged(_:))
        foldersFirstButton.target = self
        foldersFirstButton.action = #selector(foldersFirstChanged(_:))

        let importFavoritesButton = NSButton(
            title: NSLocalizedString("Import Finder Favorites…", comment: "Settings button"),
            target: self,
            action: #selector(importFinderFavorites(_:))
        )
        importFavoritesButton.bezelStyle = .inline
        importFavoritesButton.controlSize = .small
        importFavoritesButton.toolTip = NSLocalizedString(
            "Add the folders from the Finder sidebar's Favorites to Gubu's sidebar. Needs Full Disk Access.",
            comment: "Settings tooltip"
        )

        showTrashButton.target = self
        showTrashButton.action = #selector(showTrashChanged(_:))
        showTrashButton.state = SidebarViewController.showsTrash ? .on : .off
        showTrashButton.toolTip = NSLocalizedString(
            "Adds the Trash under Locations. macOS only lets Gubu see what is in it with Full Disk Access.",
            comment: "Settings tooltip"
        )
        let fullDiskButton = NSButton(
            title: NSLocalizedString("Full Disk Access…", comment: "Settings button: open the privacy settings"),
            target: self,
            action: #selector(openFullDiskAccess(_:))
        )
        fullDiskButton.bezelStyle = .inline
        fullDiskButton.controlSize = .small
        fullDiskButton.toolTip = NSLocalizedString(
            "Opens System Settings ▸ Privacy & Security ▸ Full Disk Access, where you can switch it on for Gubu",
            comment: "Settings tooltip"
        )
        let trashNote = secondaryLabel(NSLocalizedString("Needs Full Disk Access.", comment: "Settings note next to the Trash option"))
        sharesUnderNetworkButton.target = self
        sharesUnderNetworkButton.action = #selector(sharesUnderNetworkChanged(_:))
        sharesUnderNetworkButton.state = SidebarViewController.sharesUnderNetwork ? .on : .off
        sharesUnderNetworkButton.toolTip = NSLocalizedString(
            "On: mounted shares are listed under their server in Network. Off: under Locations, as in Finder.",
            comment: "Settings tooltip"
        )
        // The note and its button go on a line of their own under the
        // checkbox: side by side they do not fit in German.
        trashNote.maximumNumberOfLines = 1
        let trashAccessRow = NSStackView(views: [trashNote, fullDiskButton])
        trashAccessRow.orientation = .horizontal
        trashAccessRow.spacing = 8
        trashAccessRow.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        let trashRow = NSStackView(views: [showTrashButton, trashAccessRow])
        trashRow.orientation = .vertical
        trashRow.alignment = .leading
        trashRow.spacing = 2
        trashRow.isHidden = !SidebarViewController.trashFeatureEnabled

        let resetButton = NSButton(
            title: NSLocalizedString("Reset All Folder Views…", comment: "Settings button"),
            target: self,
            action: #selector(resetFolderViews(_:))
        )
        resetButton.bezelStyle = .inline
        resetButton.controlSize = .small
        resetButton.toolTip = NSLocalizedString("Forget the view mode, sorting and grouping saved for individual folders", comment: "Settings tooltip")

        // Appearance
        themePopUp.target = self
        themePopUp.action = #selector(themeChanged(_:))
        themePopUp.widthAnchor.constraint(equalToConstant: 200).isActive = true
        themePopUp.toolTip = NSLocalizedString("Color scheme for the file lists", comment: "Settings tooltip")

        let newThemeButton = NSButton(title: NSLocalizedString("New…", comment: "Settings button: new custom theme"), target: self, action: #selector(newTheme(_:)))
        newThemeButton.toolTip = NSLocalizedString("Make your own theme, starting from the one chosen now", comment: "Settings tooltip")
        editThemeButton.target = self
        editThemeButton.action = #selector(editTheme(_:))
        editThemeButton.toolTip = NSLocalizedString("Change or delete your own theme; the built-in themes stay as they are", comment: "Settings tooltip")
        let themeRow = NSStackView(views: [
            NSTextField(labelWithString: NSLocalizedString("Theme:", comment: "Settings label")),
            themePopUp,
            newThemeButton,
            editThemeButton
        ])
        themeRow.orientation = .horizontal
        themeRow.spacing = 8

        let appearanceStack = NSStackView(views: [
            themeRow,
            secondaryLabel(
                NSLocalizedString(
                    "Themes set the colors of the file lists, the selection, the accent, the preview and the sidebar. Gubu, System, Crazy and the others are built in; New… makes your own.",
                    comment: "Settings explanation for themes"
                )
            )
        ])
        appearanceStack.orientation = .vertical
        appearanceStack.alignment = .leading
        appearanceStack.spacing = 8

        editorLabel.lineBreakMode = .byTruncatingMiddle
        editorLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        chooseEditorButton.target = self
        chooseEditorButton.action = #selector(chooseEditor(_:))
        chooseEditorButton.bezelStyle = .inline
        chooseEditorButton.controlSize = .small
        chooseEditorButton.toolTip = NSLocalizedString("Choose the application that opens files for editing", comment: "Settings tooltip")
        resetEditorButton.target = self
        resetEditorButton.action = #selector(resetEditor(_:))
        resetEditorButton.bezelStyle = .inline
        resetEditorButton.controlSize = .small
        resetEditorButton.toolTip = NSLocalizedString("Edit files with TextEdit again", comment: "Settings tooltip")
        showHiddenButton.toolTip = NSLocalizedString("Show files and folders whose names begin with a dot in every pane", comment: "Settings tooltip")
        foldersFirstButton.toolTip = NSLocalizedString("List folders above files, regardless of the sort column", comment: "Settings tooltip")

        let editorRow = NSStackView(views: [
            {
                let label = NSTextField(labelWithString: NSLocalizedString("Edit files with:", comment: "Settings label before the editor name"))
                label.toolTip = NSLocalizedString("The app that opens a file when you choose File › Edit (⌘E) or Edit in the right-click menu", comment: "Settings tooltip")
                return label
            }(),
            editorLabel,
            chooseEditorButton,
            resetEditorButton
        ])
        editorRow.orientation = .horizontal
        editorRow.spacing = 8

        // Language: "System" plus every translation in the bundle.
        languagePopUp.removeAllItems()
        languagePopUp.addItem(withTitle: NSLocalizedString("System", comment: "Language popup: follow the macOS language"))
        languagePopUp.lastItem?.representedObject = AppLanguage.system
        for code in AppLanguage.available() {
            languagePopUp.addItem(withTitle: AppLanguage.displayName(for: code))
            languagePopUp.lastItem?.representedObject = code
        }
        let currentLanguage = AppLanguage.current()
        if let index = languagePopUp.itemArray.firstIndex(where: { $0.representedObject as? String == currentLanguage }) {
            languagePopUp.selectItem(at: index)
        }
        languagePopUp.target = self
        languagePopUp.action = #selector(languageChanged(_:))
        languagePopUp.toolTip = NSLocalizedString(
            "Language of the interface. System uses the macOS language when Gubu has a translation for it, otherwise English.",
            comment: "Settings tooltip"
        )
        languageNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        languageNote.textColor = .secondaryLabelColor
        languageNote.stringValue = NSLocalizedString("Takes effect after restarting Gubu.", comment: "Settings note next to the language popup")
        languageNote.isHidden = true

        let languageRow = NSStackView(views: [
            NSTextField(labelWithString: NSLocalizedString("Language:", comment: "Settings label")),
            languagePopUp,
            languageNote
        ])
        languageRow.orientation = .horizontal
        languageRow.spacing = 8

        // Where View as Text shows files.
        viewerPopUp.removeAllItems()
        for placement in ViewerPlacement.allCases {
            viewerPopUp.addItem(withTitle: placement.title)
            viewerPopUp.lastItem?.representedObject = placement.rawValue
        }
        for item in viewerPopUp.itemArray {
            item.toolTip = (item.representedObject as? String) == ViewerPlacement.window.rawValue
                ? NSLocalizedString("Open the file in a separate text viewer window", comment: "Settings tooltip")
                : NSLocalizedString("Show the file in the preview area under the active pane, which follows the selection", comment: "Settings tooltip")
        }
        viewerPopUp.selectItem(at: ViewerPlacement.allCases.firstIndex(of: ViewerPlacement.current()) ?? 0)
        viewerPopUp.target = self
        viewerPopUp.action = #selector(viewerPlacementChanged(_:))
        viewerPopUp.toolTip = NSLocalizedString(
            "Where View as Text shows a file: in its own window, or in a preview area at the bottom of the active pane that follows the selection",
            comment: "Settings tooltip"
        )
        let viewerRow = NSStackView(views: [
            NSTextField(labelWithString: NSLocalizedString("View as Text (⌥⌘Y) opens files:", comment: "Settings label")),
            viewerPopUp
        ])
        viewerRow.orientation = .horizontal
        viewerRow.spacing = 8

        comparePopUp.removeAllItems()
        for placement in ComparePlacement.allCases {
            comparePopUp.addItem(withTitle: placement.title)
            comparePopUp.lastItem?.representedObject = placement.rawValue
        }
        for item in comparePopUp.itemArray {
            item.toolTip = (item.representedObject as? String) == ComparePlacement.window.rawValue
                ? NSLocalizedString("Compare the two files in a separate window", comment: "Settings tooltip")
                : NSLocalizedString("Show one file in each pane's preview area, side by side, with the differences marked", comment: "Settings tooltip")
        }
        comparePopUp.selectItem(at: ComparePlacement.allCases.firstIndex(of: ComparePlacement.current()) ?? 0)
        comparePopUp.target = self
        comparePopUp.action = #selector(comparePlacementChanged(_:))
        comparePopUp.toolTip = NSLocalizedString(
            "Where Compare Files shows two files: side by side in the preview areas at the bottom of both panes, or in its own window",
            comment: "Settings tooltip"
        )
        let compareRow = NSStackView(views: [
            NSTextField(labelWithString: NSLocalizedString("Compare Files (⌥⇧⌘C) shows files:", comment: "Settings label")),
            comparePopUp
        ])
        compareRow.orientation = .horizontal
        compareRow.spacing = 8

        // Terminal
        terminalPopUp.removeAllItems()
        for app in TerminalOpener.installed() {
            terminalPopUp.addItem(withTitle: app.name)
            terminalPopUp.lastItem?.representedObject = app.bundleID
            terminalPopUp.lastItem?.toolTip = app.canRunCommands
                ? nil
                : String(format: NSLocalizedString("%@ cannot be handed a command, so scripts run in Terminal", comment: "Settings tooltip; terminal name"), app.name)
        }
        terminalPopUp.selectItem(withTitle: TerminalOpener.current.name)
        terminalPopUp.target = self
        terminalPopUp.action = #selector(terminalChanged(_:))
        terminalPopUp.toolTip = NSLocalizedString("The terminal app that Open in Terminal (⌃⌘T) and Run in Terminal use; only installed ones are listed", comment: "Settings tooltip")
        terminalTabsButton.target = self
        terminalTabsButton.action = #selector(terminalTabsChanged(_:))
        terminalTabsButton.state = TerminalSettings.shared.opensTabs ? .on : .off
        terminalTabsButton.toolTip = NSLocalizedString("Open folders and scripts in a new tab of iTerm's front window instead of a new window. macOS asks once whether Gubu may control iTerm.", comment: "Settings tooltip")
        terminalTabsButton.isHidden = !TerminalOpener.current.supportsTabs
        terminalConfirmButton.target = self
        terminalConfirmButton.action = #selector(terminalConfirmChanged(_:))
        terminalConfirmButton.state = TerminalSettings.shared.confirmsRun ? .on : .off
        terminalConfirmButton.toolTip = NSLocalizedString("Show the command and ask before Run in Terminal starts a script", comment: "Settings tooltip")
        firstClickButton.target = self
        firstClickButton.action = #selector(firstClickChanged(_:))
        firstClickButton.state = ClickThroughWindow.firstClickEverywhere ? .on : .off
        firstClickButton.toolTip = NSLocalizedString("Off, as in Finder: coming from another app, a click on a file selects it at once, while a click on the sidebar, a tab or a button only brings Gubu forward. On: those react to the first click too.", comment: "Settings tooltip")
        // Selecting files: Finder's way or Total Commander's.
        for style in SelectionStyle.allCases {
            selectionStylePopUp.addItem(withTitle: style.title)
            selectionStylePopUp.lastItem?.representedObject = style.rawValue
        }
        selectionStylePopUp.target = self
        selectionStylePopUp.action = #selector(selectionStyleChanged(_:))
        selectionStylePopUp.toolTip = NSLocalizedString("As in Total Commander: a cursor moves over the files, and marked ones are what commands act on; with none marked, it is the one under the cursor. Space, Insert, ⇧↓ or a ⌘-click marks a file.\n\nRight mouse button: a right-click or dragging with the right button marks, and marks stay when you click elsewhere. The left button only moves the cursor and drags files. Hold the right button or ⌃-click for the context menu.\n\nLeft mouse button: a frame drawn with the left button marks, and a plain click takes all marks away, as in Windows. A right-click opens the context menu.\n\nQuick Look is then on ⌘Y, or F3 in the Classic Commander shortcuts.", comment: "Settings tooltip")
        updateSelectionStylePopUp()
        observers.add(NotificationCenter.default.addObserver(forName: .gubuSelectionStyleDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSelectionStylePopUp() }
        })
        let selectionStyleRow = NSStackView(views: [
            NSTextField(labelWithString: NSLocalizedString("Select files:", comment: "Settings label before a pop-up: as in Finder or as in Total Commander")),
            selectionStylePopUp
        ])
        selectionStyleRow.orientation = .horizontal
        selectionStyleRow.spacing = 8
        // Opening a folder with a key held: one row per key.
        let openKeyLabel = NSTextField(labelWithString: NSLocalizedString("Open a folder with a key held:", comment: "Settings label above the three pop-ups for ⌘, ⌥ and ⌥⌘"))
        let openKeyGrid = NSGridView()
        openKeyGrid.rowSpacing = 4
        openKeyGrid.columnSpacing = 8
        for (key, symbol) in [(OpenKeyRulesStore.Key.command, "⌘"), (.option, "⌥"), (.both, "⌥⌘")] {
            let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            for destination in [OpenDestination.newTabInOtherPane, .otherPane, .newTab, .here] {
                popUp.addItem(withTitle: destination.title)
                popUp.lastItem?.representedObject = destination.rawValue
            }
            popUp.target = self
            popUp.action = #selector(openKeyChanged(_:))
            popUp.identifier = NSUserInterfaceItemIdentifier(key.rawValue)
            popUp.toolTip = NSLocalizedString("Where a folder opens when this key is held while you double-click it, click it in the sidebar or the path bar, click Back, Forward or Enclosing Folder, or press Return. A key a shortcut layout uses with Return keeps that command.", comment: "Settings tooltip")
            popUp.setAccessibilityLabel(String(format: NSLocalizedString("Open a folder with %@ held", comment: "Accessibility label of a settings pop-up; %@ is ⌘, ⌥ or ⌥⌘"), symbol))
            openKeyPopUps[key] = popUp
            let label = NSTextField(labelWithString: symbol)
            label.alignment = .right
            openKeyGrid.addRow(with: [label, popUp])
        }
        openKeyGrid.column(at: 0).xPlacement = .trailing
        let openKeyStack = NSStackView(views: [openKeyLabel, openKeyGrid])
        openKeyStack.orientation = .vertical
        openKeyStack.alignment = .leading
        openKeyStack.spacing = 4
        updateOpenKeyPopUps()
        observers.add(NotificationCenter.default.addObserver(forName: .gubuOpenKeyRulesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateOpenKeyPopUps() }
        })
        sequentialTransfersButton.target = self
        sequentialTransfersButton.action = #selector(sequentialTransfersChanged(_:))
        sequentialTransfersButton.state = TransferQueue.shared.isSequential ? .on : .off
        sequentialTransfersButton.toolTip = NSLocalizedString("Off: every copy or move starts at once. On: they wait in one queue for both panes and run one at a time.", comment: "Settings tooltip")
        observers.add(NotificationCenter.default.addObserver(forName: TransferQueue.modeDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sequentialTransfersButton.state = TransferQueue.shared.isSequential ? .on : .off
            }
        })
        let terminalRow = NSStackView(views: [
            NSTextField(labelWithString: NSLocalizedString("Terminal:", comment: "Settings label")),
            terminalPopUp,
            terminalTabsButton
        ])
        terminalRow.orientation = .horizontal
        terminalRow.spacing = 8

        // Activity
        let activityHeader = header(NSLocalizedString("Activity", comment: "Settings section header"))
        activityHeader.toolTip = NSLocalizedString("The log of copies, moves and other operations, and how much of it Undo remembers", comment: "Settings tooltip")
        limitStepper.minValue = 10
        limitStepper.maxValue = 500
        limitStepper.increment = 10
        limitStepper.target = self
        limitStepper.action = #selector(limitChanged(_:))
        limitStepper.toolTip = NSLocalizedString("How many finished operations the activity log keeps", comment: "Settings tooltip")
        limitLabel.alignment = .right
        limitLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        limitLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true

        let limitRow = NSStackView(views: [
            NSTextField(labelWithString: NSLocalizedString("Remember recent operations:", comment: "Settings label before a number")),
            limitLabel,
            limitStepper
        ])
        limitRow.orientation = .horizontal
        limitRow.spacing = 8

        let clearButton = NSButton(
            title: NSLocalizedString("Clear Activity Log", comment: "Settings button"),
            target: self,
            action: #selector(clearActivity(_:))
        )
        clearButton.bezelStyle = .inline
        clearButton.controlSize = .small
        clearButton.toolTip = NSLocalizedString("Remove all entries from the activity log", comment: "Settings tooltip")

        // Version and license, at the foot of General.
        versionLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        versionLabel.toolTip = NSLocalizedString("The installed version of Gubu", comment: "Settings tooltip")
        let license = secondaryLabel(
            NSLocalizedString(
                "© 2026 Clemens Schmiegel. Free to use under the PolyForm Shield License 1.0.0, except in competing products. Based on OpenLift (MIT License); the licenses of OpenLift and the other third-party code are in Third-Party Notices.",
                comment: "Settings about text"
            )
        )
        license.toolTip = NSLocalizedString("Gubu is licensed under the PolyForm Shield License 1.0.0: free to use, change and share for any purpose except providing a competing product. OpenLift's MIT License and the other third-party licenses are in THIRD_PARTY_NOTICES.md inside the app", comment: "Settings tooltip")

        let tabs: [(String, String, String, [NSView])] = [
            (NSLocalizedString("General", comment: "Settings tab"), "gearshape", "general", [
                languageRow,
                firstClickButton,
                separator(),
                activityHeader,
                limitRow,
                clearButton,
                separator(),
                versionLabel,
                license
            ]),
            (NSLocalizedString("Appearance", comment: "Settings tab"), "paintbrush", "appearance", [
                appearanceStack
            ]),
            (NSLocalizedString("Files & Folders", comment: "Settings tab"), "folder", "files", [
                selectionStyleRow,
                showHiddenButton,
                foldersFirstButton,
                sequentialTransfersButton,
                openKeyStack,
                separator(),
                trashRow,
                sharesUnderNetworkButton,
                separator(),
                importFavoritesButton,
                resetButton
            ]),
            (NSLocalizedString("Apps", comment: "Settings tab: editor, terminal, viewer and comparison"), "macwindow.on.rectangle", "apps", [
                editorRow,
                terminalRow,
                terminalConfirmButton,
                separator(),
                viewerRow,
                compareRow
            ])
        ]

        let tabController = SettingsTabViewController()
        tabController.tabStyle = .toolbar
        for (title, symbol, id, views) in tabs {
            let stack = NSStackView(views: views)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 10
            stack.translatesAutoresizingMaskIntoConstraints = false
            Self.shareTooltips(in: stack)

            let page = NSViewController()
            page.view = NSView()
            page.view.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: page.view.topAnchor, constant: 20),
                stack.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: 20),
                stack.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -20),
                stack.bottomAnchor.constraint(equalTo: page.view.bottomAnchor, constant: -20),
                page.view.widthAnchor.constraint(equalToConstant: Self.pageWidth)
            ])
            for case let label as NSTextField in views where label.maximumNumberOfLines == 0 && !label.isEditable {
                label.preferredMaxLayoutWidth = Self.pageWidth - 40
            }
            page.title = title
            let item = NSTabViewItem(viewController: page)
            item.label = title
            item.identifier = id
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabController.addTabViewItem(item)
        }
        let keyboard = NSTabViewItem(viewController: shortcutsEditor)
        keyboard.label = shortcutsEditor.title ?? ""
        keyboard.identifier = Self.keyboardTabID
        keyboard.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: keyboard.label)
        tabController.addTabViewItem(keyboard)
        tabController.onSelect = { [weak self] id in
            if id == Self.keyboardTabID { self?.shortcutsEditor.reload() }
        }
        window?.contentViewController = tabController
        window?.toolbarStyle = .preference
    }

    static let keyboardTabID = "keyboard"

    /// Shows the Keyboard tab, where the shortcuts are edited.
    public func showKeyboardTab() {
        guard let tabs = window?.contentViewController as? SettingsTabViewController,
              let index = tabs.tabViewItems.firstIndex(where: { ($0.identifier as? String) == Self.keyboardTabID }) else { return }
        tabs.selectedTabViewItemIndex = index
        shortcutsEditor.reload()
        tabs.fitWindow()
    }

    /// Width of every settings tab; each tab is as tall as it needs.
    static let pageWidth: CGFloat = 540

    @objc private func terminalChanged(_ sender: NSPopUpButton) {
        guard let bundleID = sender.selectedItem?.representedObject as? String else { return }
        TerminalSettings.shared.bundleID = bundleID
        terminalTabsButton.isHidden = !TerminalOpener.current.supportsTabs
    }

    @objc private func terminalTabsChanged(_ sender: NSButton) {
        TerminalSettings.shared.opensTabs = sender.state == .on
    }

    @objc private func openKeyChanged(_ sender: NSPopUpButton) {
        guard let key = sender.identifier.flatMap({ OpenKeyRulesStore.Key(rawValue: $0.rawValue) }),
              let destination = (sender.selectedItem?.representedObject as? String).flatMap(OpenDestination.init(rawValue:)) else { return }
        OpenKeyRulesStore.shared.set(destination, for: key)
    }

    private func updateOpenKeyPopUps() {
        for (key, popUp) in openKeyPopUps {
            let raw = OpenKeyRulesStore.shared.destination(for: key).rawValue
            popUp.selectItem(at: popUp.itemArray.firstIndex { $0.representedObject as? String == raw } ?? 0)
        }
    }

    @objc private func firstClickChanged(_ sender: NSButton) {
        ClickThroughWindow.firstClickEverywhere = sender.state == .on
    }

    private func updateSelectionStylePopUp() {
        selectionStylePopUp.selectItem(at: SelectionStyle.allCases.firstIndex(of: SelectionStyle.current()) ?? 0)
    }

    @objc private func selectionStyleChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let style = SelectionStyle(rawValue: raw) else { return }
        SelectionStyle.setCurrent(style)
    }

    @objc private func sequentialTransfersChanged(_ sender: NSButton) {
        TransferQueue.shared.isSequential = sender.state == .on
    }

    @objc private func terminalConfirmChanged(_ sender: NSButton) {
        TerminalSettings.shared.confirmsRun = sender.state == .on
    }

    /// Every label in a row gets the tooltip of the control it describes,
    /// so hovering the text explains the setting as well as the control.
    private static func shareTooltips(in view: NSView) {
        if let stack = view as? NSStackView, stack.orientation == .horizontal {
            let tip = stack.arrangedSubviews.first { !($0 is NSTextField && !($0 is NSSearchField) && ($0 as? NSTextField)?.isEditable == false) && $0.toolTip != nil }?.toolTip
            for case let label as NSTextField in stack.arrangedSubviews where !label.isEditable && label.toolTip == nil {
                label.toolTip = tip
            }
        }
        view.subviews.forEach { shareTooltips(in: $0) }
    }

    private func header(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 1)
        return label
    }

    private func secondaryLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: Self.pageWidth - 40).isActive = true
        return box
    }

    // MARK: - Actions

    @objc private func chooseEditor(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = NSLocalizedString("Use Editor", comment: "Open panel button for choosing an editor")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        EditorStore.shared.setApplicationPath(url.path)
        updateEditorLabel()
    }

    @objc private func resetEditor(_ sender: Any?) {
        EditorStore.shared.resetToDefault()
        updateEditorLabel()
    }

    private func updateEditorLabel() {
        editorLabel.stringValue = EditorStore.shared.displayName
        editorLabel.toolTip = EditorStore.shared.resolvedApplicationPath
        resetEditorButton.isEnabled = EditorStore.shared.isCustomized
    }

    @objc private func languageChanged(_ sender: NSPopUpButton) {
        guard let choice = sender.selectedItem?.representedObject as? String else { return }
        AppLanguage.setCurrent(choice)
        languageNote.isHidden = false
    }

    @objc private func comparePlacementChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let placement = ComparePlacement(rawValue: raw) else { return }
        ComparePlacement.setCurrent(placement)
    }

    @objc private func viewerPlacementChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let placement = ViewerPlacement(rawValue: raw) else { return }
        ViewerPlacement.setCurrent(placement)
    }

    @objc private func themeChanged(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String,
              let theme = ThemeStore.shared.theme(withID: id) else { return }
        onThemeChanged?(theme)
        updateEditThemeButton()
    }

    /// Built-in themes, then the user's own, with the given one selected.
    private func reloadThemes(selecting id: String) {
        themePopUp.removeAllItems()
        for theme in Theme.builtIn {
            themePopUp.addItem(withTitle: theme.localizedName)
            themePopUp.lastItem?.representedObject = theme.id
        }
        let custom = ThemeStore.shared.custom
        if !custom.isEmpty {
            themePopUp.menu?.addItem(.separator())
            for theme in custom {
                themePopUp.addItem(withTitle: theme.name)
                themePopUp.lastItem?.representedObject = theme.id
            }
        }
        if let index = themePopUp.itemArray.firstIndex(where: { $0.representedObject as? String == id }) {
            themePopUp.selectItem(at: index)
        }
        updateEditThemeButton()
    }

    private var selectedTheme: Theme {
        (themePopUp.selectedItem?.representedObject as? String).flatMap(ThemeStore.shared.theme(withID:)) ?? ThemeStore.shared.current
    }

    private func updateEditThemeButton() {
        editThemeButton.isEnabled = !selectedTheme.isBuiltIn
    }

    @objc private func newTheme(_ sender: Any?) {
        let base = selectedTheme
        let name = String(format: NSLocalizedString("%@ Copy", comment: "Name of a new theme made from another; %@ is its name"), base.localizedName)
        openThemeEditor(base.customCopy(named: name), original: base, isNew: true)
    }

    @objc private func editTheme(_ sender: Any?) {
        let theme = selectedTheme
        guard !theme.isBuiltIn else { return }
        openThemeEditor(theme, original: theme, isNew: false)
    }

    private func openThemeEditor(_ theme: Theme, original: Theme, isNew: Bool) {
        guard let window else { return }
        let editor = ThemeEditorWindowController(theme: theme, original: original, isNew: isNew)
        editor.onPreview = { [weak self] theme in self?.onThemePreview?(theme) }
        editor.onSave = { [weak self] theme in
            ThemeStore.shared.save(theme)
            self?.onThemesEdited?()
            self?.onThemeChanged?(theme)
            self?.reloadThemes(selecting: theme.id)
            self?.themeEditor = nil
        }
        editor.onDelete = { [weak self] id in
            ThemeStore.shared.delete(id: id)
            let current = ThemeStore.shared.current
            self?.onThemesEdited?()
            self?.onThemeChanged?(current)
            self?.reloadThemes(selecting: current.id)
            self?.themeEditor = nil
        }
        themeEditor = editor
        onThemePreview?(theme)
        if let sheet = editor.window {
            window.beginSheet(sheet) { [weak self] _ in self?.themeEditor = nil }
        }
    }

    @objc private func showTrashChanged(_ sender: NSButton) {
        SidebarViewController.showsTrash = sender.state == .on
    }

    @objc private func sharesUnderNetworkChanged(_ sender: NSButton) {
        SidebarViewController.sharesUnderNetwork = sender.state == .on
    }

    @objc private func openFullDiskAccess(_ sender: Any?) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func showHiddenChanged(_ sender: NSButton) {
        onShowHiddenChanged?(sender.state == .on)
    }

    @objc private func foldersFirstChanged(_ sender: NSButton) {
        onFoldersFirstChanged?(sender.state == .on)
    }

    @objc private func limitChanged(_ sender: NSStepper) {
        limitLabel.stringValue = "\(sender.integerValue)"
        onLimitsChanged?(sender.integerValue)
    }

    @objc private func clearActivity(_ sender: Any?) {
        ActivityLog.shared.clear()
    }

    @objc private func importFinderFavorites(_ sender: Any?) {
        onImportFinderFavorites?()
    }


    @objc private func resetFolderViews(_ sender: Any?) {
        onResetFolderViews?()
    }
}

/// Settings tabs in the toolbar; the window takes each tab's height, so a
/// short tab leaves no empty space and the window fits small screens.
@MainActor
private final class SettingsTabViewController: NSTabViewController {
    /// Called with the identifier of the tab chosen.
    var onSelect: ((String) -> Void)?

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let id = tabViewItem?.identifier as? String { onSelect?(id) }
        fitWindow()
    }

    /// Makes the window as big as the tab shown, keeping its top edge.
    func fitWindow() {
        let index = selectedTabViewItemIndex
        guard index >= 0, index < tabViewItems.count,
              let view = tabViewItems[index].view, let window = view.window ?? self.view.window else { return }
        view.layoutSubtreeIfNeeded()
        let preferred = tabViewItems[index].viewController?.preferredContentSize ?? .zero
        let size = preferred == .zero ? view.fittingSize : preferred
        let contentRect = window.contentRect(forFrameRect: window.frame)
        let newFrame = window.frameRect(forContentRect: NSRect(
            x: contentRect.minX,
            y: contentRect.maxY - size.height,
            width: size.width,
            height: size.height
        ))
        window.setFrame(newFrame, display: true, animate: window.isVisible)
    }
}
