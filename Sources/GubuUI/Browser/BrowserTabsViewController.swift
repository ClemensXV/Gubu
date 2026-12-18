import AppKit
import GubuCore

/// A pane that can hold several tabs.
///
/// Each tab is a full `BrowserPaneViewController` with its own model, history
/// and per-folder settings. Only the active pane is embedded in the container;
/// the others stay alive so their FSEvents watchers keep the listings warm.
@MainActor
public final class BrowserTabsViewController: NSViewController {
    /// Notification observers; they go away with this object.
    private let observers = ObserverBag()
    public var onActivate: (() -> Void)?
    /// A tab was opened or closed (servers in the sidebar show whether they
    /// are connected).
    public var onTabsChanged: (() -> Void)?
    /// Forwarded from every pane in this tab container.
    public var onOperation: ((FileOperationRecord) -> Void)?

    private let provider: FileProvider
    private let settingsStore: ViewSettingsStore?
    private let tabBar = PaneTabBarView()
    private let container = NSView()
    private let split = NSSplitView()
    fileprivate let preview = TextPreviewView(compact: true)
    fileprivate var previewHeight: CGFloat = 260
    private weak var openInWindowButton: NSButton?
    /// Below the pane: the preview and any terminals, with a row of tabs
    /// (Preview, Terminal…) while there is a terminal.
    fileprivate let bottomArea = BottomAreaView()
    private let bottomBar = PaneTabBarView()
    private let bottomContent = BottomContentView()
    public private(set) var terminals: [TerminalSession] = []
    /// The terminal shown in the bottom area; nil shows the preview.
    private var selectedTerminal: TerminalSession?
    /// A terminal tab from the other side's bottom area was dropped here:
    /// bar, index in that bar, position in this bar.
    public var onDropTerminal: ((String, Int, Int) -> Void)?
    public var bottomBarIdentifier: String { bottomBar.barIdentifier }
    /// The bottom area is open: Preview, always the first tab, and the
    /// terminals to its right. Terminals keep running while it is closed.
    public var isBottomAreaVisible: Bool { isPreviewVisible }
    /// Asks the window to open the previewed file in a viewer window.
    public var onOpenPreviewInWindow: ((URL) -> Void)?
    /// While comparing: open the comparison window, end the comparison on
    /// both sides, follow scrolling, compare again.
    public var onOpenComparisonInWindow: (() -> Void)?
    public var onExitComparison: (() -> Void)?
    public var onComparisonScroll: ((NSPoint) -> Void)?
    public var onReloadComparison: (() -> Void)?
    /// While comparing: copy block n to the other side; save this side.
    public var onSendHunk: ((Int) -> Void)?
    public var onSaveComparison: (() -> Void)?
    public private(set) var isPreviewVisible = false
    /// Called when the preview divider moves or the preview opens or closes.
    public var onPreviewLayoutChanged: (() -> Void)?
    public var onJunctionHover: ((Bool) -> Void)?
    public var onJunctionDrag: ((CGFloat) -> Void)?
    private var junction: PreviewJunctionHandle?
    private let dividerHighlight = NSView()
    /// UserDefaults key prefix for this side's preview state (open, height).
    public var previewStorageKey: String? {
        didSet { restorePreviewState() }
    }
    public private(set) var panes: [BrowserPaneViewController] = []
    public private(set) var activeIndex = 0
    /// Last real folder shown in this container; new tabs use it while a
    /// search-results tab is active.
    private var lastBrowserDirectory = URL(fileURLWithPath: NSHomeDirectory())
    private var currentTheme = Theme.gubu
    private var currentListTextSize = ListTextSize.standard

    public init(
        provider: FileProvider,
        settingsStore: ViewSettingsStore?,
        initialTabs: [PaneState],
        activeTab: Int
    ) {
        self.provider = provider
        self.settingsStore = settingsStore
        super.init(nibName: nil, bundle: nil)

        panes = makePanes(for: initialTabs)
        activeIndex = min(max(activeTab, 0), panes.count - 1)
        if let first = panes.first(where: { !$0.model.isSearchResults }) {
            lastBrowserDirectory = first.model.directory
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(browserModelDidChange(_:)),
            name: .gubuBrowserModelDidChange,
            object: nil
        )

        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabBar.onSelect = { [weak self] index in self?.selectTab(index) }
        tabBar.onClose = { [weak self] index in self?.closeTab(index) }
        tabBar.onNew = { [weak self] in self?.newTab() }
        tabBar.onDropTabCopying = { [weak self] bar, index, target, copying in
            guard let self else { return }
            if copying, bar == self.tabBarIdentifier {
                // Option-drag within this side duplicates the tab.
                guard let model = self.copyOfTab(index) else { return }
                self.attachTab(model, at: target)
            } else {
                self.onDropTab?(bar, index, target, copying)
            }
        }
        tabBar.onMoveTab = { [weak self] from, to in self?.moveTab(from: from, to: to) }
        observers.add(NotificationCenter.default.addObserver(forName: .gubuShowTreemap, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?["url"] as? URL
            let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let url, self.panes.contains(where: { ObjectIdentifier($0) == sender }) else { return }
                if self.preview.comparison != nil { self.preview.onExitComparison?() }
                // Unsaved copied blocks, and the user kept the comparison.
                guard self.preview.comparison == nil else { return }
                if !self.isPreviewVisible { self.setPreviewVisible(true) }
                if self.preview.url != url { self.preview.show(url) }
                self.preview.startTreemap()
            }
        })
        // Files dropped on a tab go into that tab's folder, as Finder's tabs do.
        tabBar.onFileDragOperation = { [weak self] info, index in
            guard let self, self.panes.indices.contains(index), self.panes[index].acceptsFileDrops else { return [] }
            return self.activePane.dropOperation(for: info, into: self.panes[index].model.directory)
        }
        tabBar.onFileDrop = { [weak self] info, index in
            guard let self, self.panes.indices.contains(index), self.panes[index].acceptsFileDrops else { return false }
            return self.activePane.acceptDrop(info, into: self.panes[index].model.directory)
        }
        tabBar.onOpenAsTabs = { [weak self] urls in
            guard let self else { return }
            for url in urls {
                let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                self.newTab(at: isFolder ? url : url.deletingLastPathComponent())
                if !isFolder { self.activePane.reveal(url) }
            }
        }
        tabBar.onTabMenu = { [weak self] index in self?.tabMenu(for: index) }
        observers.add(NotificationCenter.default.addObserver(forName: .gubuFileDragChanged, object: nil, queue: .main) { [weak self] note in
            let active = note.userInfo?["active"] as? Bool == true
            MainActor.assumeIsolated { self?.tabBar.setPaneDragActive(active) }
        })
        root.addSubview(tabBar)

        // The pane on top, and below it an optional preview of the selected file.
        split.isVertical = false
        split.delegate = self
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        // Classic frame-based subviews: with arranged subviews the pane's own
        // constraints override the divider position and squash the preview.
        container.translatesAutoresizingMaskIntoConstraints = true
        bottomArea.translatesAutoresizingMaskIntoConstraints = true
        split.addSubview(container)
        split.addSubview(bottomArea)
        bottomArea.isHidden = true
        setUpBottomArea()
        preview.onExitComparison = { [weak self] in self?.onExitComparison?() }
        preview.onTreemapFolder = { [weak self] url in
            // Zooming the map selects that folder in this side's pane.
            self?.activePane.reveal(url)
        }
        preview.onRevealItem = { [weak self] click in
            guard let self else { return }
            NotificationCenter.default.post(
                name: .gubuRevealInOtherPane, object: self.activePane,
                userInfo: [
                    "url": click.url, "openFolder": click.isFolder,
                    "mapRoot": click.mapRoot, "newTab": click.newTab
                ]
            )
        }
        preview.onComparisonScroll = { [weak self] offset in self?.onComparisonScroll?(offset) }
        preview.onReloadComparison = { [weak self] in self?.onReloadComparison?() }
        preview.onSendHunk = { [weak self] hunk in self?.onSendHunk?(hunk) }
        preview.onSaveComparison = { [weak self] in self?.onSaveComparison?() }
        let windowButton = preview.makeHeaderButton(
            symbol: "macwindow",
            label: NSLocalizedString("Open in Window", comment: "Preview area button"),
            tip: NSLocalizedString("Open this file in its own viewer window", comment: "Preview area tooltip"),
            target: self,
            action: #selector(openPreviewInWindow(_:))
        )
        // Only while a file is shown (or a comparison): not for folders or
        // files the preview can't show.
        windowButton.isHidden = true
        openInWindowButton = windowButton
        preview.onShowsContentChange = { [weak self] _ in self?.updateOpenInWindowButton() }
        preview.addHeaderButton(windowButton)
        root.addSubview(split)

        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: root.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            split.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        view = root
        showActivePane()
    }

    // MARK: - Public API

    public var activePane: BrowserPaneViewController {
        panes[min(activeIndex, panes.count - 1)]
    }

    public var activeModel: BrowserModel {
        activePane.model
    }

    public func tabStates() -> [PaneState] {
        // Search results and remote sessions are session-only; a relaunch
        // restores real local folders.
        panes.filter { !$0.model.isSearchResults && !$0.model.isRemote && !$0.model.isArchive }.map { pane in
            PaneState(
                path: pane.model.directory.path,
                backHistory: pane.model.backStack.map(\.path),
                forwardHistory: pane.model.forwardStack.map(\.path),
                settings: pane.model.settings
            )
        }
    }

    /// The saved tabs and which of them is active, counted among the saved
    /// ones (search, server and archive tabs are left out).
    public func savedTabs() -> (tabs: [PaneState], active: Int) {
        let kept = panes.indices.filter { index in
            let model = panes[index].model
            return !model.isSearchResults && !model.isRemote && !model.isArchive
        }
        let active = kept.firstIndex(of: activeIndex) ?? kept.lastIndex(where: { $0 < activeIndex }) ?? 0
        return (tabStates(), active)
    }

    /// Panes for saved tabs. A folder that is gone (an ejected drive, a
    /// deleted folder) opens its nearest existing parent instead.
    private func makePanes(for states: [PaneState]) -> [BrowserPaneViewController] {
        let states = states.isEmpty ? [PaneState(path: NSHomeDirectory())] : states
        return states.map { state in
            let model = BrowserModel(
                provider: provider,
                directory: URL(fileURLWithPath: FolderFallback.existingFolder(for: state.path), isDirectory: true),
                settings: state.settings,
                settingsStore: settingsStore
            )
            return makePane(model: model)
        }
    }

    /// Replaces every tab on this side, as when opening a workspace.
    public func replaceTabs(with states: [PaneState], activeTab: Int) {
        for pane in panes {
            pane.view.removeFromSuperview()
            pane.removeFromParent()
        }
        panes = makePanes(for: states)
        activeIndex = min(max(activeTab, 0), panes.count - 1)
        showActivePane()
    }

    public func newTab(at url: URL? = nil) {
        let useFallback = activeModel.isSearchResults || activeModel.isRemote || activeModel.isArchive
        let directory = url ?? (useFallback ? lastBrowserDirectory : activeModel.directory)
        let model = BrowserModel(
            provider: provider,
            directory: directory,
            settings: activeModel.settings,
            settingsStore: settingsStore
        )
        panes.append(makePane(model: model))
        activeIndex = panes.count - 1
        showActivePane()
    }

    /// Opens a tab that lists a finished search's results.
    public func newSearchResultsTab(items: [FileItem]) {
        guard !items.isEmpty else { return }

        var settings = activeModel.settings
        settings.mode = .list
        settings.group = .none
        let directory = URL(string: "gubu-search:///")!.appendingPathComponent(
            String(format: NSLocalizedString("Search Results (%ld)", comment: "Location name of a search results tab; %ld is the result count"), items.count)
        )
        let model = BrowserModel(
            provider: SearchResultsProvider(items: items),
            directory: directory,
            settings: settings,
            settingsStore: nil
        )
        panes.append(makePane(model: model))
        activeIndex = panes.count - 1
        showActivePane()
    }

    /// Where a Recents tab points; its last part is the tab's title.
    public static var recentsLocation: URL {
        let title = BrowserModel.recentsName
        // The literal always parses; the fallback only keeps this free of `!`.
        return URL(string: "gubu-search:///").map { $0.appendingPathComponent(title) } ?? URL(fileURLWithPath: "/" + title)
    }

    /// Lists the files used last as a results tab, newest first. A Recents
    /// tab already open on this side is replaced and shown, so each click
    /// on Recents shows the list as it is now. An empty list stays a tab.
    public func showRecents(items: [FileItem]) {
        var settings = activeModel.settings
        settings.mode = .list
        settings.group = .none
        // FileItem has no last-opened date; the newest change comes closest.
        settings.sort = SortDescriptor(key: .modified, ascending: false, foldersFirst: false)
        let location = Self.recentsLocation
        let model = BrowserModel(
            provider: SearchResultsProvider(items: items),
            directory: location,
            settings: settings,
            settingsStore: nil
        )
        let pane = makePane(model: model)
        if let index = panes.firstIndex(where: { $0.model.directory == location }) {
            let old = panes[index]
            old.view.removeFromSuperview()
            old.removeFromParent()
            panes[index] = pane
            activeIndex = index
        } else {
            panes.append(pane)
            activeIndex = panes.count - 1
        }
        showActivePane()
    }

    /// Opens a session tab backed by a remote provider.
    public func newRemoteTab(provider: FileProvider, directory: URL) {
        var settings = activeModel.settings
        settings.mode = .list
        settings.group = .none
        let model = BrowserModel(
            provider: provider,
            directory: directory,
            settings: settings,
            settingsStore: nil
        )
        panes.append(makePane(model: model))
        activeIndex = panes.count - 1
        showActivePane()
        onTabsChanged?()
    }

    /// Opens an archive in a read-only tab.
    public func newArchiveTab(provider: ArchiveFileProvider, directory: URL) {
        var settings = activeModel.settings
        settings.mode = .list
        settings.group = .none
        let model = BrowserModel(
            provider: provider,
            directory: directory,
            settings: settings,
            settingsStore: nil
        )
        panes.append(makePane(model: model))
        activeIndex = panes.count - 1
        showActivePane()
    }

    public func applyTheme(_ theme: Theme) {
        currentTheme = theme
        panes.forEach { $0.applyTheme(theme) }
        preview.applyBackground(theme.previewBackgroundColor)
        bottomBar.refreshAccent()
        tabBar.refreshAccent()
        dividerHighlight.layer?.backgroundColor = NSColor.gubuAccent.cgColor
        panes.forEach { $0.setPreviewButtonState(isPreviewVisible) }
    }

    public func applyListTextSize(_ size: Int) {
        currentListTextSize = size
        panes.forEach { $0.applyListTextSize(size) }
    }

    private func makePane(model: BrowserModel) -> BrowserPaneViewController {
        let pane = BrowserPaneViewController(model: model)
        pane.applyTheme(currentTheme)
        pane.applyListTextSize(currentListTextSize)
        pane.onActivate = { [weak self] in self?.onActivate?() }
        pane.onActiveStateChanged = { [weak self] active in
            self?.tabBar.setActive(active)
            self?.bottomBar.setActive(active)
        }
        pane.onOperation = { [weak self] record in self?.onOperation?(record) }
        pane.onOpenSearchResultFolder = { [weak self] url in self?.newTab(at: url) }
        pane.onOpenInNewTab = { [weak self] url in self?.newTab(at: url) }
        pane.setPreviewButtonState(isPreviewVisible)
        pane.onTogglePreview = { [weak self] in self?.togglePreview() }
        pane.onSelectionChanged = { [weak self, weak pane] in
            guard let self, let pane, pane === self.activePane else { return }
            self.updatePreview()
        }
        return pane
    }

    public func closeTab(_ index: Int) {
        guard panes.count > 1, index >= 0, index < panes.count else { return }

        let pane = panes[index]
        let wasActive = index == activeIndex
        pane.view.removeFromSuperview()
        pane.removeFromParent()
        defer { onTabsChanged?() }
        panes.remove(at: index)

        if index < activeIndex {
            activeIndex -= 1
        } else if wasActive {
            activeIndex = min(activeIndex, panes.count - 1)
        }
        activeIndex = min(max(activeIndex, 0), panes.count - 1)
        showActivePane()
    }

    /// A drive went away (ejected, unplugged, network share lost): its tabs
    /// close. When none would be left, the last one goes to the home folder.
    public func closeTabs(onVolume volume: URL) {
        let root = volume.standardizedFileURL.path
        func isOnVolume(_ pane: BrowserPaneViewController) -> Bool {
            guard !pane.model.isRemote, !pane.model.isSearchResults else { return false }
            let path = pane.model.directory.standardizedFileURL.path
            return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
        for index in panes.indices.reversed() where isOnVolume(panes[index]) && panes.count > 1 {
            closeTab(index)
        }
        if panes.count == 1, isOnVolume(panes[0]) {
            panes[0].model.navigate(to: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        }
    }

    // MARK: - Moving tabs between the sides

    /// A tab from the other side was dropped on this side's tab bar.
    /// A tab from the other side was dropped here: (its bar id, its index,
    /// where to insert it, copy instead of move).
    public var onDropTab: ((String, Int, Int, Bool) -> Void)?

    /// A copy of a tab: same folder and view settings, fresh history.
    public func copyOfTab(_ index: Int) -> BrowserModel? {
        guard index >= 0, index < panes.count else { return nil }
        return panes[index].model.duplicate()
    }

    /// Moves a tab within this side; `to` is a gap position before the move.
    public func moveTab(from: Int, to: Int) {
        guard from >= 0, from < panes.count, to >= 0, to <= panes.count else { return }
        let active = panes[activeIndex]
        let pane = panes.remove(at: from)
        let destination = to > from ? to - 1 : to
        panes.insert(pane, at: destination)
        activeIndex = panes.firstIndex { $0 === active } ?? destination
        showActivePane()
    }
    public var tabBarIdentifier: String { tabBar.barIdentifier }

    /// Takes a tab out of this side and returns its browser state (folder,
    /// history, view settings). A side left without tabs gets a Home tab.
    public func detachTab(_ index: Int) -> BrowserModel? {
        guard index >= 0, index < panes.count else { return nil }
        let pane = panes[index]
        let model = pane.model
        pane.view.removeFromSuperview()
        pane.removeFromParent()
        panes.remove(at: index)
        if panes.isEmpty {
            let home = BrowserModel(
                provider: provider,
                directory: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                settings: model.settings,
                settingsStore: settingsStore
            )
            panes.append(makePane(model: home))
            activeIndex = 0
        } else if index < activeIndex || activeIndex >= panes.count {
            activeIndex = max(0, activeIndex - 1)
        }
        showActivePane()
        return model
    }

    /// Adds a tab that came from the other side and shows it.
    public func attachTab(_ model: BrowserModel, at position: Int? = nil) {
        let index = min(max(position ?? panes.count, 0), panes.count)
        panes.insert(makePane(model: model), at: index)
        activeIndex = index
        showActivePane()
    }

    // MARK: - Tab context menu

    /// Asks the window to copy a tab to the other side.
    public var onCopyTabToOtherSide: ((Int) -> Void)?
    /// Asks the window to switch Safety Net on or off for a tab's folder.
    public var onToggleSafetyNet: ((BrowserModel) -> Void)?

    private func tabMenu(for index: Int) -> NSMenu? {
        guard index >= 0, index < panes.count else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        add(NSLocalizedString("Duplicate Tab", comment: "Tab context menu"), #selector(duplicateTabFromMenu(_:)))
        add(NSLocalizedString("Copy Tab to Other Side", comment: "Tab context menu"), #selector(copyTabToOtherSideFromMenu(_:)))
        menu.addItem(.separator())
        add(NSLocalizedString("Close Other Tabs", comment: "Tab context menu"), #selector(closeOtherTabsFromMenu(_:)), enabled: panes.count > 1)
        add(NSLocalizedString("Close Tabs to the Right", comment: "Tab context menu"), #selector(closeTabsToRightFromMenu(_:)), enabled: index < panes.count - 1)
        menu.addItem(.separator())
        let model = panes[index].model
        let local = !model.isRemote && !model.isArchive && !model.isSearchResults
        add(NSLocalizedString("Show in Finder", comment: "Tab context menu"), #selector(showTabInFinderFromMenu(_:)), enabled: local)
        add(NSLocalizedString("Copy Path", comment: "Context menu item"), #selector(copyTabPathFromMenu(_:)), enabled: !model.isSearchResults)
        menu.addItem(.separator())
        add(NSLocalizedString("Safety Net", comment: "Tab context menu: undoable terminal commands for this tab's folder"), #selector(toggleSafetyNetFromMenu(_:)), enabled: local || model.isSafetyNetOn)
        menu.items.last?.state = model.isSafetyNetOn ? .on : .off
        menu.items.last?.toolTip = NSLocalizedString("Keep a snapshot of this folder, subfolders included, before each command typed into a Gubu terminal, so ⌘Z can take the command back", comment: "Tab context menu tooltip")
        return menu
    }

    @objc private func duplicateTabFromMenu(_ sender: NSMenuItem) {
        guard let model = copyOfTab(sender.tag) else { return }
        attachTab(model, at: sender.tag + 1)
    }

    @objc private func copyTabToOtherSideFromMenu(_ sender: NSMenuItem) {
        onCopyTabToOtherSide?(sender.tag)
    }

    @objc private func closeOtherTabsFromMenu(_ sender: NSMenuItem) {
        let keep = sender.tag
        guard keep >= 0, keep < panes.count else { return }
        for index in stride(from: panes.count - 1, through: 0, by: -1) where index != keep {
            closeTab(index)
        }
    }

    @objc private func closeTabsToRightFromMenu(_ sender: NSMenuItem) {
        let keep = sender.tag
        guard keep >= 0 else { return }
        for index in stride(from: panes.count - 1, to: keep, by: -1) {
            closeTab(index)
        }
    }

    @objc private func copyTabPathFromMenu(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < panes.count else { return }
        let model = panes[sender.tag].model
        // Remote tabs copy their server URL, local tabs the folder path.
        let text = model.isRemote ? model.directory.absoluteString : model.directory.path
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc private func toggleSafetyNetFromMenu(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < panes.count else { return }
        onToggleSafetyNet?(panes[sender.tag].model)
    }

    @objc private func showTabInFinderFromMenu(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < panes.count else { return }
        NSWorkspace.shared.open(panes[sender.tag].model.directory)
    }

    public func closeActiveTab() {
        closeTab(activeIndex)
    }

    public func selectTab(_ index: Int) {
        guard index >= 0, index < panes.count else { return }
        // Clicking the tab that is already shown still makes this side the
        // active pane, e.g. when it has only one tab.
        guard index != activeIndex else {
            activePane.activate()
            return
        }
        activeIndex = index
        showActivePane()
    }

    public func selectNextTab() {
        guard panes.count > 1 else { return }
        selectTab((activeIndex + 1) % panes.count)
    }

    public func selectPreviousTab() {
        guard panes.count > 1 else { return }
        selectTab((activeIndex - 1 + panes.count) % panes.count)
    }

    // MARK: - Preview area

    public func setPreviewVisible(_ visible: Bool) {
        guard visible != isPreviewVisible, isViewLoaded else { return }
        let wasVisible = isBottomAreaVisible
        isPreviewVisible = visible
        panes.forEach { $0.setPreviewButtonState(visible) }
        refreshBottomArea(wasVisible: wasVisible)
        savePreviewState()
        if visible { updatePreview(force: true) }
        if visible, let terminal = selectedTerminal { view.window?.makeFirstResponder(terminal.view) }
    }

    /// Opens the bottom area with the Preview tab in front.
    public func showPreviewTab() {
        setPreviewVisible(true)
        guard selectedTerminal != nil else { return }
        selectedTerminal = nil
        refreshBottomArea(wasVisible: true)
        updatePreview(force: true)
    }

    private func setUpBottomArea() {
        // Frames, not constraints, as for the split view's other subviews:
        // the views inside must not push the divider around.
        bottomArea.bar = bottomBar
        bottomArea.content = bottomContent
        bottomArea.addSubview(bottomBar)
        bottomArea.addSubview(bottomContent)
        for view in [bottomBar, bottomContent, preview] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
        }
        bottomContent.addSubview(preview)
        preview.isHidden = true
        bottomBar.isHidden = true
        bottomBar.alwaysShowsCloseButtons = true
        bottomBar.usesUnderlinedTabs = true
        bottomBar.firstTabIsPinned = true
        bottomBar.acceptsFileDrops = false
        bottomBar.tabHint = NSLocalizedString("Drag a terminal to the other side's bottom area to move it there", comment: "Bottom area tab tooltip")
        bottomBar.setNewButtonToolTip(NSLocalizedString("Add a terminal", comment: "Bottom area + tooltip"))
        bottomBar.showNewButtonAsAddTerminal()
        bottomBar.onNew = { [weak self] in self?.addTerminal() }
        bottomBar.onSelect = { [weak self] index in self?.selectBottomTab(index) }
        bottomBar.onClose = { [weak self] index in self?.closeBottomTab(index) }
        bottomBar.onMoveTab = { [weak self] from, to in self?.moveBottomTab(from: from, to: to) }
        bottomBar.onDropTabCopying = { [weak self] bar, index, target, _ in
            guard let self, bar != self.bottomBar.barIdentifier else { return }
            self.onDropTerminal?(bar, index, target)
        }
    }

    /// Shows what the bottom area holds: the preview and terminal tabs, the
    /// selected one in front, and the area itself while it holds anything.
    private func refreshBottomArea(wasVisible: Bool) {
        guard isViewLoaded else { return }
        defer { onPreviewLayoutChanged?() }
        if let selected = selectedTerminal, !terminals.contains(where: { $0 === selected }) { selectedTerminal = nil }
        let visible = isBottomAreaVisible
        if !visible, wasVisible, bottomArea.frame.height >= 80 { previewHeight = bottomArea.frame.height }
        bottomArea.isHidden = !visible
        bottomBar.isHidden = false
        bottomArea.needsLayout = true
        preview.isHidden = selectedTerminal != nil
        // The preview's controls belong to the preview: not while a
        // terminal is in front.
        bottomBar.firstTabAccessory = selectedTerminal == nil ? preview.tabButtons : nil
        for terminal in terminals { terminal.view.isHidden = terminal !== selectedTerminal }
        let titles = [NSLocalizedString("Preview", comment: "Bottom area tab")] + terminals.map(\.title)
        let offset = 1
        let selectedIndex = selectedTerminal.flatMap { selected in terminals.firstIndex { $0 === selected } }
        bottomBar.update(titles: titles, activeIndex: selectedIndex.map { $0 + offset } ?? 0)
        bottomBar.setActive(activePane.isActivePane)
        guard visible != wasVisible else { return }
        split.adjustSubviews()
        if visible {
            placeDivider()
            // The split view lays out again after unhiding; place once more then.
            DispatchQueue.main.async { [weak self] in self?.placeDivider() }
        }
    }

    // MARK: - Terminals

    /// A new terminal in the active tab's folder, as a tab in the bottom area.
    public func addTerminal() {
        _ = view
        let model = activeModel
        let local = !model.isRemote && !model.isArchive && !model.isSearchResults
        attachTerminal(TerminalSession(directory: local ? model.directory : lastBrowserDirectory))
    }

    /// Adds a terminal (new, or moved from the other side) at a position of
    /// the bottom tab row, selects it and gives it the keyboard.
    public func attachTerminal(_ session: TerminalSession, at barPosition: Int? = nil) {
        _ = view
        let wasVisible = isBottomAreaVisible
        session.view.translatesAutoresizingMaskIntoConstraints = true
        bottomContent.addSubview(session.view)
        bottomContent.needsLayout = true
        session.onExit = { [weak self] session in self?.removeTerminal(session, terminate: false) }
        session.onTitleChange = { [weak self] _ in
            guard let self else { return }
            self.refreshBottomArea(wasVisible: self.isBottomAreaVisible)
        }
        let offset = 1
        let index = barPosition.map { min(max($0 - offset, 0), terminals.count) } ?? terminals.count
        terminals.insert(session, at: index)
        selectedTerminal = session
        if isPreviewVisible {
            refreshBottomArea(wasVisible: wasVisible)
        } else {
            setPreviewVisible(true)
        }
        onActivate?()
        DispatchQueue.main.async { [weak self, weak session] in
            guard let session else { return }
            self?.view.window?.makeFirstResponder(session.view)
        }
    }

    /// Takes the terminal at a position of the bottom tab row out of this
    /// side, still running, to move it to the other side.
    public func detachTerminal(atBarIndex index: Int) -> TerminalSession? {
        let offset = 1
        guard index >= offset, terminals.indices.contains(index - offset) else { return nil }
        let session = terminals[index - offset]
        removeTerminal(session, terminate: false)
        return session
    }

    private func removeTerminal(_ session: TerminalSession, terminate: Bool) {
        guard let index = terminals.firstIndex(where: { $0 === session }) else { return }
        let wasVisible = isBottomAreaVisible
        if terminate { session.terminate() }
        session.onExit = nil
        session.onTitleChange = nil
        session.view.removeFromSuperview()
        terminals.remove(at: index)
        if selectedTerminal === session {
            // The tab to its left takes its place: a terminal or the preview.
            selectedTerminal = index > 0 ? terminals[index - 1] : nil
        }
        refreshBottomArea(wasVisible: wasVisible)
        if selectedTerminal == nil { updatePreview(force: true) }
    }

    private func selectBottomTab(_ index: Int) {
        let offset = 1
        if index == 0 {
            selectedTerminal = nil
            refreshBottomArea(wasVisible: isBottomAreaVisible)
            updatePreview(force: true)
            return
        }
        guard terminals.indices.contains(index - offset) else { return }
        let session = terminals[index - offset]
        selectedTerminal = session
        refreshBottomArea(wasVisible: isBottomAreaVisible)
        view.window?.makeFirstResponder(session.view)
    }

    private func closeBottomTab(_ index: Int) {
        let offset = 1
        guard terminals.indices.contains(index - offset) else { return }
        removeTerminal(terminals[index - offset], terminate: true)
    }

    /// Reorders terminals; the preview stays first.
    private func moveBottomTab(from: Int, to: Int) {
        let offset = 1
        guard from >= offset, terminals.indices.contains(from - offset) else { return }
        let session = terminals.remove(at: from - offset)
        var destination = (to > from ? to - 1 : to) - offset
        destination = min(max(destination, 0), terminals.count)
        terminals.insert(session, at: destination)
        refreshBottomArea(wasVisible: isBottomAreaVisible)
    }

    private func placeDivider() {
        guard isBottomAreaVisible else { return }
        split.layoutSubtreeIfNeeded()
        let total = split.bounds.height
        let height = min(max(previewHeight, 120), max(total - 120, 120))
        split.setPosition(total - height - split.dividerThickness, ofDividerAt: 0)
    }

    // MARK: - Linked divider handle

    /// Adds the half-circle handle at the edge that faces the other side.
    public func installJunctionHandle(onTrailingEdge: Bool) {
        _ = view
        let handle = PreviewJunctionHandle(side: onTrailingEdge ? .left : .right)
        handle.isHidden = true
        handle.onHover = { [weak self] inside in self?.onJunctionHover?(inside) }
        handle.onDrag = { [weak self] y in self?.onJunctionDrag?(y) }
        // The symbols of the Preview Area button and the bottom row's +
        // Terminal stay clickable inside the grab zone.
        handle.excludedRects = { [weak self] in
            guard let self else { return [] }
            return [self.activePane.previewSymbolRectInWindow, self.bottomBar.newButtonSymbolRectInWindow].compactMap { $0 }
        }
        dividerHighlight.wantsLayer = true
        dividerHighlight.layer?.backgroundColor = NSColor.gubuAccent.cgColor
        dividerHighlight.isHidden = true
        view.addSubview(dividerHighlight)
        view.addSubview(handle)
        junction = handle
        layoutJunction()
    }

    /// Divider rectangle in this controller's view, or nil without a preview.
    private var dividerRectInView: NSRect? {
        guard isBottomAreaVisible, !bottomArea.isHidden else { return nil }
        let rect = NSRect(x: 0, y: container.frame.maxY, width: split.bounds.width, height: split.dividerThickness)
        return view.convert(rect, from: split)
    }

    public func setJunctionVisible(_ visible: Bool) {
        junction?.isHidden = !visible || dividerRectInView == nil
        if junction?.isHidden == true { setDividerHighlighted(false) }
        layoutJunction()
    }

    public func setDividerHighlighted(_ highlighted: Bool) {
        junction?.isHighlighted = highlighted
        dividerHighlight.isHidden = !highlighted || dividerRectInView == nil
        layoutJunction()
    }

    private func layoutJunction() {
        guard let junction, let divider = dividerRectInView else { return }
        let size = PreviewJunctionHandle.hoverSize
        let x = junction.side == .left ? view.bounds.maxX - size.width : view.bounds.minX
        junction.frame = NSRect(x: x, y: divider.midY - size.height / 2, width: size.width, height: size.height)
        dividerHighlight.frame = NSRect(x: divider.minX, y: divider.midY - 1, width: divider.width, height: 2)
    }

    /// Moves the preview divider so it sits at the given window y.
    public func movePreviewDivider(toWindowY y: CGFloat) {
        guard isBottomAreaVisible else { return }
        let point = split.convert(NSPoint(x: 0, y: y), from: nil)
        let minTop: CGFloat = 80
        let maxTop = split.bounds.height - 80 - split.dividerThickness
        let position = min(max(point.y - split.dividerThickness / 2, minTop), max(maxTop, minTop))
        split.setPosition(position, ofDividerAt: 0)
    }

    private func restorePreviewState() {
        guard let key = previewStorageKey else { return }
        let defaults = UserDefaults.standard
        if let height = defaults.object(forKey: key + ".height") as? Double, height >= 80 {
            previewHeight = height
        }
        // Open unless it was closed: a first start shows the previews.
        if defaults.object(forKey: key + ".visible") as? Bool ?? true {
            _ = view
            DispatchQueue.main.async { [weak self] in self?.setPreviewVisible(true) }
        }
    }

    fileprivate func savePreviewState() {
        guard let key = previewStorageKey else { return }
        UserDefaults.standard.set(isPreviewVisible, forKey: key + ".visible")
        UserDefaults.standard.set(Double(previewHeight), forKey: key + ".height")
    }

    // MARK: - Comparison in the preview area

    public var isComparing: Bool { preview.comparison != nil }

    public func showComparison(_ side: TextPreviewView.ComparisonSide, keepScroll: Bool = false) {
        if !keepScroll { showPreviewTab() }
        preview.showComparison(side, keepScroll: keepScroll)
        updateOpenInWindowButton()
    }

    /// The comparison's text in this side's preview has the keyboard.
    public var comparisonHasFocus: Bool { preview.comparisonHasFocus }

    public func endComparison() {
        guard preview.comparison != nil else { return }
        preview.show(previewTarget)
        updateOpenInWindowButton()
    }

    public func syncComparisonScroll(to offset: NSPoint) {
        preview.syncComparisonScroll(to: offset)
    }

    /// What the preview area shows while it is open and in front.
    public var previewedURL: URL? {
        isPreviewVisible && selectedTerminal == nil ? preview.url : nil
    }

    /// A terminal is in front in the bottom area.
    public var showsTerminal: Bool { isPreviewVisible && selectedTerminal != nil }

    public func togglePreview() {
        setPreviewVisible(!isPreviewVisible)
    }

    /// The local file the preview area shows for the active tab's selection.
    private var previewTarget: URL? {
        let pane = activePane
        guard !pane.model.isRemote, !pane.model.isArchive else { return nil }
        let selected = pane.selectedItems
        // One folder: its treemap (scanned on request); otherwise one file.
        if selected.count == 1, selected[0].isDirectory { return selected[0].url }
        let files = selected.filter { !$0.isDirectory }
        return files.count == 1 ? files[0].url : nil
    }

    private func updatePreview(force: Bool = false) {
        // A comparison stays until it is ended with the back button.
        guard isPreviewVisible, selectedTerminal == nil, preview.comparison == nil else { return }
        let target = previewTarget
        guard force || target != preview.url else { return }
        preview.show(target)
    }

    #if DEBUG
    /// Test runs: closes a terminal tab, as its close button does.
    public func testCloseTerminal(_ session: TerminalSession) {
        removeTerminal(session, terminate: true)
    }

    public var testComparisonSaveShown: Bool { preview.testSaveButtonShown }

    /// Test runs: a click on the arrow of block `hunk` in this side's preview.
    public func testPressComparisonArrow(_ hunk: Int) {
        preview.testPressArrow(hunk)
    }

    /// Test runs: the preview's first text color (see TextPreviewView).
    public func testPreviewTextColor() -> String {
        setPreviewVisible(true)
        return preview.testFirstTextColor
    }

    /// Test runs: what a click in the middle of Open in Window, which sits
    /// inside the Preview tab, would land on. "button" is right.
    public func testPreviewTabButtonHit() -> String {
        setPreviewVisible(true)
        view.window?.layoutIfNeeded()
        guard let button = openInWindowButton, !button.isHiddenOrHasHiddenAncestor,
              let content = view.window?.contentView else { return "no button" }
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let hit = (content.superview ?? content).hitTest(center)
        return hit === button ? "button" : String(describing: hit.map { type(of: $0) })
    }

    /// Test runs: what the preview area shows, and whether the keyboard
    /// stayed in the file list.
    public func testPreviewState() -> String {
        setPreviewVisible(true)
        let responder = view.window?.firstResponder as? NSView
        let inList = responder.map { $0.isDescendant(of: activePane.view) } ?? false
        return "file=\(preview.url?.lastPathComponent ?? "-") quickLook=\(preview.showsQuickLook) focusInList=\(inList)"
    }
    #endif

    private func updateOpenInWindowButton() {
        openInWindowButton?.isHidden = !(preview.showsContent || preview.comparison != nil)
    }

    @objc private func openPreviewInWindow(_ sender: Any?) {
        if preview.comparison != nil {
            onOpenComparisonInWindow?()
            return
        }
        guard let url = preview.url else { return }
        onOpenPreviewInWindow?(url)
    }

    // MARK: - Rendering

    private func showActivePane() {
        container.subviews.forEach { $0.removeFromSuperview() }

        let pane = activePane
        panes.forEach { $0.isActivePane = false }
        if !pane.model.isSearchResults {
            lastBrowserDirectory = pane.model.directory
        }
        if pane.parent == nil {
            addChild(pane)
        }
        pane.view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(pane.view)
        NSLayoutConstraint.activate([
            pane.view.topAnchor.constraint(equalTo: container.topAnchor),
            pane.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            pane.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            pane.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        tabBar.update(titles: panes.map { tabTitle(for: $0) }, activeIndex: activeIndex, marked: safetyNetTabs)
        tabBar.setActive(pane.isActivePane)
        bottomBar.setActive(pane.isActivePane)
        pane.activate()
        updatePreview()
        onActivate?()
    }

    private func tabTitle(for pane: BrowserPaneViewController) -> String {
        pane.model.displayName
    }

    /// A tab's label follows its folder, so any navigation in any tab refreshes the strip.
    @objc private func browserModelDidChange(_ notification: Notification) {
        guard let model = notification.object as? BrowserModel,
              panes.contains(where: { $0.model === model }) else { return }
        tabBar.update(titles: panes.map { tabTitle(for: $0) }, activeIndex: activeIndex, marked: safetyNetTabs)
    }

    /// The tabs with Safety Net on, for their mark.
    private var safetyNetTabs: Set<Int> {
        Set(panes.indices.filter { panes[$0].model.isSafetyNetOn })
    }
}

extension BrowserTabsViewController: NSSplitViewDelegate {
    /// Remembers the preview height when the divider is dragged.
    public func splitViewDidResizeSubviews(_ notification: Notification) {
        layoutJunction()
        onPreviewLayoutChanged?()
        guard isBottomAreaVisible, !bottomArea.isHidden, bottomArea.frame.height >= 80 else { return }
        previewHeight = bottomArea.frame.height
        savePreviewState()
    }
}


/// The split view's lower subview: a row of tabs (while there is a terminal)
/// over the preview or a terminal. Laid out by frames.
final class BottomAreaView: NSView {
    weak var bar: NSView?
    weak var content: BottomContentView?

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let barHeight: CGFloat = (bar?.isHidden ?? true) ? 0 : PaneTabBarView.underlinedHeight
        bar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        content?.frame = NSRect(x: 0, y: barHeight, width: bounds.width, height: max(bounds.height - barHeight, 0))
    }
}

/// Holds the preview and the terminals, each filling it.
final class BottomContentView: NSView {
    override func layout() {
        super.layout()
        for view in subviews { view.frame = bounds }
    }
}
