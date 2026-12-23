import AppKit
import GubuCore
import GubuUI

/// Owns the browser window: sidebar, two tabbed panes, toolbar and command routing.
///
/// Mirrors a classic dual-pane manager's window controller: one hub validates
/// and executes commands from the menu, toolbar and keyboard.
@MainActor
public final class MainWindowController: NSWindowController {
    private let sidebarViewController: SidebarViewController
    private let leftTabs: BrowserTabsViewController
    private let rightTabs: BrowserTabsViewController
    private let rootSplit: NSSplitViewController
    private let panesSplit: NSSplitViewController
    private let stateStore: WindowStateStore
    private let viewSettingsStore: ViewSettingsStore
    let history = OperationHistory()
    private var activityWindowController: ActivityWindowController?
    private var infoWindowController: InfoWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var shortcutsEditor: ShortcutsEditorViewController?
    private var searchWindowController: AdvancedSearchWindowController?
    private var remoteConnectionController: RemoteConnectionWindowController?
    private var folderCompareController: FolderCompareWindowController?
    private var favoritesEditor: FavoritesEditorWindowController?
    private var fileCompareController: FileCompareWindowController?
    private var textViewers: [TextViewerWindowController] = []
    private let bookmarkStore = RemoteBookmarkStore()
    private let themeStore = ThemeStore.shared
    let listTextSizeStore = ListTextSizeStore.shared
    private(set) var currentTheme = Theme.gubu
    private let shortcuts = ShortcutStore()

    private(set) var isSinglePane = false
    private var activePaneIndex = 0
    /// Swallows Tab so focus cycles between the two file panes only.
    nonisolated(unsafe) private var tabKeyMonitor: Any?

    var activeTabs: BrowserTabsViewController {
        activePaneIndex == 0 ? leftTabs : rightTabs
    }

    private var otherTabs: BrowserTabsViewController {
        activePaneIndex == 0 ? rightTabs : leftTabs
    }

    var activePane: BrowserPaneViewController { activeTabs.activePane }
    var otherPane: BrowserPaneViewController { otherTabs.activePane }
    private var allPanes: [BrowserPaneViewController] { leftTabs.panes + rightTabs.panes }

    public init(stateStore: WindowStateStore = WindowStateStore()) {
        self.stateStore = stateStore
        BrowserModel.onVisit = { model in RecentFolders().add(model.directory.path) }
        let settingsStore = ViewSettingsStore()
        viewSettingsStore = settingsStore

        let provider = LocalFileProvider()
        let state = stateStore.load()

        sidebarViewController = SidebarViewController()
        leftTabs = BrowserTabsViewController(
            provider: provider,
            settingsStore: settingsStore,
            initialTabs: state.leftTabs ?? [state.left],
            activeTab: state.leftActiveTab ?? 0
        )
        rightTabs = BrowserTabsViewController(
            provider: provider,
            settingsStore: settingsStore,
            initialTabs: state.rightTabs ?? [state.right],
            activeTab: state.rightActiveTab ?? 0
        )

        panesSplit = NSSplitViewController()
        rootSplit = NSSplitViewController()

        let window = ClickThroughWindow(
            contentRect: state.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Gubu"
        window.minSize = NSSize(width: 720, height: 420)
        window.tabbingMode = .disallowed

        super.init(window: window)
        window.delegate = self
        TestWindowPlacement.placeMainWindow(window)

        configureSplitView(state: state)
        configurePanes()
        configureSidebar()
        configureToolbar()
        observeModels()
        installTabKeyMonitor()
        applyTheme(themeStore.current, persist: false)
        rebuildThemeMenu()
        showListTextSize()
        NotificationCenter.default.addObserver(
            self, selector: #selector(listTextSizeDidChange(_:)), name: .gubuListTextSizeDidChange, object: nil
        )
        updateWindowTitle()
        TestWindowPlacement.placeMainWindow(window)

        if state.singlePane {
            isSinglePane = true
            panesSplit.splitViewItems.last?.isCollapsed = true
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let total = self.panesSplit.splitView.bounds.width
            if total > 0, !self.isSinglePane {
                self.panesSplit.splitView.setPosition(total * state.splitRatio, ofDividerAt: 0)
            }
            if state.sidebarWidth > 0 {
                let width = min(max(state.sidebarWidth, 160), 340)
                self.rootSplit.splitView.setPosition(width, ofDividerAt: 0)
            }
            self.activatePane(self.activePaneIndex)
            let tabs = self.activePaneIndex == 0 ? self.leftTabs : self.rightTabs
            tabs.activePane.activate()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func configureSplitView(state: WindowState) {
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarViewController)
        sidebarItem.minimumThickness = 160
        sidebarItem.maximumThickness = 340
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = .init(260)

        let panesItem = NSSplitViewItem(viewController: panesSplit)
        panesItem.minimumThickness = 320
        panesItem.holdingPriority = .init(250)

        rootSplit.splitView.isVertical = true
        rootSplit.addSplitViewItem(sidebarItem)
        rootSplit.addSplitViewItem(panesItem)

        let leftItem = NSSplitViewItem(viewController: leftTabs)
        leftItem.minimumThickness = 260
        let rightItem = NSSplitViewItem(viewController: rightTabs)
        rightItem.minimumThickness = 260

        let panesSplitView = PanesSplitView()
        panesSplitView.reservedRects = { [weak leftTabs, weak rightTabs] in
            [leftTabs?.junctionRectInWindow, rightTabs?.junctionRectInWindow].compactMap { $0 }
        }
        panesSplit.splitView = panesSplitView
        panesSplit.splitView.isVertical = true
        panesSplit.splitView.dividerStyle = .thin
        panesSplit.addSplitViewItem(leftItem)
        panesSplit.addSplitViewItem(rightItem)

        window?.contentViewController = rootSplit
        window?.setFrame(state.frame, display: true)
    }

    private func configurePanes() {
        leftTabs.onActivate = { [weak self] in self?.activatePane(0) }
        rightTabs.onActivate = { [weak self] in self?.activatePane(1) }
        leftTabs.onOperation = { [weak self] record in self?.history.record(record) }
        leftTabs.onOpenPreviewInWindow = { [weak self] url in self?.openViewer(url) }
        leftTabs.previewStorageKey = "Gubu.preview.left"
        rightTabs.previewStorageKey = "Gubu.preview.right"
        setUpLinkedPreviewDividers()
        setUpPreviewComparison()
        for (source, target) in [(leftTabs, rightTabs), (rightTabs, leftTabs)] {
            source.onCopyTabToOtherSide = { [weak source, weak target] index in
                guard let source, let target, let model = source.copyOfTab(index) else { return }
                target.attachTab(model)
            }
            // A terminal tab dragged to the other side's bottom area moves
            // there, still running.
            target.onDropTerminal = { [weak source, weak target] bar, index, position in
                guard let source, let target, bar == source.bottomBarIdentifier,
                      let session = source.detachTerminal(atBarIndex: index) else { return }
                target.attachTerminal(session, at: position)
            }
            target.onDropTab = { [weak source, weak target] bar, index, position, copying in
                guard let source, let target, bar == source.tabBarIdentifier else { return }
                // Option-drag copies the tab; a plain drag moves it.
                guard let model = copying ? source.copyOfTab(index) : source.detachTab(index) else { return }
                target.attachTab(model, at: position)
            }
        }
        TagsMenu.setSelectionTagsProvider { [weak self] in
            guard let self else { return [] }
            return FileTags.union(of: self.itemsToTag)
        }
        rightTabs.onOpenPreviewInWindow = { [weak self] url in self?.openViewer(url) }
        rightTabs.onOperation = { [weak self] record in self?.history.record(record) }

        history.onChange = { [weak self] in
            guard let self else { return }
            self.leftTabs.panes.forEach { $0.model.reload() }
            self.rightTabs.panes.forEach { $0.model.reload() }
        }
        history.onError = { [weak self] error in
            self?.presentOperationError(error)
        }

        let appSettings = AppSettingsStore.shared
        history.limit = appSettings.settings.undoLimit
        ActivityLog.shared.limit = appSettings.settings.activityLimit
        appSettings.onChange = { [weak self] settings in
            self?.history.limit = settings.undoLimit
            ActivityLog.shared.limit = settings.activityLimit
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(volumeDidUnmount(_:)),
            name: NSWorkspace.didUnmountNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRevealInOtherPane(_:)),
            name: .gubuRevealInOtherPane,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenInOtherPane(_:)),
            name: .gubuOpenInOtherPane,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenInNewTabInOtherPane(_:)),
            name: .gubuOpenInNewTabInOtherPane,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleGetInfo(_:)),
            name: .gubuGetInfo,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAdvancedSearch(_:)),
            name: .gubuAdvancedSearch,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOpenArchive(_:)),
            name: .gubuOpenArchive,
            object: nil
        )
    }

    private func configureSidebar() {
        sidebarViewController.onSelectServer = { [weak self] server in
            self?.mountShare(server.url)
        }
        sidebarViewController.savedServers = { [weak self] in self?.bookmarkStore.load() ?? [] }
        sidebarViewController.isServerConnected = { [weak self] bookmark in
            self?.isConnected(bookmark) ?? false
        }
        sidebarViewController.onSelectBookmark = { [weak self] bookmark in
            self?.openSavedServer(bookmark)
        }
        sidebarViewController.onDisconnectBookmark = { [weak self] bookmark in
            self?.disconnect(bookmark)
        }
        sidebarViewController.folderOfDraggedTab = { [weak self] tab in
            guard let self else { return nil }
            let parts = tab.split(separator: "|")
            guard parts.count == 2, let index = Int(parts[1]),
                  let tabs = [self.leftTabs, self.rightTabs].first(where: { $0.tabBarIdentifier == parts[0] }),
                  index >= 0, index < tabs.panes.count else { return nil }
            let model = tabs.panes[index].model
            guard !model.isSearchResults, !model.isRemote, !model.isArchive, model.directory.isFileURL else { return nil }
            return model.directory
        }
        sidebarViewController.onForgetBookmark = { [weak self] bookmark in
            self?.bookmarkStore.remove(bookmark.id)
            self?.sidebarViewController.reloadFavorites()
        }
        for tabs in [leftTabs, rightTabs] {
            tabs.onTabsChanged = { [weak self] in self?.sidebarViewController.reloadFavorites() }
        }
        sidebarViewController.onConfigureFavorites = { [weak self] in self?.configureFavorites(nil) }
        sidebarViewController.onEject = { [weak self] url in
            self?.eject(url)
        }
        sidebarViewController.onOpenWorkspace = { [weak self] workspace in
            self?.openWorkspace(workspace)
        }
        sidebarViewController.onUpdateWorkspace = { [weak self] workspace in
            self?.updateWorkspace(workspace)
        }
        sidebarViewController.onSaveWorkspace = { [weak self] in
            self?.saveTabsAsWorkspace(nil)
        }
        sidebarViewController.onSaveUnsavedWorkspace = { [weak self] workspace in
            self?.askToSave(workspace)
        }
        sidebarViewController.onTagged = { [weak self] in
            self?.allPanes.forEach { $0.model.reload() }
        }
        sidebarViewController.onSelectTag = { [weak self] tag in
            self?.showItems(taggedWith: tag)
        }
        sidebarViewController.onSelectRecents = { [weak self] in
            self?.showRecents()
        }
        // Files dropped on a sidebar folder go in by the panes' own drop
        // rules; the pane that takes them shows the progress.
        sidebarViewController.onFileDragOperation = { [weak self] urls, folder, modifiers in
            self?.sidebarDropPane?.dropOperation(for: urls, into: folder, modifiers: modifiers) ?? []
        }
        sidebarViewController.onFileDrop = { [weak self] urls, folder, modifiers in
            self?.sidebarDropPane?.drop(urls, into: folder, modifiers: modifiers) ?? false
        }
        sidebarViewController.onSelect = { [weak self] url in
            self?.showFolder(url)
        }
        sidebarViewController.onOpenLocation = { [weak self] url, destination in
            self?.showFolder(url, in: destination)
        }
    }

    /// The pane that carries out a drop on a sidebar folder: the active
    /// one, or the other one while the active one shows a server or an
    /// archive, which cannot copy local files.
    private var sidebarDropPane: BrowserPaneViewController? {
        [activePane, otherPane].first { $0.acceptsFileDrops }
    }

    /// Shows a local folder in the active pane, or in a new tab when that
    /// pane lists search results, a server or an archive. With ⌘ or ⌥
    /// held it opens where `destination` says, as a folder in the list does.
    private func showFolder(_ url: URL, in destination: OpenDestination = .here) {
        guard destination == .here else {
            activePane.openFolder(url, in: destination)
            return
        }
        if activePane.model.isSearchResults || activePane.model.isRemote || activePane.model.isArchive {
            activeTabs.newTab(at: url)
        } else {
            activePane.model.navigate(to: url)
        }
        activePane.activate()
    }

    private func configureToolbar() {
        guard let window else { return }
        let toolbar = NSToolbar(identifier: "GubuToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        window.toolbar = toolbar
        window.toolbarStyle = .unified
    }

    private func observeModels() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(browserModelDidChange(_:)),
            name: .gubuBrowserModelDidChange,
            object: nil
        )
    }

    private func activatePane(_ index: Int) {
        activePaneIndex = index
        leftTabs.activePane.isActivePane = index == 0
        rightTabs.activePane.isActivePane = index == 1
        updateWindowTitle()
    }

    deinit {
        if let tabKeyMonitor {
            NSEvent.removeMonitor(tabKeyMonitor)
        }
    }

    // MARK: - Keyboard focus

    /// Tab and Shift-Tab cycle the two panes, never the sidebar, toolbar or
    /// tab bar. Text fields keep working normally because Tab is a focus
    /// command there too: editing ends and the other pane takes focus.
    private func installTabKeyMonitor() {
        tabKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let handled = MainActor.assumeIsolated {
                self?.handleTabKey(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    eventWindow: event.window
                ) == true || self?.handleNumberKey(event) == true
            }
            return handled ? nil : event
        }
    }

    /// In the Classic Commander layout, and layouts made from it, ⌥ with a
    /// digit is a function key or goes to a tab. Not where text is typed: ⌥5 is [ there on
    /// a German keyboard.
    private func handleNumberKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.option), NumberKeys.use() != .off,
              shortcuts.preset.isCommander, event.window === window, window != nil,
              !terminalHasFocus, (window?.firstResponder as? NSTextView)?.isEditable != true else { return false }
        if NumberKeys.use() == .functionKeys { return MenuKeyRouting.performNumberKey(event) }
        guard !MenuKeyRouting.hasCommand(for: event), let index = NumberKeys.tabIndex(
            code: event.keyCode, modifiers: ShortcutModifiers(flags: event.modifierFlags), count: activeTabs.panes.count
        ) else { return false }
        activeTabs.selectTab(index)
        return true
    }

    #if DEBUG
    /// Test runs: a key of the digit row, pressed in this window. When it
    /// runs no command it goes on to the focused view, as typed.
    func testNumberKey(code: UInt16, characters: String, modifiers: ShortcutModifiers) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.eventFlags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return false }
        if handleNumberKey(event) { return true }
        if !characters.isEmpty { window?.sendEvent(event) }
        return false
    }

    /// Test runs: the text being typed, or nil when no field is edited.
    var testEditedText: String? {
        guard let text = window?.firstResponder as? NSTextView, text.isEditable else { return nil }
        return text.string
    }
    #endif

    private func handleTabKey(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        eventWindow: NSWindow?
    ) -> Bool {
        // Events posted by the test harness carry no window; treat them as
        // belonging to this window (the app has one main window).
        guard keyCode == 48,
              eventWindow === window || eventWindow == nil,
              let window else { return false }
        // In a terminal Tab completes; it does not switch panes.
        if TerminalSession.ownsFocus(window.firstResponder) { return false }
        // Caps Lock, Fn and stray flags from synthetic events do not matter;
        // only shortcuts with Command, Control or Option keep their meaning.
        let reserved: NSEvent.ModifierFlags = [.command, .control, .option]
        guard modifiers.intersection(reserved).isEmpty else { return false }

        if isSinglePane {
            activeTabs.activePane.activate()
            return true
        }

        let responder = window.firstResponder
        let target: Int
        if focusIsInside(leftTabs, responder: responder) {
            target = 1
        } else if focusIsInside(rightTabs, responder: responder) {
            target = 0
        } else {
            // Coming from the sidebar or toolbar: return to the pane that was
            // active rather than guessing a direction.
            target = activePaneIndex
        }

        activatePane(target)
        (target == 0 ? leftTabs : rightTabs).activePane.activate()
        return true
    }

    private func focusIsInside(_ tabs: BrowserTabsViewController, responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        let root = tabs.view
        return view === root || view.isDescendant(of: root)
    }

    // MARK: - Themes

    private func applyTheme(_ theme: Theme, persist: Bool = true) {
        currentTheme = theme
        NSApp.appearance = theme.appearance.nsAppearance
        GubuAccent.current = theme.accentColor
        GubuAccent.tab = theme.tabBackgroundColor
        window?.backgroundColor = theme.windowBackgroundColor ?? .windowBackgroundColor
        sidebarViewController.applyTheme(theme)
        leftTabs.applyTheme(theme)
        rightTabs.applyTheme(theme)
        if persist {
            themeStore.select(theme)
        }
    }

    // MARK: - List text size

    /// The store tells every window, so they all follow (see below).
    private func applyListTextSize(_ size: Int) {
        listTextSizeStore.set(size)
    }

    @objc private func listTextSizeDidChange(_ note: Notification) {
        showListTextSize()
    }

    private func showListTextSize() {
        leftTabs.applyListTextSize(listTextSizeStore.current)
        rightTabs.applyListTextSize(listTextSizeStore.current)
    }

    // While the active pane shows icons, the text size commands size the
    // icons instead: the list text is not to be seen there. Their titles
    // say so (see validateMenuItem).

    @objc func makeListTextBigger(_ sender: Any?) {
        if PreviewKeyZoom.zoom(1, in: window) { return }
        if activePane.showsIcons { return BrowserPaneViewController.stepIconSize(1) }
        applyListTextSize(ListTextSize.bigger(than: listTextSizeStore.current))
    }

    @objc func makeListTextSmaller(_ sender: Any?) {
        if PreviewKeyZoom.zoom(-1, in: window) { return }
        if activePane.showsIcons { return BrowserPaneViewController.stepIconSize(-1) }
        applyListTextSize(ListTextSize.smaller(than: listTextSizeStore.current))
    }

    @objc func resetListTextSize(_ sender: Any?) {
        if PreviewKeyZoom.zoom(0, in: window) { return }
        if activePane.showsIcons { return BrowserPaneViewController.stepIconSize(0) }
        applyListTextSize(ListTextSize.standard)
    }

    /// View › Theme lists the built-in themes and then the user's own.
    func rebuildThemeMenu() {
        guard let menu = NSApp.mainMenu.flatMap(Self.themeMenu(in:)) else { return }
        menu.removeAllItems()
        func add(_ theme: Theme, title: String) {
            let item = NSMenuItem(title: title, action: #selector(setTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = theme.id
            menu.addItem(item)
        }
        Theme.builtIn.forEach { add($0, title: $0.localizedName) }
        if !themeStore.custom.isEmpty {
            menu.addItem(.separator())
            themeStore.custom.forEach { add($0, title: $0.name) }
        }
    }

    private static func themeMenu(in menu: NSMenu) -> NSMenu? {
        for item in menu.items {
            guard let sub = item.submenu else { continue }
            if sub.items.contains(where: { $0.action == #selector(setTheme(_:)) }) { return sub }
            if let found = themeMenu(in: sub) { return found }
        }
        return nil
    }

    @objc func setTheme(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let id = item.representedObject as? String,
              let theme = ThemeStore.shared.theme(withID: id) else { return }
        applyTheme(theme)
    }

    // MARK: - Shortcuts

    /// Keys every menu item was built with, by shortcut ID, captured once
    /// before any layout is applied.
    private static var builtInShortcuts: [String: KeyboardShortcut?] = [:]

    /// Every menu command that can get a key, in menu order, with its
    /// menu path ("File › Rename").
    private func shortcutEntries() -> [(entry: ShortcutEntry, item: NSMenuItem)] {
        guard let mainMenu = NSApp.mainMenu else { return [] }
        var result: [(ShortcutEntry, NSMenuItem)] = []
        var seen = Set<String>()
        func visit(_ menu: NSMenu, path: [String]) {
            for item in menu.items where !item.isSeparatorItem {
                // The hidden items that carry second keys are no commands of their own.
                if item.identifier == Self.secondKeyItemID { continue }
                if let submenu = item.submenu {
                    // Menus filled while open (servers, tags, Open With) hold
                    // items that come and go, so they get no fixed keys.
                    if submenu.delegate == nil, submenu != NSApp.servicesMenu {
                        visit(submenu, path: path + [item.title])
                    }
                    continue
                }
                guard let action = item.action,
                      action != #selector(NSWindow.makeKeyAndOrderFront(_:)) else { continue }
                var id = NSStringFromSelector(action)
                if let represented = item.representedObject as? String { id += represented }
                // A second item for the same command (⌘= next to ⌘+) keeps
                // its key and is not listed.
                guard seen.insert(id).inserted else { continue }
                if Self.builtInShortcuts[id] == nil {
                    Self.builtInShortcuts[id] = item.keyEquivalent.isEmpty
                        ? .some(nil)
                        : KeyboardShortcut(key: item.keyEquivalent, modifiers: ShortcutModifiers(flags: item.keyEquivalentModifierMask))
                }
                let title = (path.filter { !$0.isEmpty } + [item.title]).joined(separator: " › ")
                result.append((ShortcutEntry(id: id, title: title, builtIn: Self.builtInShortcuts[id] ?? nil), item))
            }
        }
        for top in mainMenu.items {
            guard let submenu = top.submenu else { continue }
            visit(submenu, path: [submenu.title])
        }
        return result
    }

    // MARK: - Switching the shortcut layout

    /// Switches to the next layout and says which one it is, in a message
    /// that goes away by itself.
    @objc func useNextShortcutLayout(_ sender: Any?) {
        guard let window else { return }
        let detail = NSLocalizedString("Shortcut Layout", comment: "Small print above the layout's name when switching layouts")
        guard let next = shortcuts.useNextLayout() else {
            NSSound.beep()
            HUDMessage.show(
                NSLocalizedString("Save your changed keys first", comment: "Message when the layout cannot be switched"),
                detail: NSLocalizedString("Settings ▸ Keyboard ▸ Save As…", comment: "Where to save changed keys"),
                over: window
            )
            return
        }
        applyShortcuts()
        shortcutsEditor?.refresh()
        #if DEBUG
        if case .preset(let preset) = next { ScriptedDialogAnswers.log("[layout] \(preset.rawValue)") }
        #endif
        HUDMessage.show(next.title, detail: next.summary ?? detail, over: window)
    }

    // MARK: - Welcome window

    private lazy var welcomeWindowController = WelcomeWindowController(host: WelcomeHost(
        style: { [weak self] in self.flatMap { WorkStyle.current(shortcuts: $0.shortcuts) } },
        setStyle: { [weak self] in self?.setWorkStyle($0) ?? false },
        theme: { [weak self] in self?.currentTheme ?? .gubu },
        setTheme: { [weak self] in self?.applyTheme($0) },
        showsHidden: { [weak self] in self?.activePane.model.settings.showHidden ?? false },
        setShowsHidden: { [weak self] in self?.setShowHiddenEverywhere($0) },
        sizesInNetworkFolders: { FolderSizer.isAutomaticForRemote },
        setSizesInNetworkFolders: { [weak self] value in
            if FolderSizer.isAutomaticForRemote != value { self?.toggleRemoteFolderSizes(nil) }
        },
        favoritesStartEmpty: { FavoritesEditing.startsEmpty(FavoritesStore().load()) },
        setFavoritesStartEmpty: { [weak self] empty in
            let store = FavoritesStore()
            store.save(FavoritesEditing.setStartsEmpty(empty, in: store.load()))
            self?.sidebarViewController.reloadFavorites()
        },
        command: { [weak self] id in
            guard let self else { return nil }
            let entries = self.shortcutEntries()
            guard let entry = entries.first(where: { $0.entry.id == id })?.entry else { return nil }
            let resolved = self.shortcuts.resolvedKeys(for: entries.map { ($0.entry.id, $0.entry.builtIn) })
            return (resolved[id] ?? [], entry.title)
        },
        restart: { page in Self.restart(welcomePage: page) }
    ))

    /// Help › Welcome to Gubu.
    @objc func showWelcome(_ sender: Any?) {
        presentWelcome(page: 0)
    }

    /// On the very first launch, and after the restart for a new language.
    func showWelcomeIfNeeded(isFirstLaunch: Bool) {
        if let page = Welcome.takeResumePage() {
            presentWelcome(page: page)
        } else if isFirstLaunch {
            presentWelcome(page: 0)
        }
    }

    private func presentWelcome(page: Int) {
        Welcome.markShown()
        welcomeWindowController.window?.place(onScreenOf: window)
        welcomeWindowController.present(page: page)
    }

    /// One answer for the shortcut layout and the way of selecting. Asks
    /// before keys go that were changed and not saved in a layout.
    private func setWorkStyle(_ style: WorkStyle) -> Bool {
        if !style.includes(shortcuts.preset), shortcuts.hasUnsavedChanges {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Discard your changed keys?", comment: "Alert title")
            alert.informativeText = NSLocalizedString("They are not saved in a layout yet. Use Save As… first to keep them.", comment: "Alert text")
            alert.addButton(withTitle: NSLocalizedString("Discard", comment: "Alert button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        style.apply(shortcuts: shortcuts)
        applyShortcuts()
        shortcutsEditor?.refresh()
        return true
    }

    /// Quits and opens Gubu again, with the welcome window on `page`.
    private static func restart(welcomePage page: Int) {
        Welcome.resume(at: page)
        #if DEBUG
        if TestWindowPlacement.isActive {
            ScriptedDialogAnswers.log("[restart] \(page)")
            return
        }
        #endif
        // A helper waits until this Gubu is gone, for ten seconds at most,
        // so two of them never write their settings at the same time.
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", "n=0; while kill -0 \"$1\" 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done; exec /usr/bin/open \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath
        ]
        do {
            try helper.run()
            NSApp.terminate(nil)
        } catch {
            NSSound.beep()
        }
    }

    #if DEBUG
    /// Test runs: the welcome window, opened, pressed and read.
    var testWelcome: WelcomeWindowController { welcomeWindowController }
    #endif

    // MARK: - Command palette

    private lazy var commandPalette: CommandPaletteController = {
        let palette = CommandPaletteController()
        palette.onRun = { [weak self] id in self?.runCommand(id: id) }
        return palette
    }()

    /// Every menu command, as the palette lists it: with the name it has
    /// right now ("Undo Move") and whether it can run.
    func commandPaletteItems() -> [CommandPaletteItem] {
        // Menus only learn what is enabled when they are about to open.
        func update(_ menu: NSMenu) {
            menu.update()
            for item in menu.items {
                if let submenu = item.submenu, submenu.delegate == nil, submenu != NSApp.servicesMenu { update(submenu) }
            }
        }
        if let mainMenu = NSApp.mainMenu { update(mainMenu) }
        let entries = shortcutEntries()
        let resolved = shortcuts.resolvedKeys(for: entries.map { ($0.entry.id, $0.entry.builtIn) })
        let own = NSStringFromSelector(#selector(showCommandPalette(_:)))
        return entries.compactMap { entry, item in
            guard entry.id != own, !item.isHidden else { return nil }
            let path = entry.title.components(separatedBy: " › ")
            return CommandPaletteItem(
                id: entry.id,
                name: path.last ?? entry.title,
                menu: path.dropLast().joined(separator: " › "),
                keys: resolved[entry.id] ?? [],
                isEnabled: item.isEnabled
            )
        }
    }

    /// The palette, for the test bridge.
    var testCommandPalette: CommandPaletteController { commandPalette }

    @objc func showCommandPalette(_ sender: Any?) {
        guard let window else { return }
        commandPalette.toggle(over: window, items: commandPaletteItems())
    }

    /// Runs a menu command by its shortcut ID, if it is enabled now.
    @discardableResult
    func runCommand(id: String) -> Bool {
        guard let item = shortcutEntries().first(where: { $0.entry.id == id })?.item, let action = item.action else { return false }
        item.menu?.update()
        guard item.isEnabled else {
            NSSound.beep()
            return false
        }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    /// Opens Settings on its Keyboard tab.
    @objc func showShortcuts(_ sender: Any?) {
        showSettings(sender)
        settingsWindowController?.showKeyboardTab()
    }

    private func makeShortcutsEditor() -> ShortcutsEditorViewController {
        if let shortcutsEditor { return shortcutsEditor }
        let editor = ShortcutsEditorViewController(store: shortcuts)
        editor.entries = { [weak self] in self?.shortcutEntries().map(\.entry) ?? [] }
        editor.onChange = { [weak self] in self?.applyShortcuts() }
        shortcutsEditor = editor
        return editor
    }

    #if DEBUG
    var testShortcutsEditor: ShortcutsEditorViewController { makeShortcutsEditor() }
    #endif

    /// Marks the hidden menu items that carry a command's further keys.
    private static let secondKeyItemID = NSUserInterfaceItemIdentifier("gubu.secondKey")

    /// Pushes the layout's keys onto every menu item. A menu item takes one
    /// key only, so a command's second key sits on a hidden twin behind it.
    public func applyShortcuts() {
        func removeTwins(_ menu: NSMenu) {
            for item in menu.items {
                if item.identifier == Self.secondKeyItemID {
                    menu.removeItem(item)
                } else if let submenu = item.submenu, submenu.delegate == nil {
                    removeTwins(submenu)
                }
            }
        }
        if let mainMenu = NSApp.mainMenu { removeTwins(mainMenu) }

        if shortcuts.localize == nil {
            shortcuts.localize = { key in MainActor.assumeIsolated { ShortcutFormatting.localized(key) } }
            // Another keyboard layout has other keys for [ ] and \.
            // The window lives as long as the app, so nothing takes this back.
            _ = NotificationCenter.default.addObserver(
                forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    ShortcutFormatting.forgetLocalizedKeys()
                    self?.applyShortcuts()
                    self?.shortcutsEditor?.refresh()
                }
            }
        }
        let entries = shortcutEntries()
        let resolved = shortcuts.resolvedKeys(for: entries.map { ($0.entry.id, $0.entry.builtIn) })
        for (entry, item) in entries {
            var keys = resolved[entry.id] ?? []
            // A command for whatever has the focus carries its ⌘ key itself:
            // one without ⌘ must take the detour below, or ⌃A would select
            // everything in a terminal.
            if item.target == nil, let index = keys.firstIndex(where: { $0.modifiers.contains(.command) }) {
                keys.insert(keys.remove(at: index), at: 0)
            }
            // The keys are the keyboard's own already. macOS would make
            // others of them again: 3 of a # typed on a German keyboard.
            item.allowsAutomaticKeyEquivalentLocalization = false
            item.keyEquivalent = keys.first?.key ?? ""
            item.keyEquivalentModifierMask = keys.first?.modifiers.eventFlags ?? []
            guard let menu = item.menu, let action = item.action else { continue }
            for key in keys.dropFirst().reversed() {
                let twin = NSMenuItem(title: item.title, action: action, keyEquivalent: "")
                twin.allowsAutomaticKeyEquivalentLocalization = false
                twin.keyEquivalent = key.key
                twin.keyEquivalentModifierMask = key.modifiers.eventFlags
                twin.target = item.target
                twin.representedObject = item.representedObject
                if item.target == nil, !key.modifiers.contains(.command) {
                    // Select All and Minimize go to whatever has the focus.
                    // Without ⌘ the key passes by here first, so that ⌃A
                    // stays the start of the line in a terminal or text.
                    twin.action = #selector(performUntargetedKey(_:))
                    twin.target = self
                    twin.representedObject = NSStringFromSelector(action)
                }
                twin.tag = item.tag
                twin.identifier = Self.secondKeyItemID
                twin.isHidden = true
                twin.allowsKeyEquivalentWhenHidden = true
                menu.insertItem(twin, at: menu.index(of: item) + 1)
            }
        }
    }

    @objc private func performUntargetedKey(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        #if DEBUG
        ScriptedDialogAnswers.log("[untargetedKey] \(name)")
        #endif
        let action = NSSelectorFromString(name)
        if !NSApp.sendAction(action, to: nil, from: sender) {
            // No window is the key one while another app is in front.
            window?.firstResponder?.tryToPerform(action, with: sender)
        }
    }

    // MARK: - About

    /// The standard About panel, on the display of this window: AppKit
    /// centers it on the display that was clicked last.
    @objc func showAbout(_ sender: Any?) {
        let shown = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        NSApp.orderFrontStandardAboutPanel(sender)
        // The panel is the window that came up, or the About window that
        // was open already.
        guard let panel = NSApp.windows.first(where: {
            $0.isVisible && !shown.contains(ObjectIdentifier($0))
        }) ?? NSApp.windows.first(where: {
            $0.isVisible && $0.className.contains("About")
        }), panel !== window else { return }
        panel.place(onScreenOf: window, evenIfVisible: true)
    }

    // MARK: - Settings

    @objc func showSettings(_ sender: Any?) {
        if settingsWindowController == nil {
            let controller = SettingsWindowController(shortcutsEditor: makeShortcutsEditor())
            controller.onShowHiddenChanged = { [weak self] value in
                self?.setShowHiddenEverywhere(value)
            }
            controller.onFoldersFirstChanged = { [weak self] value in
                self?.allPanes.forEach { pane in
                    var sort = pane.model.settings.sort
                    sort.foldersFirst = value
                    pane.model.settings.sort = sort
                }
            }
            controller.onLimitsChanged = { value in
                AppSettingsStore.shared.update(
                    AppSettings(undoLimit: value, activityLimit: value)
                )
            }
            controller.onResetFolderViews = { [weak self] in
                self?.confirmResetFolderViews()
            }
            controller.onImportFinderFavorites = { [weak self] in
                self?.importFinderFavorites()
            }
            controller.onThemeChanged = { [weak self] theme in
                self?.applyTheme(theme)
            }
            controller.onThemePreview = { [weak self] theme in
                self?.applyTheme(theme, persist: false)
            }
            controller.onThemesEdited = { [weak self] in
                self?.rebuildThemeMenu()
            }
            settingsWindowController = controller
        }

        let appSettings = AppSettingsStore.shared.settings
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        settingsWindowController?.window?.place(onScreenOf: window)
        settingsWindowController?.present(
            showHidden: activePane.model.settings.showHidden,
            foldersFirst: activePane.model.settings.sort.foldersFirst,
            limit: min(appSettings.undoLimit, appSettings.activityLimit),
            version: version,
            theme: currentTheme
        )
    }

    /// One-time import of the Finder sidebar's Favorites into Gubu's sidebar.
    private func importFinderFavorites() {
        let urls: [URL]
        do {
            urls = try FinderFavorites.load()
        } catch FinderFavorites.ImportError.permissionDenied {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Gubu needs Full Disk Access", comment: "Finder favorites import alert title")
            alert.informativeText = NSLocalizedString(
                "macOS keeps the Finder favorites in a protected folder. Turn on Gubu under System Settings → Privacy & Security → Full Disk Access, restart Gubu, then try again.",
                comment: "Finder favorites import alert message"
            )
            alert.addButton(withTitle: NSLocalizedString("Open System Settings", comment: "Alert button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
            return
        } catch {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("Finder favorites could not be read", comment: "Finder favorites import alert title")
            alert.informativeText = NSLocalizedString(
                "The list was not found or its format has changed in this version of macOS.",
                comment: "Finder favorites import alert message"
            )
            alert.runModal()
            return
        }

        let store = FavoritesStore()
        let result = FinderFavorites.merge(urls, into: store.load())
        if result.added > 0 {
            store.save(result.favorites)
            sidebarViewController.reloadFavorites()
        }
        let alert = NSAlert()
        if result.added == 0 {
            alert.messageText = NSLocalizedString("Nothing to import", comment: "Finder favorites import result title")
            alert.informativeText = NSLocalizedString("All folders from the Finder favorites are already in Gubu's sidebar.", comment: "Finder favorites import result")
        } else {
            alert.messageText = NSLocalizedString("Finder favorites imported", comment: "Finder favorites import result title")
            alert.informativeText = result.added == 1
                ? NSLocalizedString("1 folder was added to the sidebar.", comment: "Finder favorites import result")
                : String(format: NSLocalizedString("%ld folders were added to the sidebar.", comment: "Finder favorites import result"), result.added)
        }
        alert.runModal()
    }

    private func confirmResetFolderViews() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Reset all folder views?", comment: "Reset folder views alert title")
        alert.informativeText = NSLocalizedString("Every folder will forget its sort order, grouping, hidden-file and list/icon setting.", comment: "Reset folder views alert message")
        alert.addButton(withTitle: NSLocalizedString("Reset", comment: "Reset folder views alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        viewSettingsStore.removeAll()
        allPanes.forEach { $0.model.settings = .default }
    }

    // MARK: - Navigation

    /// Shows what another app hands over: a folder opens, a file is
    /// selected in its folder and shown in the preview area. Each folder gets a tab on the active side,
    /// so nothing shown is lost, unless a tab there shows it already.
    func openFromOutside(_ urls: [URL]) {
        var folders: [URL] = []
        var files: [URL: Set<URL>] = [:]
        for url in urls where url.isFileURL {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            let folder = (isFolder ? url : url.deletingLastPathComponent()).standardizedFileURL
            if !folders.contains(folder) { folders.append(folder) }
            if !isFolder { files[folder, default: []].insert(url.standardizedFileURL) }
        }
        guard !folders.isEmpty else { return }
        showWindow(nil)
        let tabs = activeTabs
        for folder in folders {
            if let shown = tabs.panes.firstIndex(where: {
                !$0.model.isSearchResults && !$0.model.isRemote && !$0.model.isArchive
                    && $0.model.directory.standardizedFileURL == folder
            }) {
                if shown != tabs.activeIndex { tabs.selectTab(shown) }
            } else {
                tabs.newTab(at: folder)
            }
            if let files = files[folder] { tabs.activePane.reveal(files, in: folder) }
        }
        if let last = folders.last, files[last] != nil { tabs.showPreviewTab() }
        tabs.activePane.activate()
    }

    @objc func goToFolder(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Go to Folder", comment: "Go to Folder alert title")
        alert.informativeText = NSLocalizedString("Enter a path, for example ~/Pictures or /tmp.", comment: "Go to Folder alert message")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.toolTip = NSLocalizedString("Folder path to open; ~ stands for the home folder", comment: "Go to Folder path field tooltip")
        field.stringValue = activePane.model.isSearchResults
            ? NSHomeDirectory()
            : activePane.model.directory.path
        alert.accessoryView = field
        alert.addButton(withTitle: NSLocalizedString("Go (button)", value: "Go", comment: "Go to Folder alert button; separate key from the Go menu title"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let path = (field.stringValue as NSString).expandingTildeInPath
        guard !path.isEmpty else { return }
        if activePane.model.isArchive {
            NSSound.beep()
            return
        }
        if activePane.model.isRemote {
            var components = URLComponents(
                url: activePane.model.directory,
                resolvingAgainstBaseURL: false
            )
            components?.percentEncodedPath = (path.hasPrefix("/") ? path : "/" + path)
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            if let url = components?.url {
                activePane.model.navigate(to: url)
            }
            return
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if activePane.model.isSearchResults {
            activeTabs.newTab(at: url)
        } else {
            activePane.model.navigate(to: url)
        }
    }

    // MARK: - Folder comparison

    /// Compares the folders selected on both sides (or two folders selected
    /// in one pane); with no such selection, the folders the two panes show.
    @objc func compareFolders(_ sender: Any?) {
        if let folders = foldersToCompare {
            presentFolderComparison(left: folders.left, right: folders.right)
            return
        }
        let left = leftTabs.activePane.model.directory
        let right = rightTabs.activePane.model.directory
        guard !isSinglePane, left.isFileURL, right.isFileURL,
              !leftTabs.activePane.model.isSearchResults,
              !rightTabs.activePane.model.isSearchResults,
              !leftTabs.activePane.model.isRemote,
              !rightTabs.activePane.model.isRemote else {
            NSSound.beep()
            return
        }
        presentFolderComparison(left: left, right: right)
    }

    /// The selected folders Compare Folders works on, when there are such:
    /// two folders selected in the active pane, or one folder in each pane.
    var foldersToCompare: (left: URL, right: URL)? {
        func localFolders(_ pane: BrowserPaneViewController) -> [URL] {
            guard !pane.model.isRemote, !pane.model.isArchive else { return [] }
            return pane.selectedItems.filter(\.isBrowsableDirectory).map(\.url)
        }
        let active = localFolders(activePane)
        if active.count == 2, activePane.selectedItems.count == 2 {
            return (active[0], active[1])
        }
        let left = localFolders(leftTabs.activePane)
        let right = localFolders(rightTabs.activePane)
        if left.count == 1, right.count == 1,
           leftTabs.activePane.selectedItems.count == 1,
           rightTabs.activePane.selectedItems.count == 1,
           left[0].standardizedFileURL != right[0].standardizedFileURL {
            return (left[0], right[0])
        }
        return nil
    }

    private func presentFolderComparison(left: URL, right: URL) {
        guard left.standardizedFileURL != right.standardizedFileURL else {
            NSSound.beep()
            return
        }
        if folderCompareController == nil {
            let controller = FolderCompareWindowController()
            controller.onReload = { [weak self] in
                guard let self else { return }
                for pane in self.leftTabs.panes + self.rightTabs.panes {
                    pane.model.reload()
                }
            }
            folderCompareController = controller
        }
        folderCompareController?.window?.place(onScreenOf: window)
        folderCompareController?.present(left: left, right: right)
    }

    /// The two files Compare Files works on: two files selected in the active
    /// pane, or one file selected in each pane (left pane's file on the left).
    var filesToCompare: (left: URL, right: URL)? {
        func localFiles(_ pane: BrowserPaneViewController) -> [URL] {
            guard !pane.model.isRemote, !pane.model.isArchive else { return [] }
            return pane.selectedItems.filter { !$0.isDirectory }.map(\.url)
        }
        let active = localFiles(activePane)
        if active.count == 2, activePane.selectedItems.count == 2 {
            return (active[0], active[1])
        }
        let left = localFiles(leftTabs.activePane)
        let right = localFiles(rightTabs.activePane)
        if left.count == 1, right.count == 1,
           leftTabs.activePane.selectedItems.count == 1,
           rightTabs.activePane.selectedItems.count == 1 {
            return (left[0], right[0])
        }
        return nil
    }

    @objc func compareFiles(_ sender: Any?) {
        guard let files = filesToCompare else {
            NSSound.beep()
            return
        }
        if ComparePlacement.current() == .previewAreas, showComparisonInPreviews(left: files.left, right: files.right) {
            return
        }
        openComparisonWindow(left: files.left, right: files.right)
    }

    /// The files shown in the preview-area comparison, with the blocks
    /// copied between them; also for Reload and Open in Window.
    private var previewMerge: FileMergeSession?

    /// Shows the two files side by side in the preview areas. False when they
    /// can't be shown there (not text, too large, unreadable), or when the
    /// user kept a comparison with unsaved changes.
    @discardableResult
    private func showComparisonInPreviews(left: URL, right: URL) -> Bool {
        if let previewMerge, !previewMerge.confirmDiscard(window: window) { return true }
        guard let session = (try? FileMergeSession.load(left: left, right: right)) ?? nil else {
            return false
        }
        previewMerge?.close()
        session.history = history
        session.onChange = { [weak self, weak session] in
            guard let self, let session, session === self.previewMerge else { return }
            self.showPreviewComparison(session, keepScroll: true)
        }
        previewMerge = session
        if isSinglePane { toggleSinglePane(nil) }
        showPreviewComparison(session, keepScroll: false)
        return true
    }

    private func showPreviewComparison(_ session: FileMergeSession, keepScroll: Bool) {
        let merge = session.merge
        let hunkRows = merge.hunks.map(\.rows.lowerBound)
        for (tabs, side) in [(leftTabs, FileComparison.Side.left), (rightTabs, .right)] {
            tabs.showComparison(.init(
                rows: merge.rows, isLeft: side == .left, leftURL: session.leftURL, rightURL: session.rightURL,
                summary: merge.summary, hunkRows: hunkRows,
                blockedReason: session.blockedReason(into: side.other),
                isModified: session.isModified(side)
            ), keepScroll: keepScroll)
        }
        window?.isDocumentEdited = session.hasChanges
    }

    /// Ends the preview-area comparison, asking first about unsaved
    /// changes. False when the user keeps it.
    @discardableResult
    private func endPreviewComparison() -> Bool {
        if let previewMerge, !previewMerge.confirmDiscard(window: window) { return false }
        previewMerge?.close()
        previewMerge = nil
        window?.isDocumentEdited = false
        leftTabs.endComparison()
        rightTabs.endComparison()
        return true
    }

    private func setUpPreviewComparison() {
        for (tabs, side) in [(leftTabs, FileComparison.Side.left), (rightTabs, .right)] {
            tabs.onExitComparison = { [weak self] in
                self?.endPreviewComparison()
            }
            tabs.onReloadComparison = { [weak self] in
                guard let self, let session = self.previewMerge else { return }
                guard session.confirmDiscard(window: self.window) else { return }
                session.close()
                self.previewMerge = nil
                self.showComparisonInPreviews(left: session.leftURL, right: session.rightURL)
            }
            // The comparison moves to the window, copied blocks and undo included.
            tabs.onOpenComparisonInWindow = { [weak self] in
                guard let self, let session = self.previewMerge else { return }
                if let shown = self.fileCompareController?.session,
                   !shown.confirmDiscard(window: self.fileCompareController?.window) { return }
                session.onChange = nil
                self.previewMerge = nil
                self.window?.isDocumentEdited = false
                self.leftTabs.endComparison()
                self.rightTabs.endComparison()
                if self.fileCompareController == nil {
                    self.fileCompareController = FileCompareWindowController()
                    self.fileCompareController?.history = self.history
                }
                self.fileCompareController?.window?.place(onScreenOf: self.window)
                self.fileCompareController?.present(session: session)
            }
            // The arrows on this side send its block to the other side.
            tabs.onSendHunk = { [weak self] hunk in
                self?.previewMerge?.copyHunk(at: hunk, to: side.other)
            }
            tabs.onSaveComparison = { [weak self] in
                guard let self else { return }
                self.previewMerge?.save(side, window: self.window)
            }
        }
        leftTabs.onComparisonScroll = { [weak self] offset in self?.rightTabs.syncComparisonScroll(to: offset) }
        rightTabs.onComparisonScroll = { [weak self] offset in self?.leftTabs.syncComparisonScroll(to: offset) }
    }

    /// The comparison ⌘S, ⌘Z and ⇧⌘Z work on: the Compare Files window when
    /// it is in front, or the preview-area comparison when one of its sides
    /// has the keyboard.
    private var focusedMerge: (session: FileMergeSession, side: FileComparison.Side?)? {
        if let controller = fileCompareController, let compareWindow = controller.window,
           NSApp.keyWindow === compareWindow, let session = controller.session {
            return (session, controller.focusedSide)
        }
        guard let session = previewMerge, NSApp.keyWindow === window else { return nil }
        if leftTabs.comparisonHasFocus { return (session, .left) }
        if rightTabs.comparisonHasFocus { return (session, .right) }
        return nil
    }

    /// The side ⌘S saves: the focused one when it has changes, otherwise
    /// the only side with changes.
    private var sideToSave: (session: FileMergeSession, side: FileComparison.Side)? {
        guard let focused = focusedMerge ?? previewMerge.map({ ($0, nil) }) else { return nil }
        let session = focused.session
        if let side = focused.side, session.isModified(side) { return (session, side) }
        let modified = [FileComparison.Side.left, .right].filter { session.isModified($0) }
        return modified.count == 1 ? (session, modified[0]) : nil
    }

    @objc func saveComparison(_ sender: Any?) {
        guard let target = sideToSave else {
            NSSound.beep()
            return
        }
        target.session.save(target.side, window: NSApp.keyWindow)
    }

    var canSaveComparison: Bool { sideToSave != nil }

    /// Before the window closes or Gubu quits: unsaved copied blocks in a
    /// comparison are saved or dropped first. False when the user stays.
    func confirmUnsavedComparisons() -> Bool {
        if let previewMerge, !previewMerge.confirmDiscard(window: window) { return false }
        if let session = fileCompareController?.session, !session.confirmDiscard(window: fileCompareController?.window) { return false }
        return true
    }

    private func openComparisonWindow(left: URL, right: URL) {
        let files = (left: left, right: right)
        if fileCompareController == nil {
            fileCompareController = FileCompareWindowController()
            fileCompareController?.history = history
        }
        fileCompareController?.window?.place(onScreenOf: window)
        fileCompareController?.present(left: files.left, right: files.right)
    }

    // MARK: - Linked preview dividers

    /// Where both sides show a preview, a round handle sits on the line
    /// between them; dragging it moves both dividers to the mouse.
    private func setUpLinkedPreviewDividers() {
        leftTabs.installJunctionHandle(onTrailingEdge: true)
        rightTabs.installJunctionHandle(onTrailingEdge: false)
        for tabs in [leftTabs, rightTabs] {
            tabs.onPreviewLayoutChanged = { [weak self] in self?.updateJunctionVisibility() }
            tabs.onJunctionHover = { [weak self] inside in
                self?.leftTabs.setDividerHighlighted(inside)
                self?.rightTabs.setDividerHighlighted(inside)
            }
            tabs.onJunctionDrag = { [weak self] y in
                self?.leftTabs.movePreviewDivider(toWindowY: y)
                self?.rightTabs.movePreviewDivider(toWindowY: y)
                (self?.panesSplit.splitView as? PanesSplitView)?.handleMoved()
            }
        }
        updateJunctionVisibility()
    }

    private func updateJunctionVisibility() {
        let both = leftTabs.isBottomAreaVisible && rightTabs.isBottomAreaVisible
            && !leftTabs.view.isHidden && !rightTabs.view.isHidden
        leftTabs.setJunctionVisible(both)
        rightTabs.setJunctionVisible(both)
        (panesSplit.splitView as? PanesSplitView)?.handleMoved()
    }

    // MARK: - Text viewer

    /// Local files selected in the active pane, for View File.
    var filesToView: [URL] {
        guard !activePane.model.isRemote, !activePane.model.isArchive else { return [] }
        return activePane.selectedItems.filter { !$0.isDirectory }.map(\.url)
    }

    @objc func viewFile(_ sender: Any?) {
        if ViewerPlacement.current() == .pane {
            activeTabs.showPreviewTab()
            return
        }
        let files = filesToView
        guard !files.isEmpty else {
            NSSound.beep()
            return
        }
        files.prefix(10).forEach(openViewer)
    }

    private func openViewer(_ url: URL) {
        let viewer = TextViewerWindowController()
        viewer.onClose = { [weak self] closed in
            self?.textViewers.removeAll { $0 === closed }
        }
        textViewers.append(viewer)
        viewer.window?.place(onScreenOf: window)
        viewer.present(url)
    }

    /// File › Copy and Move One After Another: one shared queue for all
    /// transfers, or all at once.
    @objc func toggleTransferQueue(_ sender: Any?) {
        TransferQueue.shared.isSequential.toggle()
    }

    /// A terminal as a tab in the bottom area of the active side.
    @objc func addTerminal(_ sender: Any?) {
        if isSinglePane, activePaneIndex == 1 { toggleSinglePane(nil) }
        activeTabs.addTerminal()
    }

    /// Shows or hides the preview area at the bottom of the active pane.
    @objc func togglePreviewArea(_ sender: Any?) {
        activeTabs.togglePreview()
    }

    // MARK: - Archives

    @objc func openArchive(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .archive]
        panel.prompt = NSLocalizedString("Open Archive", comment: "Open panel button for archives")
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openArchiveInTab(url)
        }
    }

    @objc private func handleOpenArchive(_ notification: Notification) {
        guard let url = notification.userInfo?["url"] as? URL else { return }
        openArchiveInTab(url)
    }

    private func openArchiveInTab(_ url: URL) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let reader = try ArchiveReader(url: url)
                let entries = try await reader.entries()
                let provider = ArchiveFileProvider(reader: reader, entries: entries)
                self.activeTabs.newArchiveTab(provider: provider, directory: provider.root)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = NSLocalizedString("Could not open archive", comment: "Error alert title")
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
                alert.runModal()
            }
        }
    }

    // MARK: - Recents

    /// Asks Spotlight for the files used last, away from the main thread,
    /// and lists them in a Recents tab of the active side.
    private func showRecents() {
        Task { [weak self] in
            let items: [FileItem] = await Task.detached(priority: .userInitiated) {
                let provider = LocalFileProvider()
                return RecentFiles.find().compactMap { provider.item(at: URL(fileURLWithPath: $0.path)) }
            }.value
            #if DEBUG
            ScriptedDialogAnswers.log("[recents] \(items.count)")
            #endif
            self?.activeTabs.showRecents(items: items)
        }
    }

    // MARK: - Tags

    /// Lists every file with the tag (found through Spotlight) in a new tab.
    private func showItems(taggedWith tag: FileTag) {
        // A color tag may be stored under its name in any language.
        let names = TagsMenu.names(for: tag)
        Task { [weak self] in
            let items: [FileItem] = await Task.detached {
                let provider = LocalFileProvider()
                var found: [FileItem] = []
                for url in (try? FileTags.files(taggedWithAny: names)) ?? [] {
                    if let item = try? await provider.metadata(for: url) { found.append(item) }
                }
                return found
            }.value
            guard let self else { return }
            if items.isEmpty {
                let alert = NSAlert()
                alert.messageText = String(format: NSLocalizedString("No items are tagged “%@”.", comment: "Alert title; tag name"), TagsMenu.title(for: tag))
                alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
                if let window = self.window {
                    alert.beginSheetModal(for: window, completionHandler: nil)
                }
                return
            }
            self.activeTabs.newSearchResultsTab(items: items)
        }
    }

    /// Local items selected in the active pane, which can carry tags.
    var itemsToTag: [URL] {
        let pane = activePane
        guard !pane.model.isRemote, !pane.model.isArchive else { return [] }
        return pane.selectedItems.map(\.url).filter(\.isFileURL)
    }

    /// The tags of the items to tag, as the listing read them.
    var itemsToTagTags: [[FileTag]] {
        let pane = activePane
        guard !pane.model.isRemote, !pane.model.isArchive else { return [] }
        return pane.selectedItems.filter { $0.url.isFileURL }.map(\.tags)
    }

    @objc func toggleTag(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        changeTags { try FileTags.toggle(FileTags.parse(raw), on: $0) }
    }

    @objc func removeAllTags(_ sender: Any?) {
        changeTags { try FileTags.removeAll(from: $0) }
    }

    @objc func addCustomTag(_ sender: Any?) {
        guard !itemsToTag.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Add Tag", comment: "Alert title")
        alert.informativeText = NSLocalizedString("Name of the tag. Separate several with commas.", comment: "Alert message")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = NSLocalizedString("e.g. Invoices", comment: "Tag name placeholder")
        alert.accessoryView = field
        alert.addButton(withTitle: NSLocalizedString("Add", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let names = field.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !names.isEmpty else { return }
            self?.changeTags { urls in
                for url in urls {
                    let current = FileTags.tags(of: url)
                    let added = names.map { name in FileTags.standard.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? FileTag(name: name, color: 0) }
                    try FileTags.setTags(current + added, on: url)
                }
            }
        }
    }

    private func changeTags(_ work: ([URL]) throws -> Void) {
        let urls = itemsToTag
        guard !urls.isEmpty else { NSSound.beep(); return }
        do {
            try work(urls)
        } catch {
            NSAlert(error: error).runModal()
        }
        allPanes.forEach { $0.model.reload() }
        // Spotlight needs a moment before a new tag shows up in its index.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.sidebarViewController.reloadOwnTags()
        }
    }

    /// Local archives selected in the active pane.
    var archivesToExtract: [URL] {
        let pane = activePane
        guard pane.model.directory.isFileURL, !pane.model.isRemote, !pane.model.isArchive, !pane.model.isSearchResults else { return [] }
        let items = pane.selectedItems
        guard !items.isEmpty, items.allSatisfy({ !$0.isDirectory && ArchiveFormat.detect($0.url) != nil }) else { return [] }
        return items.map(\.url)
    }

    @objc func extractHere(_ sender: Any?) {
        let archives = archivesToExtract
        guard !archives.isEmpty else { NSSound.beep(); return }
        for archive in archives {
            runExtraction(archive) { try ArchiveExtractor.extractHere(archive) }
        }
    }

    @objc func extractTo(_ sender: Any?) {
        guard let archive = archivesToExtract.first else { NSSound.beep(); return }
        askAndExtract(archive, startingIn: archive.deletingLastPathComponent())
    }

    /// Like Extract To…, but the dialog starts in the other pane's folder.
    @objc func extractToOtherPaneAs(_ sender: Any?) {
        guard let archive = archivesToExtract.first, otherPaneTakesExtraction else { NSSound.beep(); return }
        askAndExtract(archive, startingIn: otherPane.model.directory)
    }

    var otherPaneTakesExtraction: Bool {
        otherPane.model.directory.isFileURL && !otherPane.model.isRemote
            && !otherPane.model.isArchive && !otherPane.model.isSearchResults
    }

    private func askAndExtract(_ archive: URL, startingIn directory: URL) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.title = NSLocalizedString("Extract To", comment: "Extract panel title")
        panel.message = String(
            format: NSLocalizedString("Choose where to unpack “%@”. The name becomes a new folder.", comment: "Extract panel message; archive name"),
            archive.lastPathComponent
        )
        panel.prompt = NSLocalizedString("Extract", comment: "Extract panel button")
        panel.nameFieldLabel = NSLocalizedString("Folder:", comment: "Extract panel name label")
        panel.directoryURL = directory
        panel.nameFieldStringValue = ArchiveExtractor.baseName(of: archive)
        panel.canCreateDirectories = true
        panel.showsTagField = false
        panel.isExtensionHidden = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            self?.runExtraction(archive) { try ArchiveExtractor.extract(archive, into: folder) }
        }
    }

    /// Unpacks in the background, logs it in Activity and refreshes the panes.
    private func runExtraction(_ archive: URL, _ work: @escaping @Sendable () throws -> URL) {
        let extraction = WholeArchiveExtraction(archive: archive, work: work)
        extraction.begin()
        Task { [weak self] in
            let failure = await extraction.run()
            guard let self else { return }
            if let error = failure {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(
                    format: NSLocalizedString("“%@” could not be extracted", comment: "Alert title; archive name"),
                    archive.lastPathComponent
                )
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
                if let window = self.window {
                    alert.beginSheetModal(for: window, completionHandler: nil)
                } else {
                    alert.runModal()
                }
            }
            self.allPanes.forEach { $0.model.reload() }
        }
    }

    @objc func extractToOtherPane(_ sender: Any?) {
        // A selected archive file: unpack it whole into the other pane's folder.
        let archives = archivesToExtract
        if !archives.isEmpty {
            let destination = otherPane.model.directory
            guard destination.isFileURL, !otherPane.model.isRemote, !otherPane.model.isArchive, !otherPane.model.isSearchResults else {
                NSSound.beep()
                return
            }
            for archive in archives {
                runExtraction(archive) { try ArchiveExtractor.extractHere(archive, in: destination) }
            }
            return
        }
        guard activePane.model.isArchive,
              !otherPane.model.isRemote,
              !otherPane.model.isArchive else {
            NSSound.beep()
            return
        }
        activePane.extractSelection(to: otherPane.model.directory)
    }

    // MARK: - Git

    @objc func refreshGitStatus(_ sender: Any?) {
        activePane.refreshGitStatus()
    }

    @objc func stageGitSelection(_ sender: Any?) {
        guard let snapshot = activePane.currentGitSnapshot else { NSSound.beep(); return }
        let paths = activePane.repositoryRelativePaths(for: activePane.selectedItems)
        guard !paths.isEmpty else { NSSound.beep(); return }
        let items = activePane.selectedItems
        runGitAction(
            title: items.count == 1
                ? String(format: NSLocalizedString("Stage “%@”", comment: "Activity title for staging one item; %@ is the file name"), items[0].name)
                : String(format: NSLocalizedString("Stage %ld items", comment: "Activity title for staging several items"), items.count),
            detail: snapshot.root.path
        ) {
            try await GitClient.stage(paths, at: snapshot.root)
        }
    }

    @objc func unstageGitSelection(_ sender: Any?) {
        guard let snapshot = activePane.currentGitSnapshot else { NSSound.beep(); return }
        let paths = activePane.repositoryRelativePaths(for: activePane.selectedItems)
        guard !paths.isEmpty else { NSSound.beep(); return }
        let items = activePane.selectedItems
        runGitAction(
            title: items.count == 1
                ? String(format: NSLocalizedString("Unstage “%@”", comment: "Activity title for unstaging one item; %@ is the file name"), items[0].name)
                : String(format: NSLocalizedString("Unstage %ld items", comment: "Activity title for unstaging several items"), items.count),
            detail: snapshot.root.path
        ) {
            try await GitClient.unstage(paths, at: snapshot.root)
        }
    }

    @objc func discardGitChanges(_ sender: Any?) {
        guard let snapshot = activePane.currentGitSnapshot else { NSSound.beep(); return }
        let paths = activePane.repositoryRelativePaths(for: activePane.selectedItems)
        guard !paths.isEmpty else { NSSound.beep(); return }

        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = paths.count == 1
            ? String(format: NSLocalizedString("Discard changes in “%@”?", comment: "Discard alert title; %@ is a repository path"), paths[0])
            : String(format: NSLocalizedString("Discard changes in %ld items?", comment: "Discard alert title for several items"), paths.count)
        alert.informativeText = NSLocalizedString("Tracked files are restored to the last commit and untracked files are deleted. This cannot be undone.", comment: "Discard alert message")
        alert.addButton(withTitle: NSLocalizedString("Discard Changes", comment: "Discard alert button and activity title"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons[0].hasDestructiveAction = true
        guard let window else {
            NSSound.beep()
            return
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.runGitAction(title: NSLocalizedString("Discard Changes", comment: "Discard alert button and activity title"), detail: snapshot.root.path) {
                try await GitClient.discardChanges(paths, at: snapshot.root)
            }
        }
    }

    @objc func commitGitChanges(_ sender: Any?) {
        guard let snapshot = activePane.currentGitSnapshot, let window else {
            NSSound.beep()
            return
        }
        let staged = snapshot.entries.filter(\.hasStagedChanges).count
        let unstaged = snapshot.entries.count - staged

        let field = NSTextField(frame: NSRect(x: 0, y: 28, width: 340, height: 24))
        field.placeholderString = NSLocalizedString("Commit message", comment: "Commit sheet text field placeholder")
        field.toolTip = NSLocalizedString("Describe the changes in this commit", comment: "Commit message field tooltip")
        let stageAll = NSButton(checkboxWithTitle: NSLocalizedString("Stage all changes first", comment: "Commit sheet checkbox"), target: nil, action: nil)
        stageAll.toolTip = NSLocalizedString("Stage every changed file before committing", comment: "Stage-all checkbox tooltip")
        stageAll.frame = NSRect(x: 0, y: 0, width: 340, height: 20)
        stageAll.state = staged == 0 ? .on : .off
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 56))
        accessory.addSubview(field)
        accessory.addSubview(stageAll)

        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Commit to %@", comment: "Commit sheet title; %@ is the branch name"), snapshot.branch)
        if staged == 0 {
            alert.informativeText = unstaged == 1
                ? String(format: NSLocalizedString("Nothing is staged. %ld changed file can be staged for this commit.", comment: "Commit sheet message, one unstaged file"), unstaged)
                : String(format: NSLocalizedString("Nothing is staged. %ld changed files can be staged for this commit.", comment: "Commit sheet message, several unstaged files"), unstaged)
        } else {
            alert.informativeText = String(format: NSLocalizedString("%1$ld staged, %2$ld not staged.", comment: "Commit sheet message; staged and unstaged file counts"), staged, unstaged)
        }
        alert.accessoryView = accessory
        alert.addButton(withTitle: NSLocalizedString("Commit", comment: "Commit sheet button and activity title"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.window.initialFirstResponder = field

        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let message = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else {
                NSSound.beep()
                return
            }
            let shouldStageAll = stageAll.state == .on
            self?.runGitAction(title: NSLocalizedString("Commit", comment: "Commit sheet button and activity title"), detail: snapshot.root.path, refresh: true) {
                if shouldStageAll {
                    try await GitClient.stageAll(at: snapshot.root)
                }
                try await GitClient.commit(message: message, at: snapshot.root)
            }
        }
    }

    private func runGitAction(
        title: String,
        detail: String,
        refresh: Bool = true,
        work: @escaping () async throws -> Void
    ) {
        Task { [weak self] in
            let id = ActivityLog.shared.begin(title: title, detail: detail)
            do {
                try await work()
                ActivityLog.shared.finish(id, status: .completed)
            } catch {
                ActivityLog.shared.finish(id, status: .failed, message: error.localizedDescription)
                self?.presentGitError(error)
            }
            if refresh {
                self?.activePane.refreshGitStatus()
            }
        }
    }

    private func presentGitError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Git command failed", comment: "Error alert title")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Remote

    @objc func connectToServer(_ sender: Any?) {
        presentRemoteConnection(prefill: nil)
    }

    private func presentRemoteConnection(prefill: RemoteConnection?) {
        if remoteConnectionController == nil {
            let controller = RemoteConnectionWindowController()
            controller.onConnect = { [weak self] connection, save in
                guard let self else { return }
                if connection.proto == .smb {
                    if save {
                        self.bookmarkStore.add(RemoteBookmark(connection: connection))
                        self.sidebarViewController.reloadFavorites()
                    }
                    self.mountSMB(connection)
                    return
                }
                Task { [weak self] in
                    // A new SFTP server: its fingerprint has to be confirmed first.
                    guard await SSHHostKeyPrompt.confirm(connection), let self else { return }
                    if save {
                        self.bookmarkStore.add(RemoteBookmark(connection: connection))
                        self.sidebarViewController.reloadFavorites()
                    }
                    let provider = RemoteProviderFactory.make(connection)
                    // As in Finder: a tab opens only once the server answers;
                    // otherwise a message says why, and nothing stays open.
                    do {
                        _ = try await provider.list(connection.rootURL, options: ListOptions())
                    } catch {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = String(
                            format: NSLocalizedString("Could not connect to “%@”", comment: "Alert title; %@ is the server name"),
                            connection.host
                        )
                        alert.informativeText = error.localizedDescription
                        if let window = self.window {
                            alert.beginSheetModal(for: window) { _ in }
                        } else {
                            alert.runModal()
                        }
                        return
                    }
                    self.activeTabs.newRemoteTab(
                        provider: provider,
                        directory: connection.rootURL
                    )
                }
            }
            remoteConnectionController = controller
        }
        remoteConnectionController?.present(on: window, prefill: prefill)
    }

    // MARK: - SMB shares

    /// Mounts an SMB share through macOS and opens it in the active pane.
    private func mountShare(_ url: URL) {
        NetworkShares.mount(url) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let mountPoint):
                self.sidebarViewController.reloadFavorites()
                if let mountPoint {
                    self.open(mountPoint)
                }
            case .failure(.cancelled):
                break
            case .failure(.failed(let code)):
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = NSLocalizedString("The share could not be connected", comment: "SMB mount error title")
                alert.informativeText = String(
                    format: NSLocalizedString("macOS reported error %1$ld while connecting to %2$@.", comment: "SMB mount error message"),
                    Int(code),
                    url.absoluteString.removingPercentEncoding ?? url.absoluteString
                )
                alert.runModal()
            }
        }
    }

    /// Shows a local folder in the active pane, in a new tab if the pane
    /// currently shows something that is not a local folder.
    private func open(_ folder: URL) {
        if activePane.model.isSearchResults || activePane.model.isRemote || activePane.model.isArchive {
            activeTabs.newTab(at: folder)
        } else {
            activePane.model.navigate(to: folder)
        }
    }

    @objc private func connectBookmark(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String,
              let id = UUID(uuidString: raw),
              let bookmark = bookmarkStore.load().first(where: { $0.id == id }) else { return }
        // A saved share needs nothing typed: macOS asks for the password.
        if bookmark.proto == .smb {
            mountSMB(bookmark.connection)
            return
        }
        presentRemoteConnection(prefill: bookmark.connection)
    }

    // MARK: - Saved servers in the sidebar

    /// Where a saved SMB server is mounted, if it is.
    private func mountPoint(of bookmark: RemoteBookmark) -> URL? {
        let share = bookmark.path.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
        let host = SidebarViewController.hostKey(bookmark.host)
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeURLForRemountingKey], options: []) ?? []
        for volume in volumes {
            guard let remount = (try? volume.resourceValues(forKeys: [.volumeURLForRemountingKey]))?.volumeURLForRemounting,
                  remount.scheme?.lowercased() == "smb",
                  SidebarViewController.hostKey(remount.host ?? "") == host else { continue }
            let mountedShare = remount.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if share.isEmpty || mountedShare == share { return volume }
        }
        return nil
    }

    /// The open panes showing a saved SFTP, FTP or WebDAV server.
    private func remotePanes(of bookmark: RemoteBookmark) -> [(tabs: BrowserTabsViewController, pane: BrowserPaneViewController)] {
        var result: [(BrowserTabsViewController, BrowserPaneViewController)] = []
        for tabs in [leftTabs, rightTabs] {
            for pane in tabs.panes where pane.model.isRemote {
                let url = pane.model.directory
                if url.scheme?.lowercased() == bookmark.proto.urlScheme,
                   SidebarViewController.hostKey(url.host ?? "") == SidebarViewController.hostKey(bookmark.host) {
                    result.append((tabs, pane))
                }
            }
        }
        return result
    }

    private func isConnected(_ bookmark: RemoteBookmark) -> Bool {
        bookmark.proto == .smb ? mountPoint(of: bookmark) != nil : !remotePanes(of: bookmark).isEmpty
    }

    /// A click on a saved server: show it when connected, connect otherwise.
    private func openSavedServer(_ bookmark: RemoteBookmark) {
        if bookmark.proto == .smb {
            if let volume = mountPoint(of: bookmark) {
                open(volume)
            } else {
                mountSMB(bookmark.connection)
            }
            return
        }
        if let open = remotePanes(of: bookmark).first,
           let index = open.tabs.panes.firstIndex(where: { $0 === open.pane }) {
            open.tabs.selectTab(index)
            open.pane.activate()
            return
        }
        presentRemoteConnection(prefill: bookmark.connection)
    }

    /// Eject in the sidebar: unmount the share, or close the server's tabs.
    private func disconnect(_ bookmark: RemoteBookmark) {
        if bookmark.proto == .smb {
            if let volume = mountPoint(of: bookmark) { eject(volume) }
            return
        }
        let host = SidebarViewController.hostKey(bookmark.host)
        closeRemoteTabs { $0.scheme?.lowercased() == bookmark.proto.urlScheme && SidebarViewController.hostKey($0.host ?? "") == host }
    }

    /// Closes the tabs showing a server; a side left without tabs gets a
    /// Home tab.
    private func closeRemoteTabs(where matches: (URL) -> Bool) {
        for tabs in [leftTabs, rightTabs] {
            for (index, pane) in tabs.panes.enumerated().reversed() where pane.model.isRemote && matches(pane.model.directory) {
                if tabs.panes.count == 1 {
                    tabs.newTab(at: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
                }
                tabs.closeTab(index)
            }
        }
        sidebarViewController.reloadFavorites()
    }

    /// Mounts an SMB server or share given in the Connect to Server dialog.
    func mountSMB(_ connection: RemoteConnection) {
        let user = connection.username.trimmingCharacters(in: .whitespaces)
        let share = connection.path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let address = "smb://" + (user.isEmpty ? "" : user + "@") + connection.host + (share.isEmpty ? "" : "/" + share)
        guard let url = NetworkShares.smbURL(from: address) else {
            NSSound.beep()
            return
        }
        mountShare(url)
    }

    @objc private func forgetBookmarks(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Forget all saved servers?", comment: "Forget servers alert title")
        alert.informativeText = NSLocalizedString("Saved addresses are removed. Passwords were never stored.", comment: "Forget servers alert message")
        alert.addButton(withTitle: NSLocalizedString("Forget", comment: "Forget servers alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        bookmarkStore.removeAll()
        sidebarViewController.reloadFavorites()
    }

    // MARK: - Search

    @objc func find(_ sender: Any?) {
        activePane.beginSearch()
    }

    @objc func showAdvancedSearch(_ sender: Any?) {
        guard !activePane.model.isSearchResults, !activePane.model.isRemote else { return }
        presentAdvancedSearch(
            root: activePane.model.directory,
            recursive: nil,
            focusContent: false
        )
    }

    @objc private func handleAdvancedSearch(_ notification: Notification) {
        guard let root = notification.userInfo?["root"] as? URL else { return }
        presentAdvancedSearch(
            root: root,
            recursive: notification.userInfo?["recursive"] as? Bool,
            focusContent: notification.userInfo?["focusContent"] as? Bool ?? false
        )
    }

    // MARK: - Testing hooks

    func testNavigate(to url: URL) {
        activePane.model.navigate(to: url)
    }

    func testSetTheme(_ id: String) {
        guard let theme = ThemeStore.shared.theme(withID: id) else { return }
        applyTheme(theme)
    }

    func testNewTab(at url: URL) {
        activeTabs.newTab(at: url)
    }

    func testOpenAdvancedSearch(root: URL, recursive: Bool, focusContent: Bool) {
        presentAdvancedSearch(root: root, recursive: recursive, focusContent: focusContent)
    }

    /// How many tabs the side without the cursor has.
    var testOtherTabCount: Int { otherTabs.panes.count }

    /// Whether the Advanced Search window is on screen.
    var testAdvancedSearchShown: Bool { searchWindowController?.window?.isVisible == true }

    func testCloseAdvancedSearch() { searchWindowController?.window?.close() }

    func testSelectTab(_ index: Int) {
        activeTabs.selectTab(index)
    }

    func testOpenRemote(_ connection: RemoteConnection) {
        let provider = RemoteProviderFactory.make(connection)
        activeTabs.newRemoteTab(provider: provider, directory: connection.rootURL)
    }

    #if DEBUG
    func testSelect(_ pattern: String) {
        _ = activePane.selectItems(matching: SelectionPattern("*"), adding: false, includeFolders: true)
        let count = activePane.selectItems(matching: SelectionPattern(pattern), adding: true, includeFolders: true)
        ScriptedDialogAnswers.log("[bridge] pane \(activePaneIndex) in \(activePane.model.directory.lastPathComponent): \(count) selected, \(activePane.selectedItems.map(\.name))")
    }

    var testSidebar: SidebarViewController { sidebarViewController }

    /// Test runs: with a preview on both sides, what a press on the line
    /// between the panes lands on, at the round handle and away from it.
    func testJunctionHits() -> String {
        if isSinglePane { toggleSinglePane(nil) }
        leftTabs.setPreviewVisible(true)
        rightTabs.setPreviewVisible(true)
        window?.layoutIfNeeded()
        guard let content = window?.contentView, let handle = leftTabs.junctionRectInWindow,
              let other = rightTabs.junctionRectInWindow else { return "no handle" }
        // The middle of the divider between the panes.
        let lineX = (handle.maxX + other.minX) / 2
        func hit(_ y: CGFloat) -> String {
            let view = content.hitTest(content.convert(NSPoint(x: lineX, y: y), from: nil))
            return view.map { String(describing: type(of: $0)) } ?? "nothing"
        }
        return "handle=\(hit(handle.midY)) line=\(hit(handle.midY + 120))"
    }

    /// Drops files on the sidebar row of a folder, the way a drag does.
    func testSidebarDrop(_ urls: [URL], onFolder folder: URL, modifiers: NSEvent.ModifierFlags) -> Bool {
        sidebarViewController.testDropFiles(urls, onFolder: folder, modifiers: modifiers)
    }

    func testActivatePane(_ index: Int) {
        activatePane(index)
        activePane.activate()
    }

    /// Steers the comparison in the preview areas the way its buttons do:
    /// `compare` (two paths), `send` a block from a side, `undo`, `redo`,
    /// `save` a side, `exit`. Answers with its state.
    func testMerge(_ action: String, left: String?, right: String?, index: Int, side: FileComparison.Side) -> [String: Any] {
        let tabs = side == .left ? leftTabs : rightTabs
        switch action {
        case "compare":
            if let left, let right {
                showComparisonInPreviews(left: URL(fileURLWithPath: left), right: URL(fileURLWithPath: right))
            }
        case "send": tabs.testPressComparisonArrow(index)
        case "undo": history.undo()
        case "redo": history.redo()
        case "save": tabs.onSaveComparison?()
        case "exit": tabs.onExitComparison?()
        default: break
        }
        return [
            "comparing": leftTabs.isComparing && rightTabs.isComparing,
            "hunks": previewMerge?.merge.hunks.count ?? -1,
            "modifiedLeft": previewMerge?.isModified(.left) ?? false,
            "modifiedRight": previewMerge?.isModified(.right) ?? false,
            "canUndo": history.canUndo,
            "canRedo": history.canRedo,
            "undoTitle": history.undoTitle,
            "saveShownLeft": leftTabs.testComparisonSaveShown,
            "saveShownRight": rightTabs.testComparisonSaveShown
        ]
    }
    #endif

    /// Chooses a ready-made shortcut layout, as the shortcuts window does.
    func testSetShortcutPreset(_ name: String) {
        guard let preset = ShortcutPreset(rawValue: name) else { return }
        shortcuts.setPreset(preset)
        applyShortcuts()
    }

    /// Puts a key press into the app's event queue, as the keyboard does.
    /// Without `key` it types what the key code types on this Mac's layout.
    func testPostKey(_ key: String, code: UInt16, modifiers: ShortcutModifiers) {
        var characters = key
        var unmodified = key
        if key.isEmpty, let press = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) {
            press.flags = CGEventFlags(rawValue: UInt64(modifiers.eventFlags.rawValue))
            let typed = NSEvent(cgEvent: press)
            characters = typed?.characters ?? ""
            unmodified = typed?.charactersIgnoringModifiers ?? ""
            // Keys with ⌘ go to the menu, which only takes ⇧⌘ from an event
            // as macOS makes it.
            if modifiers.contains(.command), let typed {
                _ = NSApp.mainMenu?.performKeyEquivalent(with: typed)
                return
            }
        }
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.eventFlags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: characters, charactersIgnoringModifiers: unmodified, isARepeat: false, keyCode: code
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    #if DEBUG
    /// Gives the keyboard to a part of the window, as a click there does.
    func testFocus(_ part: String) -> String {
        func first(_ view: NSView?, _ matches: (NSView) -> Bool) -> NSView? {
            guard let view, !view.isHidden else { return nil }
            if matches(view) { return view }
            for child in view.subviews { if let found = first(child, matches) { return found } }
            return nil
        }
        switch part {
        case "nothing": window?.makeFirstResponder(nil)
        case "sidebar": window?.makeFirstResponder(first(testSidebar.view) { $0 is NSOutlineView })
        case "preview": window?.makeFirstResponder(first(window?.contentView) { ($0 as? NSTextView).map { !$0.isFieldEditor } ?? false })
        case "list": activePane.activate()
        default: break
        }
        return (window?.firstResponder).map { String(describing: type(of: $0)) } ?? "none"
    }
    #endif

    /// Offers a key to the menu bar, as a key press in the file list does.
    @discardableResult
    func testPressMenuKey(_ key: String, modifiers: ShortcutModifiers) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.eventFlags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
        ) else { return false }
        // ⌘ keys go to the menu bar itself; all others take the way they
        // take from the file list.
        if modifiers.contains(.command) { return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false }
        return MenuKeyRouting.performMenuKey(event)
    }

    /// Invokes a whitelisted selector on the active pane or the controller.
    @discardableResult
    func testInvoke(_ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        if activePane.responds(to: selector) {
            activePane.perform(selector, with: nil)
            return true
        }
        if responds(to: selector) {
            perform(selector, with: nil)
            return true
        }
        return false
    }

    private func presentAdvancedSearch(root: URL, recursive: Bool?, focusContent: Bool) {
        guard root.isFileURL else { return }
        if searchWindowController == nil {
            let controller = AdvancedSearchWindowController()
            controller.onShowInTab = { [weak self] items in
                self?.activeTabs.newSearchResultsTab(items: items)
            }
            controller.onOpenFolder = { [weak self] url in
                self?.activeTabs.newTab(at: url)
            }
            searchWindowController = controller
        }
        searchWindowController?.window?.place(onScreenOf: window)
        searchWindowController?.present(
            scope: root,
            recursive: recursive,
            focusContent: focusContent
        )
    }

    // MARK: - Quick Look and info

    @objc func quickLook(_ sender: Any?) {
        activePane.performQuickLook()
    }

    @objc func editSelection(_ sender: Any?) {
        activePane.editSelection()
    }

    @objc func showInfo(_ sender: Any?) {
        presentInfo(for: activePane.selectionOrFolderURLs)
    }

    @objc func calculateFolderSizes(_ sender: Any?) {
        activePane.calculateFolderSizes()
    }

    @objc func toggleRemoteFolderSizes(_ sender: Any?) {
        FolderSizer.isAutomaticForRemote.toggle()
        allPanes.forEach { $0.automaticFolderSizesChanged() }
    }

    @objc func toggleAutomaticFolderSizes(_ sender: Any?) {
        FolderSizer.isAutomatic.toggle()
        allPanes.forEach { $0.automaticFolderSizesChanged() }
    }

    @objc private func handleGetInfo(_ notification: Notification) {
        guard let urls = notification.userInfo?["urls"] as? [URL], !urls.isEmpty else { return }
        presentInfo(for: urls)
    }

    private func presentInfo(for urls: [URL]) {
        guard !urls.isEmpty else { return }
        if infoWindowController == nil {
            infoWindowController = InfoWindowController()
        }
        infoWindowController?.window?.place(onScreenOf: window)
        infoWindowController?.showInfo(for: urls)
    }

    // MARK: - Activity

    @objc func showActivity(_ sender: Any?) {
        if activityWindowController == nil {
            activityWindowController = ActivityWindowController()
        }
        activityWindowController?.window?.place(onScreenOf: window)
        activityWindowController?.present()
    }

    // MARK: - Undo

    // While the user types (search field, path field, a sheet), ⌘Z belongs
    // to the text, not to the last file operation.
    @objc func undo(_ sender: Any?) {
        if let text = editingTextView, text.isEditable { text.undoManager?.undo(); return }
        if terminalHasFocus { return }
        history.undo()
    }

    @objc func redo(_ sender: Any?) {
        if let text = editingTextView, text.isEditable { text.undoManager?.redo(); return }
        if terminalHasFocus { return }
        history.redo()
    }

    private func presentOperationError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("The operation could not be completed", comment: "Error alert title")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func updateWindowTitle() {
        if activePane.model.isArchive {
            window?.title = activePane.model.displayName
            window?.subtitle = NSLocalizedString("Archive", comment: "Window subtitle while browsing an archive")
            return
        }
        if activePane.model.isRemote {
            let provider = activePane.model.fileProvider
            let path = activePane.model.directory.path
            window?.title = path == "/" ? provider.displayName : activePane.model.directory.lastPathComponent
            window?.subtitle = provider.displayName
            return
        }
        if activePane.model.isRecents {
            window?.title = BrowserModel.recentsName
            window?.subtitle = NSLocalizedString("The files used last", comment: "Window subtitle for Recents")
            return
        }
        if activePane.model.isSearchResults {
            window?.title = NSLocalizedString("Search Results", comment: "Window title for search results")
            window?.subtitle = NSLocalizedString("Recursive search results", comment: "Window subtitle for search results")
            return
        }
        window?.title = activePane.model.displayName
        window?.subtitle = activePane.model.directory.deletingLastPathComponent().path
    }

    @objc private func browserModelDidChange(_ notification: Notification) {
        guard let model = notification.object as? BrowserModel else { return }
        if model === activePane.model {
            updateWindowTitle()
        }
    }

    /// The tab a treemap's clicks use on the other side, and the folder it
    /// was left showing. Each map (by the folder it was made for) has its
    /// own tab; once you navigate in that tab yourself it is yours, and the
    /// map's next click opens a new one.
    private struct TreemapTabLink {
        weak var pane: BrowserPaneViewController?
        var directory: URL
    }
    private var treemapTabs: [String: TreemapTabLink] = [:]

    @objc private func handleRevealInOtherPane(_ notification: Notification) {
        guard let sender = notification.object as? BrowserPaneViewController,
              let url = notification.userInfo?["url"] as? URL else { return }
        let toRight = sender === leftTabs.activePane
        let tabs = toRight ? rightTabs : leftTabs
        let openFolder = notification.userInfo?["openFolder"] as? Bool == true
        let mapRoot = (notification.userInfo?["mapRoot"] as? URL) ?? url
        let forceNew = notification.userInfo?["newTab"] as? Bool == true
        let key = (toRight ? "R:" : "L:") + mapRoot.standardizedFileURL.path
        treemapTabs = treemapTabs.filter { $0.value.pane != nil }
        let target: BrowserPaneViewController
        if !forceNew,
           let link = treemapTabs[key], let existing = link.pane,
           let index = tabs.panes.firstIndex(where: { $0 === existing }),
           existing.model.directory.standardizedFileURL == link.directory.standardizedFileURL {
            if index != tabs.activeIndex { tabs.selectTab(index) }
            target = existing
        } else {
            // A tab of its own for this map, reused by its next clicks.
            tabs.newTab(at: openFolder ? url : url.deletingLastPathComponent())
            target = tabs.activePane
        }
        if openFolder {
            if target.model.directory.standardizedFileURL != url.standardizedFileURL {
                target.model.navigate(to: url)
            }
        } else {
            target.reveal(url)
        }
        treemapTabs[key] = TreemapTabLink(pane: target, directory: target.model.directory)
        // Keep working in the treemap.
        sender.activate()
    }

    @objc public func openInNewTabInOtherPane(_ sender: Any?) {
        activePane.openInNewTabInOtherPane()
    }

    /// The selected folders (or the folders of the selected files, with the
    /// file selected) open as new tabs on the other side; focus stays here.
    @objc private func handleOpenInNewTabInOtherPane(_ notification: Notification) {
        guard let sender = notification.object as? BrowserPaneViewController,
              let urls = notification.userInfo?["urls"] as? [URL], !urls.isEmpty else { return }
        let target = sender === leftTabs.activePane ? rightTabs : leftTabs
        if isSinglePane { toggleSinglePane(nil) }
        for url in urls {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            target.newTab(at: isFolder ? url : url.deletingLastPathComponent())
            if !isFolder { target.activePane.reveal(url) }
        }
        sender.activate()
    }

    @objc private func handleOpenInOtherPane(_ notification: Notification) {
        guard let sender = notification.object as? BrowserPaneViewController,
              let url = notification.userInfo?["url"] as? URL else { return }
        let target = sender === leftTabs.activePane ? rightTabs : leftTabs
        // A results list, server or archive cannot show a local folder, so
        // the folder gets a tab of its own there, as from the sidebar.
        let pane = target.activePane
        if pane.model.isSearchResults || pane.model.isRemote || pane.model.isArchive {
            target.newTab(at: url)
        } else if notification.userInfo?["select"] == nil {
            pane.model.navigate(to: url)
        }
        if let file = notification.userInfo?["select"] as? URL {
            target.activePane.reveal(file)
        }
        target.activePane.activate()
    }

    // MARK: - State

    public func saveWindowState() {
        guard let window else { return }
        let (left, leftActive) = leftTabs.savedTabs()
        let (right, rightActive) = rightTabs.savedTabs()

        let state = WindowState(
            frame: window.frame,
            sidebarWidth: sidebarWidth(),
            splitRatio: splitRatio(),
            singlePane: isSinglePane,
            horizontalPanes: false,
            left: left.first ?? PaneState(path: NSHomeDirectory()),
            right: right.first ?? PaneState(path: NSHomeDirectory()),
            activePane: activePaneIndex,
            leftTabs: left,
            rightTabs: right,
            leftActiveTab: leftActive,
            rightActiveTab: rightActive
        )
        stateStore.save(state)
    }

    // MARK: - Workspaces

    private let workspaceStore = WorkspaceStore()

    /// The open tabs of both sides as a workspace called `name`.
    private func currentWorkspace(named name: String) -> Workspace {
        let (left, leftActive) = leftTabs.savedTabs()
        let (right, rightActive) = rightTabs.savedTabs()
        return Workspace(
            name: name,
            leftTabs: left.isEmpty ? [PaneState(path: NSHomeDirectory())] : left,
            rightTabs: right.isEmpty ? [PaneState(path: NSHomeDirectory())] : right,
            leftActiveTab: leftActive,
            rightActiveTab: rightActive,
            activePane: activePaneIndex
        )
    }

    /// Replaces the tabs on both sides with the workspace's tabs. The tabs
    /// open before are kept as the one unsaved entry under Workspaces (until
    /// saved or Gubu quits), unless a saved workspace holds them already.
    public func openWorkspace(_ workspace: Workspace) {
        var previous = currentWorkspace(named: "")
        previous.name = previous.suggestedName
        let saved = workspaceStore.load()
        if previous.hasSameTabs(as: workspace) {
            // Nothing would change; keep the entry as it is.
        } else if saved.contains(where: { $0.hasSameTabs(as: previous) }) {
            sidebarViewController.unsavedWorkspace = nil
        } else {
            sidebarViewController.unsavedWorkspace = previous
        }
        leftTabs.replaceTabs(with: workspace.leftTabs, activeTab: workspace.leftActiveTab)
        rightTabs.replaceTabs(with: workspace.rightTabs, activeTab: workspace.rightActiveTab)
        activatePane(workspace.activePane == 1 ? 1 : 0)
        updateWindowTitle()
    }

    @objc func saveTabsAsWorkspace(_ sender: Any?) {
        askToSave(currentWorkspace(named: ""), placeholder: activePane.model.displayName)
    }

    /// Asks for a name and saves the workspace under it. The unsaved entry
    /// in the sidebar comes with its suggested name filled in, and goes
    /// once it is saved.
    private func askToSave(_ workspace: Workspace, placeholder: String? = nil) {
        guard let window else { return }
        let isUnsaved = sidebarViewController.unsavedWorkspace == workspace
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Save Tabs as Workspace", comment: "Save workspace alert title")
        alert.informativeText = NSLocalizedString("The tabs on both sides are saved under this name. Pick the workspace in the sidebar or in Window › Workspaces to open them again. Using an existing name replaces its tabs.", comment: "Save workspace alert message")
        alert.addButton(withTitle: NSLocalizedString("Save", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        let field = NSTextField(string: isUnsaved ? workspace.name : "")
        field.placeholderString = placeholder ?? workspace.suggestedName
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            var name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = field.placeholderString ?? "Workspace" }
            var saved = workspace
            saved.id = UUID()
            saved.name = name
            self.workspaceStore.add(saved)
            if isUnsaved { self.sidebarViewController.unsavedWorkspace = nil }
        }
    }

    /// Saves the open tabs into an existing workspace.
    private func updateWorkspace(_ workspace: Workspace) {
        workspaceStore.update(workspace.id, with: currentWorkspace(named: workspace.name))
    }

    @objc func openWorkspaceFromMenu(_ sender: NSMenuItem) {
        guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)),
              let workspace = workspaceStore.load().first(where: { $0.id == id }) else { return }
        openWorkspace(workspace)
    }

    private func populateWorkspaces(_ menu: NSMenu) {
        let workspaces = workspaceStore.load()
        if workspaces.isEmpty {
            let empty = menu.addItem(withTitle: NSLocalizedString("No Workspaces", comment: "Workspaces menu placeholder"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            return
        }
        for workspace in workspaces {
            let item = NSMenuItem(title: workspace.name, action: #selector(openWorkspaceFromMenu(_:)), keyEquivalent: "")
            item.representedObject = workspace.id.uuidString
            item.target = self
            item.toolTip = workspace.summary
            menu.addItem(item)
        }
    }

    private func splitRatio() -> Double {
        let left = leftTabs.view.frame.width
        let right = rightTabs.view.frame.width
        let total = left + right
        guard total > 0 else { return 0.5 }
        return Double(left / total)
    }

    private func sidebarWidth() -> Double {
        Double(sidebarViewController.view.frame.width)
    }

    // MARK: - Commands

    // MARK: - Select by pattern

    @objc func selectByPattern(_ sender: Any?) {
        askForPattern(adding: true)
    }

    @objc func deselectByPattern(_ sender: Any?) {
        askForPattern(adding: false)
    }

    private func askForPattern(adding: Bool) {
        guard let window, window.attachedSheet == nil else { return }
        let defaults = UserDefaults.standard
        let alert = NSAlert()
        alert.messageText = adding
            ? NSLocalizedString("Select by Pattern", comment: "Select by pattern alert title")
            : NSLocalizedString("Deselect by Pattern", comment: "Deselect by pattern alert title")
        alert.informativeText = NSLocalizedString("Names like *.jpg or IMG_2024*; separate several with a semicolon. Text without * or ? matches names that contain it. Case is ignored.", comment: "Select by pattern alert message")
        alert.addButton(withTitle: adding
            ? NSLocalizedString("Select", comment: "Select by pattern button")
            : NSLocalizedString("Deselect", comment: "Deselect by pattern button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))

        let field = NSTextField(string: defaults.string(forKey: "Gubu.selectPattern.last") ?? "*.")
        field.frame = NSRect(x: 0, y: 26, width: 280, height: 24)
        let folders = NSButton(checkboxWithTitle: NSLocalizedString("Include folders", comment: "Select by pattern checkbox"), target: nil, action: nil)
        folders.state = defaults.bool(forKey: "Gubu.selectPattern.folders") ? .on : .off
        folders.frame = NSRect(x: 0, y: 0, width: 280, height: 20)
        folders.toolTip = NSLocalizedString("Also select folders whose names match", comment: "Select by pattern checkbox tooltip")
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 52))
        accessory.addSubview(field)
        accessory.addSubview(folders)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = field

        let pane = activePane
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let pattern = SelectionPattern(field.stringValue)
            guard !pattern.isEmpty else { return }
            defaults.set(field.stringValue, forKey: "Gubu.selectPattern.last")
            defaults.set(folders.state == .on, forKey: "Gubu.selectPattern.folders")
            if pane.selectItems(matching: pattern, adding: adding, includeFolders: folders.state == .on) == 0 {
                NSSound.beep()
            }
        }
    }

    // MARK: - History

    private let recentFolders = RecentFolders()

    @objc func openRecentFolder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        showFolder(URL(fileURLWithPath: FolderFallback.existingFolder(for: path), isDirectory: true))
    }

    @objc func clearRecentFolders(_ sender: Any?) {
        recentFolders.clear()
    }

    private func populateRecentFolders(_ menu: NSMenu) {
        let paths = recentFolders.existing()
        if paths.isEmpty {
            let empty = menu.addItem(withTitle: NSLocalizedString("No Recent Folders", comment: "Recent Folders menu placeholder"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
        }
        for path in paths {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let item = NSMenuItem(title: Self.historyTitle(for: url), action: #selector(openRecentFolder(_:)), keyEquivalent: "")
            item.representedObject = path
            item.target = self
            item.image = Self.historyIcon(for: url)
            item.toolTip = (path as NSString).abbreviatingWithTildeInPath
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(title: NSLocalizedString("Clear Menu", comment: "Recent Folders menu item"), action: paths.isEmpty ? nil : #selector(clearRecentFolders(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    private static func historyTitle(for url: URL) -> String {
        if url.path.hasSuffix("/com~apple~CloudDocs") { return "iCloud Drive" }
        let name = url.isFileURL ? FileManager.default.displayName(atPath: url.path) : url.lastPathComponent
        return name.isEmpty ? "/" : name
    }

    private static func historyIcon(for url: URL) -> NSImage? {
        let image: NSImage?
        if url.isFileURL, FileManager.default.fileExists(atPath: url.path) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        }
        image?.size = NSSize(width: 16, height: 16)
        return image
    }

    /// Go ▸ Favorites… (⌃D): the favorites as a menu over the active pane,
    /// as Total Commander's directory hotlist. Each one has the first letter
    /// of its name, which opens it at once, or, when several have it, goes
    /// from one to the next; the arrow keys and Return work too.
    @objc public func showFavoritesHotlist(_ sender: Any?) {
        let menu = NSMenu(title: NSLocalizedString("Favorites", comment: "Sidebar section"))
        menu.autoenablesItems = false
        let entries = FavoritesHotlist.entries(from: FavoritesStore().load())
        if entries.isEmpty {
            let empty = menu.addItem(withTitle: NSLocalizedString("No Favorites", comment: "Favorites hotlist placeholder"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
        }
        func add(_ entries: [FavoritesHotlist.Entry], to menu: NSMenu) {
            for entry in entries {
                let item = NSMenuItem(title: entry.name, action: nil, keyEquivalent: "")
                menu.addItem(item)
                if let folders = entry.submenu {
                    let submenu = NSMenu(title: entry.name)
                    submenu.autoenablesItems = false
                    add(folders, to: submenu)
                    item.submenu = submenu
                    MenuLetters.setLetter(entry.key, of: item)
                    item.isEnabled = !folders.isEmpty
                    item.image = NSImage(systemSymbolName: entry.symbol ?? "list.bullet.indent", accessibilityDescription: nil)
                    continue
                }
                MenuLetters.setLetter(entry.key, of: item)
                item.action = #selector(openHotlistFavorite(_:))
                item.representedObject = entry.path
                item.target = self
                item.image = Self.historyIcon(for: URL(fileURLWithPath: entry.path, isDirectory: true))
                item.toolTip = (entry.path as NSString).abbreviatingWithTildeInPath
            }
        }
        add(entries, to: menu)
        // As in Total Commander, the same menu takes the folder shown in,
        // and here out again.
        menu.addItem(.separator())
        func addCommand(_ title: String, _ key: String, _ symbol: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            Self.setPlainKey(key, of: item)
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        if favoriteOfFolder != nil {
            addCommand(NSLocalizedString("Remove Current Folder", comment: "Favorites menu item: takes the folder the pane shows out of the favorites"), "-", "minus", #selector(removeFolderFromFavorites(_:)))
        } else {
            addCommand(NSLocalizedString("Add Current Folder", comment: "Favorites menu item: adds the folder the pane shows"), "+", "plus", #selector(addFolderToFavorites(_:)), enabled: folderForFavorites != nil)
        }
        addCommand(NSLocalizedString("Configure…", comment: "Favorites menu item: opens the window to change the favorites"), "*", "slider.horizontal.3", #selector(configureFavorites(_:)))
        popUp(menu, over: activePane)
    }

    /// A key without ⌘ in an open menu, as typed on any keyboard: macOS
    /// would look for * where it is on a US one.
    private static func setPlainKey(_ key: String, of item: NSMenuItem) {
        item.allowsAutomaticKeyEquivalentLocalization = false
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = []
    }

    /// The favorite the active pane shows, if it is one.
    private var favoriteOfFolder: Favorite? {
        let model = activePane.model
        guard !model.isRemote, !model.isArchive, !model.isSearchResults, model.directory.isFileURL else { return nil }
        return FavoritesList(roots: FavoritesStore().load()).item(for: model.directory)
    }

    @objc func removeFolderFromFavorites(_ sender: Any?) {
        guard let favorite = favoriteOfFolder else { return NSSound.beep() }
        let store = FavoritesStore()
        store.save(FavoritesEditing.remove(favorite.id, in: store.load()))
        sidebarViewController.reloadFavorites()
        if let window {
            HUDMessage.show(favorite.localizedName, detail: NSLocalizedString("Removed from Favorites", comment: "Small print under a folder's name"), over: window)
        }
    }

    /// The window to add, sort, rename and group the favorites.
    @objc func configureFavorites(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return NSSound.beep() }
        let store = FavoritesStore()
        let model = activePane.model
        let editor = FavoritesEditorWindowController(
            list: FavoritesList(roots: store.load()),
            folder: model.isRemote || model.isArchive || model.isSearchResults ? nil : model.directory
        )
        editor.onSave = { [weak self] list in
            store.save(list.stored(in: store.load()))
            self?.sidebarViewController.reloadFavorites()
        }
        editor.onDismiss = { [weak self] in self?.favoritesEditor = nil }
        favoritesEditor = editor
        editor.present(on: window)
    }

    #if DEBUG
    /// Keys the next menu that opens gets, for a test.
    var testMenuKeys: String?
    var testFavoritesEditor: FavoritesEditorWindowController? { favoritesEditor }
    #endif

    /// The active pane's folder, unless it is a favorite already or no folder
    /// of this Mac (on a server, in an archive, search results).
    private var folderForFavorites: URL? {
        let model = activePane.model
        guard !model.isRemote, !model.isArchive, !model.isSearchResults, model.directory.isFileURL,
              !FavoritesEditing.contains(model.directory, in: FavoritesStore().load()) else { return nil }
        return model.directory
    }

    @objc func addFolderToFavorites(_ sender: Any?) {
        guard let folder = folderForFavorites else { return NSSound.beep() }
        let store = FavoritesStore()
        store.save(FavoritesEditing.add([folder], at: nil, in: store.load()))
        sidebarViewController.reloadFavorites()
        if let window {
            HUDMessage.show(
                FileManager.default.displayName(atPath: folder.path),
                detail: NSLocalizedString("Added to Favorites", comment: "Small print under a folder's name"), over: window
            )
        }
    }

    /// A menu at the top left of a pane's list, where the eye is.
    private func popUp(_ menu: NSMenu, over pane: BrowserPaneViewController) {
        let view = pane.view
        let inset: CGFloat = 60
        let point = NSPoint(x: 24, y: view.isFlipped ? inset : view.bounds.height - inset)
        #if DEBUG
        if let keys = testMenuKeys {
            testMenuKeys = nil
            ScriptedDialogAnswers.log("[menuKeys] " + MenuLetters.test(menu, typing: keys))
            return
        }
        // An open menu would hold up a test run.
        if ProcessInfo.processInfo.environment["GUBU_TESTING"] == "1" {
            ScriptedDialogAnswers.log("[popUp] \(menu.title): " + menu.items.filter { !$0.isSeparatorItem }.map { item in
                let title = item.title + (item.submenu.map { " [" + $0.items.map(\.title).joined(separator: ", ") + "]" } ?? "")
                return item.isEnabled ? title : "(\(title))"
            }.joined(separator: ", "))
            return
        }
        #endif
        MenuLetters.popUp(menu, positioning: menu.items.first, at: point, in: view)
    }

    // MARK: - Total Commander commands

    /// ⌥F1 / ⌥F2: the disks, shares and saved servers as a menu over the
    /// left or right side, each with a letter, as Total Commander's drive
    /// list. The side that is picked becomes the active one.
    @objc public func showLocationsMenuLeft(_ sender: Any?) { showLocationsMenu(onLeft: true) }
    @objc public func showLocationsMenuRight(_ sender: Any?) { showLocationsMenu(onLeft: false) }

    private func showLocationsMenu(onLeft: Bool) {
        let tabs = (onLeft || isSinglePane) ? leftTabs : rightTabs
        let entries = locationEntries()
        let menu = NSMenu(title: NSLocalizedString("Locations", comment: "Sidebar section"))
        menu.autoenablesItems = false
        for (entry, key) in zip(entries, FavoritesHotlist.keys(for: entries.map(\.name))) {
            let item = NSMenuItem(title: entry.name, action: #selector(openLocationFromMenu(_:)), keyEquivalent: "")
            MenuLetters.setLetter(key, of: item)
            item.target = self
            item.image = entry.image
            item.representedObject = LocationChoice(url: entry.url, bookmark: entry.bookmark, tabs: tabs)
            menu.addItem(item)
        }
        popUp(menu, over: tabs.activePane)
    }

    private final class LocationChoice: NSObject {
        let url: URL?
        let bookmark: RemoteBookmark?
        weak var tabs: BrowserTabsViewController?
        init(url: URL?, bookmark: RemoteBookmark?, tabs: BrowserTabsViewController) {
            self.url = url
            self.bookmark = bookmark
            self.tabs = tabs
        }
    }

    /// Mounted volumes (the startup disk first), iCloud Drive, then the
    /// saved servers that are not connected.
    private func locationEntries() -> [(name: String, url: URL?, bookmark: RemoteBookmark?, image: NSImage?)] {
        func icon(_ path: String) -> NSImage {
            let image = NSWorkspace.shared.icon(forFile: path)
            image.size = NSSize(width: 16, height: 16)
            return image
        }
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey]
        let volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [])
            .filter { (try? $0.resourceValues(forKeys: Set(keys)))?.volumeIsBrowsable ?? true }
        var entries = volumes.map { url -> (name: String, url: URL?, bookmark: RemoteBookmark?, image: NSImage?) in
            let name = url.path == "/" ? "Macintosh HD" : ((try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? url.lastPathComponent)
            return (name, url, nil, icon(url.path))
        }
        entries.sort { lhs, rhs in
            if lhs.url?.path == "/" { return true }
            if rhs.url?.path == "/" { return false }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        let iCloud = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if FileManager.default.fileExists(atPath: iCloud.path) {
            entries.append(("iCloud Drive", iCloud, nil, icon(iCloud.path)))
        }
        for bookmark in bookmarkStore.load() where !isConnected(bookmark) {
            var host = bookmark.host
            if host.lowercased().hasSuffix(".local") { host = String(host.dropLast(6)) }
            let share = NetworkSidebar.shareName(bookmark)
            let name = bookmark.proto == .smb && !share.isEmpty ? "\(share) (\(host))" : host
            entries.append((name, nil, bookmark, NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)))
        }
        return entries
    }

    @objc private func openLocationFromMenu(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? LocationChoice, let tabs = choice.tabs else { return }
        tabs.activePane.activate()
        if let bookmark = choice.bookmark {
            openSavedServer(bookmark)
        } else if let url = choice.url {
            showFolder(url)
        }
    }

    /// ⌃⇧← / ⌃⇧→: the selected folder (or, with none selected, the folder
    /// shown) opens in the left or right side, as ⌃← / ⌃→ in Total Commander.
    @objc public func openInLeftSide(_ sender: Any?) { openSelectedFolder(onLeft: true) }
    @objc public func openInRightSide(_ sender: Any?) { openSelectedFolder(onLeft: false) }

    private func openSelectedFolder(onLeft: Bool) {
        let pane = activePane
        let folder = pane.selectedItems.first(where: \.isBrowsableDirectory)?.url ?? pane.model.directory
        let here = isSinglePane || (onLeft ? 0 : 1) == activePaneIndex
        pane.openFolder(folder, in: here ? .here : .otherPane)
    }

    /// ⌥↓: the folders before this one, as holding Back shows them.
    @objc public func showFolderHistory(_ sender: Any?) {
        if !activePane.showBackHistory() { NSSound.beep() }
    }

    /// ⌃\: the top folder of the disk, share or server shown.
    @objc public func goToVolumeRoot(_ sender: Any?) {
        let model = activePane.model
        guard !model.isSearchResults, !model.isArchive else { NSSound.beep(); return }
        if model.isRemote {
            guard var components = URLComponents(url: model.directory, resolvingAgainstBaseURL: false) else { return }
            components.path = "/"
            if let root = components.url { model.navigate(to: root) }
            return
        }
        guard let volume = (try? model.directory.resourceValues(forKeys: [.volumeURLKey]))?.volume else { NSSound.beep(); return }
        model.navigate(to: volume)
    }

    /// ⌃⇧F: disconnects the server or network share the active side shows.
    @objc public func disconnectActivePane(_ sender: Any?) {
        let model = activePane.model
        if model.isRemote {
            let scheme = model.directory.scheme?.lowercased()
            let host = SidebarViewController.hostKey(model.directory.host ?? "")
            closeRemoteTabs { $0.scheme?.lowercased() == scheme && SidebarViewController.hostKey($0.host ?? "") == host }
            return
        }
        let values = try? model.directory.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey])
        guard let volume = values?.volume, values?.volumeIsLocal == false else { NSSound.beep(); return }
        eject(volume)
    }

    @objc func openHotlistFavorite(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            NSSound.beep()
            return
        }
        showFolder(URL(fileURLWithPath: path, isDirectory: true))
    }

    @objc public func goBack(_ sender: Any?) {
        guard !activePane.model.isSearchResults else { return }
        activePane.model.goBack()
    }

    @objc public func goForward(_ sender: Any?) {
        guard !activePane.model.isSearchResults else { return }
        activePane.model.goForward()
    }

    /// Go menu: Finder's standard places (Desktop, Documents, …).
    @objc public func goToStandardFolder(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let manager = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let url: URL?
        switch key {
        case "desktop": url = manager.urls(for: .desktopDirectory, in: .userDomainMask).first
        case "documents": url = manager.urls(for: .documentDirectory, in: .userDomainMask).first
        case "downloads": url = manager.urls(for: .downloadsDirectory, in: .userDomainMask).first
        case "applications": url = URL(fileURLWithPath: "/Applications", isDirectory: true)
        case "utilities":
            let system = URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
            url = manager.fileExists(atPath: system.path) ? system : URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true)
        case "icloud": url = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        default: url = nil
        }
        guard let url, manager.fileExists(atPath: url.path) else { NSSound.beep(); return }
        if activePane.model.isSearchResults || activePane.model.isRemote || activePane.model.isArchive {
            activeTabs.newTab(at: url)
        } else {
            activePane.model.navigate(to: url)
        }
    }

    @objc public func moveItemsHere(_ sender: Any?) { activePane.pasteMoving(sender) }

    @objc public func makeAlias(_ sender: Any?) { activePane.makeAliasesOfSelection() }

    @objc public func newFolderWithSelection(_ sender: Any?) { activePane.newFolderWithSelection() }

    /// ⇧⌘⌫: empties the user's Trash after asking, as Finder does.
    @objc public func emptyTrash(_ sender: Any?) {
        let manager = FileManager.default
        guard let trash = manager.urls(for: .trashDirectory, in: .userDomainMask).first else { return }
        let items = (try? manager.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? []
        guard !items.isEmpty else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Are you sure you want to permanently erase the items in the Trash?", comment: "Empty Trash alert title")
        alert.informativeText = NSLocalizedString("You can't undo this action.", comment: "Empty Trash alert text")
        alert.addButton(withTitle: NSLocalizedString("Empty Trash", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // A full Trash can take a while: delete off the main thread.
        Task { [weak self] in
            let failed = await Task.detached(priority: .userInitiated) { () -> Error? in
                var failed: Error?
                for item in items {
                    do { try FileManager.default.removeItem(at: item) } catch { failed = failed ?? error }
                }
                return failed
            }.value
            if let failed { NSAlert(error: failed).runModal() }
            self?.allPanes.forEach { $0.model.reload() }
        }
    }

    /// Ejects a volume. Panes showing something on it move to the home
    /// folder first, so they don't keep it busy.
    func eject(_ volume: URL) {
        let root = volume.standardizedFileURL.path
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        for pane in allPanes {
            let path = pane.model.directory.standardizedFileURL.path
            if path == root || path.hasPrefix(root + "/") {
                pane.model.navigate(to: home)
            }
        }
        let name = FileManager.default.displayName(atPath: volume.path)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            Task.detached {
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                } catch {
                    await MainActor.run {
                        let alert = NSAlert(error: error)
                        alert.messageText = String(format: NSLocalizedString("“%@” could not be ejected", comment: "Alert title; volume name"), name)
                        alert.informativeText = NSLocalizedString("A program may still be using a file on it. Close it and try again.", comment: "Eject failure text")
                        if let window = self?.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
                    }
                }
            }
        }
    }

    /// A drive or network share disappeared: close its tabs on both sides.
    @objc private func volumeDidUnmount(_ notification: Notification) {
        guard let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
        leftTabs.closeTabs(onVolume: volume)
        rightTabs.closeTabs(onVolume: volume)
    }

    @objc public func goUp(_ sender: Any?) {
        guard !activePane.model.isSearchResults else { return }
        activePane.model.goUp()
    }

    @objc public func goHome(_ sender: Any?) {
        guard !activePane.model.isSearchResults else { return }
        if activePane.model.isArchive {
            NSSound.beep()
            return
        }
        if activePane.model.isRemote {
            var components = URLComponents(
                url: activePane.model.directory,
                resolvingAgainstBaseURL: false
            )
            components?.percentEncodedPath = "/"
            if let url = components?.url {
                activePane.model.navigate(to: url)
            }
            return
        }
        if activePane.model.isArchive,
           let provider = activePane.model.fileProvider as? ArchiveFileProvider {
            activePane.model.navigate(to: provider.root)
            return
        }
        activePane.model.navigate(to: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
    }
    @objc public func refresh(_ sender: Any?) { activePane.model.reload() }
    @objc public func openSelection(_ sender: Any?) { activePane.openSelection() }

    @objc public func compressSelection(_ sender: Any?) { activePane.compressSelection() }

    @objc public func batchRenameSelection(_ sender: Any?) { activePane.performBatchRename() }

    /// One switch for both sides and every tab.
    @objc public func toggleHiddenFiles(_ sender: Any?) {
        setShowHiddenEverywhere(!activePane.model.settings.showHidden)
    }

    private func setShowHiddenEverywhere(_ value: Bool) {
        BrowserModel.globalShowHidden = value
        allPanes.forEach { $0.model.settings.showHidden = value }
        if let item = window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "hidden" }) {
            styleHiddenFilesItem(item)
        }
    }

    /// Open eye while hidden files are shown, crossed-out eye while they're hidden.
    private func styleHiddenFilesItem(_ item: NSToolbarItem) {
        let showing = activePane.model.settings.showHidden
        item.image = NSImage(systemSymbolName: showing ? "eye" : "eye.slash", accessibilityDescription: item.label)
        item.toolTip = showing
            ? NSLocalizedString("Hidden files are shown. Click to hide them in both panes.", comment: "Toolbar item tooltip")
            : NSLocalizedString("Hidden files are hidden. Click to show them in both panes.", comment: "Toolbar item tooltip")
    }

    /// Where the divider was before the right pane was hidden.
    private var ratioBeforeSinglePane: Double = 0.5

    @objc public func toggleSinglePane(_ sender: Any?) {
        if !isSinglePane { ratioBeforeSinglePane = splitRatio() }
        isSinglePane.toggle()
        panesSplit.splitViewItems.last?.isCollapsed = isSinglePane
        if !isSinglePane {
            // Put the divider back where it was.
            let ratio = ratioBeforeSinglePane
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isSinglePane else { return }
                let total = self.panesSplit.splitView.bounds.width
                if total > 0 { self.panesSplit.splitView.setPosition(total * ratio, ofDividerAt: 0) }
            }
        }
        // The right pane keeps its folder and tabs while hidden; work moves
        // to the left one.
        if isSinglePane, activePaneIndex == 1 {
            activatePane(0)
            leftTabs.activePane.activate()
        }
        if let item = window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "singlePane" }) {
            styleSinglePaneItem(item)
        }
    }

    /// One rectangle while one pane is shown, two side by side otherwise.
    private func styleSinglePaneItem(_ item: NSToolbarItem) {
        item.image = NSImage(
            systemSymbolName: isSinglePane ? "rectangle" : "rectangle.split.2x1",
            accessibilityDescription: item.label
        )
        item.toolTip = isSinglePane
            ? NSLocalizedString("One pane is shown. Click to show both panes again (⌘\\).", comment: "Toolbar item tooltip")
            : NSLocalizedString("Two panes are shown. Click to hide the right one (⌘\\); it keeps its folder and tabs.", comment: "Toolbar item tooltip")
    }

    @objc public func swapPanes(_ sender: Any?) {
        let leftURL = leftTabs.activePane.model.directory
        let rightURL = rightTabs.activePane.model.directory
        leftTabs.activePane.model.navigate(to: rightURL)
        rightTabs.activePane.model.navigate(to: leftURL)
    }

    @objc public func toggleSidebar(_ sender: Any?) {
        rootSplit.splitViewItems.first?.isCollapsed.toggle()
    }

    @objc public func newFolder(_ sender: Any?) {
        activePane.performNewFolder()
    }

    @objc public func newFile(_ sender: Any?) {
        activePane.performNewFile()
    }

    @objc public func renameSelection(_ sender: Any?) {
        activePane.performRename()
    }

    @objc public func duplicateSelection(_ sender: Any?) {
        activePane.performDuplicate()
    }

    @objc public func moveToTrash(_ sender: Any?) {
        // ⌘⌫ in a terminal deletes the line there, never files.
        if terminalHasFocus { return }
        activePane.performMoveToTrash()
    }

    @objc public func deleteImmediately(_ sender: Any?) {
        if terminalHasFocus { return }
        activePane.performDeleteImmediately()
    }

    @objc public func shareSelection(_ sender: Any?) {
        activePane.performShare()
    }

    /// ⇧ with the numeric keypad's *: inverts the files, not the folders.
    @objc public func invertFileSelection(_ sender: Any?) {
        activePane.invertSelection(filesOnly: true)
    }

    @objc public func invertSelection(_ sender: Any?) {
        if terminalHasFocus { return }
        activePane.invertSelection()
    }

    @objc public func copyToOtherPane(_ sender: Any?) {
        guard !isSinglePane else { NSSound.beep(); return }
        if activePane.transferRemote(to: otherPane, move: false) { return }
        activePane.transferSelection(to: otherPane.model.directory, kind: .copy)
    }

    @objc public func moveToOtherPane(_ sender: Any?) {
        guard !isSinglePane else { NSSound.beep(); return }
        if activePane.transferRemote(to: otherPane, move: true) { return }
        activePane.transferSelection(to: otherPane.model.directory, kind: .move)
    }

    // MARK: - Clipboard

    // The Edit menu targets this controller directly, so text fields (the
    // path field, search, rename, other windows) would never see ⌘X/⌘C/⌘V.
    // When text is being edited, hand the command to the text view instead.
    var editingTextView: NSTextView? {
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        // A field editor left behind by a field that is gone doesn't count.
        if text.isFieldEditor, (text.delegate as? NSView)?.window == nil { return nil }
        return text
    }

    /// A terminal has the keyboard: the clipboard and the file commands
    /// on the keyboard (⌘Z, ⌘⌫) belong to it, not to the files.
    var terminalHasFocus: Bool {
        TerminalSession.ownsFocus(window?.firstResponder)
    }

    @objc public func cut(_ sender: Any?) {
        if let text = editingTextView { text.cut(sender); return }
        if terminalHasFocus { NSSound.beep(); return }
        activePane.cut(sender)
    }

    @objc public func copy(_ sender: Any?) {
        if let text = editingTextView { text.copy(sender); return }
        if TerminalSession.copy(from: window?.firstResponder, sender: sender) { return }
        activePane.copy(sender)
    }

    @objc public func paste(_ sender: Any?) {
        if let text = editingTextView { text.paste(sender); return }
        if TerminalSession.paste(into: window?.firstResponder, sender: sender) { return }
        activePane.paste(sender)
    }

    @objc public func revealInFinder(_ sender: Any?) {
        activePane.performRevealInFinder()
    }

    @objc public func openInTerminal(_ sender: Any?) {
        activePane.performOpenInTerminal()
    }

    @objc public func runInTerminal(_ sender: Any?) {
        activePane.performRunInTerminal()
    }

    @objc public func downloadCloudItems(_ sender: Any?) {
        activePane.performDownloadCloud()
    }

    @objc public func removeCloudDownloads(_ sender: Any?) {
        activePane.performRemoveCloudDownload()
    }

    @objc public func setViewMode(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let raw = item.representedObject as? String,
              let mode = ViewSettings.Mode(rawValue: raw) else { return }
        activePane.model.settings.mode = mode
    }

    @objc public func sortBy(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let raw = item.representedObject as? String,
              let key = SortKey(rawValue: raw) else { return }
        activePane.model.applySort(key, ascending: true)
    }

    @objc public func groupBy(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let raw = item.representedObject as? String,
              let key = GroupKey(rawValue: raw) else { return }
        activePane.model.settings.group = key
    }

    // MARK: - Tabs

    @objc public func newTab(_ sender: Any?) {
        activeTabs.newTab()
    }

    @objc public func closeTab(_ sender: Any?) {
        if activeTabs.panes.count > 1 {
            activeTabs.closeActiveTab()
        } else {
            window?.performClose(sender)
        }
    }

    @objc public func showNextTab(_ sender: Any?) {
        activeTabs.selectNextTab()
    }

    @objc public func showPreviousTab(_ sender: Any?) {
        activeTabs.selectPreviousTab()
    }

    @objc public func showActivities(_ sender: Any?) {
        // M2: activity window.
    }
}

// MARK: - Toolbar

extension MainWindowController: NSToolbarDelegate {
    private static let identifiers: [NSToolbarItem.Identifier] = [
        .init("undo"), .init("redo"), .flexibleSpace,
        .init("singlePane"), .init("newFolder"), .init("trash"), .init("hidden")
    ]

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.identifiers
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.identifiers
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if identifier == .flexibleSpace || identifier == .space {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        switch identifier.rawValue {
        case "undo":
            item.label = NSLocalizedString("Undo", comment: "Edit menu item")
            item.paletteLabel = item.label
            item.toolTip = item.label
            item.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: item.label)
            item.action = #selector(undo(_:))
        case "redo":
            item.label = NSLocalizedString("Redo", comment: "Edit menu item")
            item.paletteLabel = item.label
            item.toolTip = item.label
            item.image = NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: item.label)
            item.action = #selector(redo(_:))
        case "singlePane":
            item.label = NSLocalizedString("Single Pane", comment: "Toolbar item label")
            item.paletteLabel = item.label
            item.action = #selector(toggleSinglePane(_:))
            styleSinglePaneItem(item)
        case "newFolder":
            item.label = NSLocalizedString("New Folder", comment: "Toolbar item label")
            item.paletteLabel = item.label
            item.toolTip = NSLocalizedString("Create a new folder", comment: "Toolbar item tooltip")
            item.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: item.label)
            item.action = #selector(newFolder(_:))
        case "trash":
            item.label = NSLocalizedString("Move to Trash", comment: "Toolbar item label")
            item.paletteLabel = item.label
            item.toolTip = NSLocalizedString("Move the selected items to the Trash", comment: "Toolbar item tooltip")
            item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: item.label)
            item.action = #selector(moveToTrash(_:))
        case "hidden":
            item.label = NSLocalizedString("Hidden Files", comment: "Toolbar item label")
            item.paletteLabel = item.label
            item.action = #selector(toggleHiddenFiles(_:))
            styleHiddenFilesItem(item)
        default:
            return nil
        }
        item.target = self
        return item
    }
}


// MARK: - Open With menu

extension MainWindowController: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.identifier?.rawValue == "servers" {
            populateServers(menu)
            return
        }
        if menu.identifier?.rawValue == "recentFolders" {
            populateRecentFolders(menu)
            return
        }
        if menu.identifier?.rawValue == "workspaces" {
            populateWorkspaces(menu)
            return
        }
        guard let file = activePane.selectedItems.first?.url else {
            let empty = menu.addItem(withTitle: NSLocalizedString("No Selection", comment: "Open With menu placeholder"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            return
        }

        let applications = OpenWithMenu.applications(for: file)
        if applications.isEmpty {
            let empty = menu.addItem(withTitle: NSLocalizedString("No Applications", comment: "Open With menu placeholder"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
        }
        for application in applications {
            let item = NSMenuItem(
                title: OpenWithMenu.displayName(for: application),
                action: #selector(openSelectionWith(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = application
            item.image = NSWorkspace.shared.icon(forFile: application.path)
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let other = NSMenuItem(
            title: NSLocalizedString("Other…", comment: "Open With menu item"),
            action: #selector(chooseOpenWithApplication(_:)),
            keyEquivalent: ""
        )
        other.target = self
        menu.addItem(other)
    }

    private func populateServers(_ menu: NSMenu) {
        let bookmarks = bookmarkStore.load()
        if bookmarks.isEmpty {
            let empty = menu.addItem(withTitle: NSLocalizedString("No Saved Servers", comment: "Servers menu placeholder"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            return
        }
        for bookmark in bookmarks {
            let item = NSMenuItem(
                title: bookmark.name,
                action: #selector(connectBookmark(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = bookmark.id.uuidString
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let forget = NSMenuItem(
            title: NSLocalizedString("Forget Saved Servers…", comment: "Servers menu item"),
            action: #selector(forgetBookmarks(_:)),
            keyEquivalent: ""
        )
        forget.target = self
        menu.addItem(forget)
    }

    @objc private func openSelectionWith(_ sender: Any?) {
        guard let application = (sender as? NSMenuItem)?.representedObject as? URL,
              let file = activePane.selectedItems.first?.url else { return }
        OpenWithMenu.open(file, with: application)
    }

    @objc private func chooseOpenWithApplication(_ sender: Any?) {
        guard let file = activePane.selectedItems.first?.url else { return }
        let panel = NSOpenPanel()
        panel.message = String(format: NSLocalizedString("Choose an application to open “%@”.", comment: "Open With panel message; %@ is the file name"), file.lastPathComponent)
        panel.prompt = NSLocalizedString("Open", comment: "Open panel button")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let application = panel.url else { return }
            OpenWithMenu.open(file, with: application)
        }
    }
}


// MARK: - Closing the window

extension MainWindowController: NSWindowDelegate {
    /// Closing the window quits Gubu, so it gets the same question as ⌘Q
    /// while copies or moves are running.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmUnsavedComparisons() && QuitGuard.mayQuitNow()
    }
}
