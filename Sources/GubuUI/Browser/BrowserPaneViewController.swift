import AppKit
import GubuCore
import UniformTypeIdentifiers

/// One browser pane: path bar, list view and status bar.
///
/// The controller is intentionally AppKit-only. SwiftUI is reserved for
/// settings and auxiliary panels, where it is a better fit.
@MainActor
public final class BrowserPaneViewController: NSViewController {
    /// Notification observers; they go away with this object.
    let observers = ObserverBag()
    public let model: BrowserModel
    /// Whether this pane owns the cursor. The inactive pane hides its cursor
    /// completely, as classic two-pane managers do.
    public var isActivePane = false {
        didSet {
            guard isActivePane != oldValue else { return }
            refreshCursorAppearance()
            onActiveStateChanged?(isActivePane)
        }
    }
    /// Called when the pane gains or loses the cursor.
    public var onActiveStateChanged: ((Bool) -> Void)?

    /// Called when the pane becomes the active one (click, focus, navigation).
    public var onActivate: (() -> Void)?
    /// Called whenever the selection (or the listing under it) may have changed.
    public var onSelectionChanged: (() -> Void)?
    /// Called when the user opens a directory or file from this pane.
    public var onOpenDirectory: ((URL) -> Void)?
    /// Called when a folder in a search-results tab is opened; the container
    /// turns it into a new browser tab.
    public var onOpenSearchResultFolder: ((URL) -> Void)?
    /// Called to open a folder in a new tab on this side (⌥⌘-click).
    public var onOpenInNewTab: ((URL) -> Void)?
    /// Called with a reversible record after a mutating operation succeeds.
    public var onOperation: ((FileOperationRecord) -> Void)?

    private let pathControl = PathBarControl()
    /// Back, Forward and Enclosing Folder for this pane, left of its path.
    private let backButton = HistoryButton()
    private let forwardButton = HistoryButton()
    private let upButton = NSButton()
    private let navStack = NSStackView()
    /// List or icons, at the right end of the path bar.
    private let viewModeControl = NSSegmentedControl()
    private let remotePathLabel = NSTextField(labelWithString: "")
    /// Replaces the path bar while the user types a path.
    private let pathEditField = NSTextField()
    private var isEditingPath = false
    /// The magnifier in the path row: opens (or closes) the filter bar.
    private let searchOptionsButton = NSButton()
    /// "Aa" in the search bar: match case exactly.
    private let caseButton = NSButton()
    /// "Advanced Search…" right of the search bar, for this folder.
    private let advancedSearchLink = LinkButton()
    /// The link's title fits beside a usable field; otherwise only its symbol shows.
    private var advancedLinkIsCompact = false
    private var caseTrailingToLink: NSLayoutConstraint?
    private var caseTrailingToEdge: NSLayoutConstraint?
    static let caseSensitiveKey = "Gubu.searchCaseSensitive"
    private var pathHeight: NSLayoutConstraint?
    let tableView = ActivatingTableView()
    private let scrollView = NSScrollView()
    private let iconScrollView = NSScrollView()
    let collectionView = BrowserCollectionView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    /// One row per running copy or move, above the status line.
    private let transferStack = NSStackView()
    private let previewButton = NSButton()

    /// Where the Preview Area button draws its symbol, in window
    /// coordinates: the divider handle leaves exactly this spot to it.
    public var previewSymbolRectInWindow: NSRect? {
        guard previewButton.window != nil, !previewButton.isHidden, let cell = previewButton.cell else { return nil }
        return previewButton.convert(cell.imageRect(forBounds: previewButton.bounds), to: nil)
    }
    /// Asks this side's tab container to show or hide its preview area.
    public var onTogglePreview: (() -> Void)?
    private var transferRows: [TransferRowView] {
        transferStack.arrangedSubviews.compactMap { $0 as? TransferRowView }
    }
    private let searchField = NSSearchField()
    private var searchBarHeight: NSLayoutConstraint?
    private var searchVisible = false
    nonisolated(unsafe) private var searchKeyMonitor: Any?
    var isRestoringSelection = false

    /// Answers the questions of the file operations with alerts.
    private lazy var dialogs = PaneDialogs(
        presentMessage: { [weak self] title, message in self?.presentMessage(title: title, message: message) },
        presentError: { [weak self] error in self?.present(error: error) }
    )
    private var batchRenameController: BatchRenameWindowController?
    private var iconCache: [String: NSImage] = [:]
    /// Repository status for the current folder, refreshed off the main thread.
    private var gitSnapshot: GitSnapshot?
    private var gitRefreshToken = UUID()
    private var gitDirectory: URL?
    /// Color scheme for the list canvas; system by default.
    public private(set) var theme = Theme.gubu
    /// Point size of list text; see `applyListTextSize(_:)`.
    private var listTextSize = CGFloat(ListTextSize.standard)
    private var listFont: NSFont { .systemFont(ofSize: listTextSize) }
    /// Secondary list text (group headers, path, git badges), two points smaller.
    private var listSmallSize: CGFloat { max(listTextSize - 2, 8) }
    private var listIconSize: CGFloat { (16 * listTextSize / CGFloat(ListTextSize.standard)).rounded() }
    private var remoteTransfer: RemoteFileTransferring? {
        model.fileProvider as? RemoteFileTransferring
    }
    var archiveProvider: ArchiveFileProvider? {
        model.fileProvider as? ArchiveFileProvider
    }
    /// Selection is remembered by URL so grouping/refresh re-selection is stable.
    private var selectedURLCache: Set<URL> = []
    /// Commander selection (see `CommanderSelection.swift`): the marked
    /// files, their rows, and the file the cursor is on.
    var markedURLs: Set<URL> = []
    var markedRows = IndexSet()
    var cursorURL: URL?
    /// Where a range marked with ⇧-clicks begins.
    var rangeAnchor: URL?
    var cursorRow = 0
    /// The marks above belong to the files as shown, not to a Finder-style
    /// selection that was used in between.
    var marksAreCurrent = false
    /// The rows an open context menu is about, when that is not the usual
    /// selection: one file that is not marked, or none on free space.
    var contextRows: IndexSet?
    var selectionStyle = SelectionStyle.current()
    /// Selection per visited folder, so going back returns the cursor to the
    /// folder that was used to enter the child.
    private var rememberedSelections: [URL: Set<URL>] = [:]
    private var lastListingDirectory: URL?
    /// Set when the pane enters a folder; cleared once a cursor is placed.
    private var pendingSelectionDirectory: URL?
    /// Recursive folder sizes calculated on demand, keyed by folder URL.
    private var folderSizes: [URL: Int64] = [:]
    private var pendingFolderSizes: Set<URL> = []
    private var folderSizeToken = UUID()
    /// Stops the automatic calculation when the folder changes.
    private var autoSizeCancel: FolderSizer.CancelFlag?
    private var autoSizedDirectory: URL?
    private var isNetworkOrCloudDirectory = false
    /// Sorted rows and icon sections are built once per model change; building
    /// them inside cells would sort a 100k-item folder dozens of times.
    private var rowCache: [Row] = []
    private var iconSectionCache: [(title: String, items: [FileItem])] = [("", [])]

    public init(model: BrowserModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        model.onChange = { [weak self] in self?.reloadView() }
        model.onError = { [weak self] error in self?.presentListingError(error) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    public override func loadView() {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        configurePathControl()
        configureSearchOptionsButton()
        configureSearchField()
        configureTable()
        configureCollectionView()
        configureStatusBar()

        configureNavigation()
        container.addSubview(navStack)
        container.addSubview(viewModeControl)
        container.addSubview(pathControl)
        container.addSubview(remotePathLabel)
        container.addSubview(pathEditField)
        container.addSubview(searchOptionsButton)
        container.addSubview(searchField)
        container.addSubview(caseButton)
        container.addSubview(advancedSearchLink)
        container.addSubview(scrollView)
        container.addSubview(iconScrollView)
        container.addSubview(transferStack)
        container.addSubview(statusLabel)
        container.addSubview(progressIndicator)
        container.addSubview(previewButton)

        // Collapses to nothing when no transfer runs.
        let transferStackHeight = transferStack.heightAnchor.constraint(equalToConstant: 0)
        transferStackHeight.priority = .defaultLow
        let searchBarHeight = searchField.heightAnchor.constraint(equalToConstant: 0)
        self.searchBarHeight = searchBarHeight
        let pathHeight = pathControl.heightAnchor.constraint(equalToConstant: 24)
        self.pathHeight = pathHeight

        NSLayoutConstraint.activate([
            navStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            navStack.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),

            pathControl.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            pathControl.leadingAnchor.constraint(equalTo: navStack.trailingAnchor, constant: 4),
            pathControl.trailingAnchor.constraint(equalTo: searchOptionsButton.leadingAnchor, constant: -6),
            pathHeight,

            remotePathLabel.leadingAnchor.constraint(equalTo: pathControl.leadingAnchor),
            remotePathLabel.trailingAnchor.constraint(equalTo: searchOptionsButton.leadingAnchor, constant: -6),
            remotePathLabel.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),

            pathEditField.leadingAnchor.constraint(equalTo: pathControl.leadingAnchor),
            pathEditField.trailingAnchor.constraint(equalTo: pathControl.trailingAnchor),
            pathEditField.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),

            viewModeControl.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            viewModeControl.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),

            searchOptionsButton.trailingAnchor.constraint(equalTo: viewModeControl.leadingAnchor, constant: -6),
            searchOptionsButton.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),
            searchOptionsButton.widthAnchor.constraint(equalToConstant: 22),
            searchOptionsButton.heightAnchor.constraint(equalToConstant: 22),

            searchField.topAnchor.constraint(equalTo: pathControl.bottomAnchor, constant: 2),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: caseButton.leadingAnchor, constant: -4),
            searchBarHeight,

            caseButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            caseButton.widthAnchor.constraint(equalToConstant: 26),

            advancedSearchLink.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            advancedSearchLink.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 3),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: transferStack.topAnchor, constant: -2),

            iconScrollView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            iconScrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            iconScrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            iconScrollView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),

            transferStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            transferStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            transferStack.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -2),
            transferStackHeight,

            statusLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: progressIndicator.leadingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),

            progressIndicator.trailingAnchor.constraint(equalTo: previewButton.leadingAnchor, constant: -6),

            previewButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            previewButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            previewButton.widthAnchor.constraint(equalToConstant: 18),
            previewButton.heightAnchor.constraint(equalToConstant: 16),
            progressIndicator.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            progressIndicator.widthAnchor.constraint(equalToConstant: 16),
            progressIndicator.heightAnchor.constraint(equalToConstant: 16)
        ])

        // The case button ends the bar where the link does not show.
        let toLink = caseButton.trailingAnchor.constraint(equalTo: advancedSearchLink.leadingAnchor, constant: -6)
        let toEdge = caseButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8)
        toLink.isActive = true
        caseTrailingToLink = toLink
        caseTrailingToEdge = toEdge

        view = container
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        inlineRename.onEnd = { [weak self] in
            guard let self, self.reloadWaitsForRename else { return }
            self.reloadWaitsForRename = false
            self.reloadView()
        }
        reloadView()
        model.reload()
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        fitColumnsToPane()
        fitAdvancedSearchLink()
    }

    /// Keeps the table no wider than its pane by narrowing the Name column,
    /// so the rounded row ends stay visible (saved widths can be too wide).
    private func fitColumnsToPane() {
        let available = scrollView.contentView.bounds.width
        guard available > 0, let name = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("name")) else { return }
        // In search results, give Name a usable width back from Path, which
        // shortens the middle of long paths anyway.
        if let path = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path")), !path.isHidden {
            let wanted: CGFloat = 220
            if name.width < wanted, path.width > 160 {
                let moved = min(wanted - name.width, path.width - 160)
                path.width -= moved
                name.width += moved
            }
        }
        var overflow = tableView.frame.width - available
        guard overflow > 1 else { return }
        // The Path column gives way first, then Name.
        if let path = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path")), !path.isHidden {
            let newWidth = max(140, path.width - overflow)
            overflow -= path.width - newWidth
            path.width = newWidth
        }
        guard overflow > 1 else { return }
        name.width = max(name.minWidth, max(120, name.width - overflow))
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(tableView)
        listPanner.update()
        iconPanner.update()
    }

    public override func viewDidDisappear() {
        super.viewDidDisappear()
        listPanner.stop()
        iconPanner.stop()
    }

    /// Dragging with the middle mouse button moves the list and the icons
    /// around, as it moves a zoomed preview.
    private lazy var listPanner = MiddleDragPanner(view: scrollView) { [weak self] in self?.scrollView }
    private lazy var iconPanner = MiddleDragPanner(view: iconScrollView) { [weak self] in self?.iconScrollView }

    deinit {
        if let monitor = searchKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    // MARK: - Configuration

    private func configurePathControl() {
        pathControl.url = model.directory
        pathControl.pathStyle = .standard
        pathControl.isEditable = false
        pathControl.target = self
        pathControl.action = #selector(pathControlClicked(_:))
        pathControl.translatesAutoresizingMaskIntoConstraints = false
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // Long paths shorten in the middle instead of keeping the window wide.
        pathControl.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        pathControl.onEditRequest = { [weak self] in self?.beginPathEditing() }
        pathControl.folderMenuItems = { [weak self] in self?.folderShownMenuItems() ?? [] }
        // Files dropped on a folder of the path bar go into that folder.
        pathControl.onDragOperation = { [weak self] info, folder in
            guard let self, self.acceptsFileDrops else { return [] }
            return self.dropOperation(for: info, into: folder)
        }
        pathControl.onDrop = { [weak self] info, folder in
            guard let self, self.acceptsFileDrops else { return false }
            return self.acceptDrop(info, into: folder)
        }
        applyOpenKeyTooltips()
        observers.add(NotificationCenter.default.addObserver(forName: .gubuOpenKeyRulesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyOpenKeyTooltips() }
        })

        pathEditField.isHidden = true
        pathEditField.delegate = self
        pathEditField.usesSingleLineMode = true
        pathEditField.lineBreakMode = .byTruncatingHead
        pathEditField.cell?.isScrollable = true
        pathEditField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathEditField.toolTip = NSLocalizedString("Type a path and press Return to go there", comment: "Tooltip of the editable path field")
        pathEditField.translatesAutoresizingMaskIntoConstraints = false

        remotePathLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        remotePathLabel.textColor = .secondaryLabelColor
        remotePathLabel.lineBreakMode = .byTruncatingMiddle
        remotePathLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        remotePathLabel.isHidden = true
        remotePathLabel.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureNavigation() {
        func style(_ button: NSButton, symbol: String, label: String, tip: String) {
            button.bezelStyle = .inline
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            button.imagePosition = .imageOnly
            button.toolTip = tip
            button.target = self
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 20).isActive = true
            button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }
        style(backButton, symbol: "chevron.backward", label: NSLocalizedString("Back", comment: "Toolbar item label"),
              tip: "")
        backButton.action = #selector(goBackAction)
        backButton.historyMenu = { [weak self] in self?.historyMenu(forward: false) }
        style(forwardButton, symbol: "chevron.forward", label: NSLocalizedString("Forward", comment: "Toolbar item label"),
              tip: "")
        forwardButton.action = #selector(goForwardAction)
        forwardButton.historyMenu = { [weak self] in self?.historyMenu(forward: true) }
        style(upButton, symbol: "arrow.up", label: NSLocalizedString("Enclosing Folder", comment: "Toolbar item label"),
              tip: "")
        upButton.action = #selector(goUpAction)
        applyOpenKeyTooltips()
        navStack.orientation = .horizontal
        navStack.spacing = 0
        navStack.setViews([backButton, forwardButton, upButton], in: .leading)
        navStack.translatesAutoresizingMaskIntoConstraints = false
        navStack.setHuggingPriority(.required, for: .horizontal)
        navStack.setContentHuggingPriority(.required, for: .horizontal)
        navStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        viewModeControl.setContentHuggingPriority(.required, for: .horizontal)
        viewModeControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        viewModeControl.segmentCount = 2
        viewModeControl.trackingMode = .selectOne
        viewModeControl.segmentStyle = .rounded
        viewModeControl.controlSize = .small
        let listLabel = NSLocalizedString("as List", comment: "View menu item")
        let iconsLabel = NSLocalizedString("as Icons", comment: "View menu item")
        viewModeControl.setImage(NSImage(systemSymbolName: "list.bullet", accessibilityDescription: listLabel), forSegment: 0)
        viewModeControl.setImage(NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: iconsLabel), forSegment: 1)
        viewModeControl.setToolTip(NSLocalizedString("Show as a list", comment: "View toggle tooltip"), forSegment: 0)
        viewModeControl.setToolTip(NSLocalizedString("Show as icons", comment: "View toggle tooltip"), forSegment: 1)
        viewModeControl.setWidth(24, forSegment: 0)
        viewModeControl.setWidth(24, forSegment: 1)
        viewModeControl.target = self
        viewModeControl.action = #selector(viewModeChanged(_:))
        viewModeControl.translatesAutoresizingMaskIntoConstraints = false
        updateNavigation()
    }

    /// Enables the arrows and shows the view mode for what the pane shows now.
    private func updateNavigation() {
        let browsing = !model.isSearchResults
        backButton.isEnabled = browsing && model.canGoBack
        forwardButton.isEnabled = browsing && model.canGoForward
        upButton.isEnabled = browsing && model.canGoUp
        navStack.isHidden = !browsing
        viewModeControl.isHidden = !browsing
        viewModeControl.selectedSegment = model.settings.mode == .icon ? 1 : 0
    }

    @objc private func goBackAction() { goBack(in: .forCurrentEvent) }
    @objc private func goForwardAction() { goForward(in: .forCurrentEvent) }
    @objc private func goUpAction() { goUp(in: .forCurrentEvent) }

    /// Back; with ⌘ or ⌥ held the folder before opens elsewhere and this
    /// pane stays where it is.
    public func goBack(in destination: OpenDestination) {
        activate()
        guard !model.isSearchResults else { return }
        if openElsewhere(model.backStack.last, in: destination) { return }
        model.goBack()
    }

    public func goForward(in destination: OpenDestination) {
        activate()
        guard !model.isSearchResults else { return }
        if openElsewhere(model.forwardStack.last, in: destination) { return }
        model.goForward()
    }

    public func goUp(in destination: OpenDestination) {
        activate()
        guard !model.isSearchResults else { return }
        if model.canGoUp, openElsewhere(model.directory.deletingLastPathComponent(), in: destination) { return }
        model.goUp()
    }

    /// Opens a folder of this pane's history or path in a new tab or the
    /// other pane. False when the pane itself should go there: no keys
    /// held, or a server or archive, whose folders only this pane can show.
    private func openElsewhere(_ url: URL?, in destination: OpenDestination) -> Bool {
        guard destination != .here, let url, !model.isRemote, !model.isArchive, url.isFileURL else { return false }
        openFolder(url, in: destination)
        return true
    }

    @objc private func viewModeChanged(_ sender: NSSegmentedControl) {
        activate()
        model.settings.mode = sender.selectedSegment == 1 ? .icon : .list
    }

    /// The folders behind (or ahead of) this pane, nearest first.
    /// ⌥↓: the folders before this one, where holding Back shows them.
    /// False when there are none.
    @discardableResult
    public func showBackHistory() -> Bool {
        backButton.showHistory()
    }

    private func historyMenu(forward: Bool) -> NSMenu {
        let stack = forward ? model.forwardStack : model.backStack
        let menu = NSMenu()
        for (offset, url) in stack.reversed().enumerated() {
            var title = url.isFileURL ? FileManager.default.displayName(atPath: url.path) : url.lastPathComponent
            if url.path.hasSuffix("/com~apple~CloudDocs") { title = "iCloud Drive" }
            let item = NSMenuItem(title: title.isEmpty ? "/" : title, action: #selector(jumpInHistory(_:)), keyEquivalent: "")
            item.tag = forward ? offset + 1 : -(offset + 1)
            item.target = self
            let image = url.isFileURL && FileManager.default.fileExists(atPath: url.path)
                ? NSWorkspace.shared.icon(forFile: url.path)
                : NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            image?.size = NSSize(width: 16, height: 16)
            item.image = image
            item.toolTip = url.isFileURL ? (url.path as NSString).abbreviatingWithTildeInPath : url.absoluteString
            menu.addItem(item)
        }
        return menu
    }

    @objc private func jumpInHistory(_ sender: NSMenuItem) {
        activate()
        let stack = sender.tag > 0 ? model.forwardStack : model.backStack
        let index = stack.count - abs(sender.tag)
        if stack.indices.contains(index), openElsewhere(stack[index], in: .forCurrentEvent) { return }
        if sender.tag > 0 {
            model.goForward(steps: sender.tag)
        } else if sender.tag < 0 {
            model.goBack(steps: -sender.tag)
        }
    }

    private func configureSearchOptionsButton() {
        searchOptionsButton.bezelStyle = .inline
        searchOptionsButton.isBordered = false
        searchOptionsButton.image = NSImage(
            systemSymbolName: "magnifyingglass",
            accessibilityDescription: NSLocalizedString("Filter in This Folder", comment: "Accessibility label of the magnifier button")
        )
        searchOptionsButton.toolTip = NSLocalizedString("Filter the items in this folder by name. Click again to close the filter.", comment: "Tooltip of the magnifier button")
        searchOptionsButton.target = self
        searchOptionsButton.action = #selector(filterFromMenu(_:))
        searchOptionsButton.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureSearchField() {
        searchField.placeholderString = String(
            format: NSLocalizedString("Search in “%@”", comment: "Search field placeholder; %@ is the folder name"),
            model.directory.lastPathComponent
        )
        searchField.controlSize = .small
        searchField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        searchField.sendsSearchStringImmediately = true
        searchField.toolTip = NSLocalizedString("Filter the items in this folder by name", comment: "Tooltip of the in-folder search field")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.isHidden = true
        searchField.translatesAutoresizingMaskIntoConstraints = false

        caseButton.setButtonType(.pushOnPushOff)
        caseButton.bezelStyle = .accessoryBarAction
        caseButton.controlSize = .small
        caseButton.title = "Aa"
        caseButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        caseButton.toolTip = NSLocalizedString("Match case: upper and lower case must match exactly", comment: "Tooltip of the case-sensitive search button")
        caseButton.setAccessibilityLabel(NSLocalizedString("Match Case", comment: "Accessibility label of the case-sensitive search button"))
        caseButton.target = self
        caseButton.action = #selector(caseSensitiveChanged(_:))
        caseButton.isHidden = true
        caseButton.translatesAutoresizingMaskIntoConstraints = false

        advancedSearchLink.toolTip = NSLocalizedString("Search this folder and its subfolders by name, extension or text in files", comment: "Tooltip")
        advancedSearchLink.setAccessibilityLabel(NSLocalizedString("Advanced Search…", comment: "Search options menu item"))
        advancedSearchLink.target = self
        advancedSearchLink.action = #selector(advancedSearchFromMenu(_:))
        advancedSearchLink.isHidden = true
        advancedSearchLink.translatesAutoresizingMaskIntoConstraints = false
        // The field gives way first; the link only turns into its symbol.
        advancedSearchLink.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        advancedSearchLink.setContentHuggingPriority(.required, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        styleAdvancedSearchLink(compact: false)
    }

    /// The link shows its title in the link color, or only a symbol where
    /// the pane is too narrow for the title and a usable field.
    private func styleAdvancedSearchLink(compact: Bool) {
        advancedLinkIsCompact = compact
        let title = NSLocalizedString("Advanced Search…", comment: "Search options menu item")
        if compact {
            advancedSearchLink.attributedTitle = NSAttributedString(string: "")
            advancedSearchLink.image = NSImage(systemSymbolName: "text.magnifyingglass", accessibilityDescription: title)
            advancedSearchLink.imagePosition = .imageOnly
        } else {
            advancedSearchLink.image = nil
            advancedSearchLink.imagePosition = .noImage
            advancedSearchLink.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.linkColor
            ])
        }
    }

    /// The width the link needs with its title, measured once.
    private lazy var advancedLinkFullWidth: CGFloat = {
        let title = NSLocalizedString("Advanced Search…", comment: "Search options menu item")
        return ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]).width) + 8
    }()

    /// Below this, a search field is too short to read what was typed.
    private static let minimumSearchFieldWidth: CGFloat = 120

    /// Switches the link between title and symbol to fit the pane, so the
    /// search bar never makes the pane wider.
    private func fitAdvancedSearchLink(paneWidth: CGFloat? = nil) {
        guard !advancedSearchLink.isHidden else { return }
        // Margins, the gap to "Aa", "Aa" itself and the gap to the link.
        let fixed: CGFloat = 8 + 4 + 26 + 6 + 8
        let compact = (paneWidth ?? view.bounds.width) - fixed - advancedLinkFullWidth < Self.minimumSearchFieldWidth
        if compact != advancedLinkIsCompact { styleAdvancedSearchLink(compact: compact) }
    }

    /// Advanced search needs a local folder; servers, archives and result
    /// lists show the bar without the link.
    private var offersAdvancedSearch: Bool {
        !model.isSearchResults && !model.isRemote && !model.isArchive
    }

    private func updateAdvancedSearchLink() {
        let shown = searchVisible && offersAdvancedSearch
        advancedSearchLink.isHidden = !shown
        caseTrailingToLink?.isActive = shown
        caseTrailingToEdge?.isActive = !shown
        if shown { fitAdvancedSearchLink() }
    }

    #if DEBUG
    /// Test runs: a double-click with keys held on the selected row, as
    /// the list's double-click handles it.
    public func testDoubleClickSelectedRow(in destination: OpenDestination) {
        openDoubleClicked(row: tableView.selectedRow, in: destination)
    }

    /// Test runs: Return with the destination's keys, pressed in the list
    /// (the menu bar has its turn first, as for a real key).
    public func testPressReturn(in destination: OpenDestination) {
        var flags: NSEvent.ModifierFlags = []
        // The keys that stand for this destination, whatever the rule is.
        for (command, option) in [(true, false), (false, true), (true, true)]
        where OpenDestination.from(command: command, option: option, rules: OpenKeyRulesStore.shared.current) == destination {
            if command { flags.insert(.command) }
            if option { flags.insert(.option) }
        }
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ) else { return }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
        if model.settings.mode == .icon { collectionView.keyDown(with: event) } else { tableView.keyDown(with: event) }
    }

    /// Test runs: the titles of the items the context menu would show for
    /// the selection as it is, the ⌥ variants among them.
    public func testContextMenuTitles() -> [String] {
        updateContextMenuItems()
        let menu = model.settings.mode == .icon ? collectionView.menu : tableView.menu
        return (menu?.items ?? []).filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
    }

    /// Test runs: a key pressed in the file list.
    public func testListKey(code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return }
        if showsIcons { collectionView.keyDown(with: event) } else { tableView.keyDown(with: event) }
    }

    /// Test runs: a frame drawn from the free space below the last file up
    /// to the file `name`.
    public func testDrawFrame(to name: String) -> Bool {
        guard let window = view.window,
              let row = rows.firstIndex(where: { if case .item(let item) = $0 { return item.name == name } else { return false } }) else { return false }
        let list: NSView = showsIcons ? collectionView : tableView
        func frame(_ row: Int) -> NSRect? {
            showsIcons ? iconPath(ofRow: row).flatMap { collectionView.layoutAttributesForItem(at: $0)?.frame } : tableView.rect(ofRow: row)
        }
        guard let last = frame(rows.count - 1), let target = frame(row) else { return false }
        let start = NSPoint(x: last.minX + 40, y: last.maxY + 12), end = NSPoint(x: target.minX + 10, y: target.midY)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: list.convert(point, to: nil), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown, start), let drag = event(.leftMouseDragged, end), let up = event(.leftMouseUp, end) else { return false }
        window.postEvent(up, atStart: true)
        window.postEvent(drag, atStart: true)
        list.mouseDown(with: down)
        return true
    }

    /// Test runs: a click on the name of a file in the list, with the left
    /// or right button, or a right-button drag from it to another file.
    public func testListClick(_ name: String, right: Bool, to other: String?, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let window = view.window else { return false }
        let column = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        func point(_ name: String) -> NSPoint? {
            guard let row = rows.firstIndex(where: { if case .item(let item) = $0 { return item.name == name } else { return false } }) else { return nil }
            if showsIcons {
                guard let path = iconPath(ofRow: row), let tile = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
                collectionView.scrollToVisible(tile)
                return collectionView.convert(NSPoint(x: tile.midX, y: tile.midY), to: nil)
            }
            tableView.scrollRowToVisible(row)
            let frame = tableView.frameOfCell(atColumn: column, row: row)
            return tableView.convert(NSPoint(x: frame.minX + 30, y: frame.midY), to: nil)
        }
        func event(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let start = point(name), let end = other.map(point) ?? start,
              let down = event(right ? .rightMouseDown : .leftMouseDown, start),
              let up = event(right ? .rightMouseUp : .leftMouseUp, end) else { return false }
        window.postEvent(up, atStart: true)
        if other != nil, let drag = event(right ? .rightMouseDragged : .leftMouseDragged, end) { window.postEvent(drag, atStart: true) }
        let list: NSView = showsIcons ? collectionView : tableView
        if right { list.rightMouseDown(with: down) } else { list.mouseDown(with: down) }
        return true
    }

    /// Test runs: the file the cursor is on, and what a context menu opened
    /// on a file (or, with nil, on free space) would act on.
    public var testCursorName: String { focusedItem?.name ?? "" }
    public func testContextMenuTargets(on name: String?) -> [String] {
        let row = rows.firstIndex(where: { if case .item(let item) = $0 { return item.name == name } else { return false } }) ?? -1
        beginContextMenu(row: row)
        defer { endContextMenu() }
        return selectedItems.map(\.name)
    }

    /// Test runs: clicks the magnifier in the path row.
    public func testClickMagnifier() { searchOptionsButton.performClick(nil) }
    /// Test runs: clicks "Advanced Search…" beside the search bar.
    public func testClickAdvancedSearchLink() { advancedSearchLink.performClick(nil) }
    /// Test runs: the search bar as one line; with `width`, the link is
    /// fitted to a pane that wide first (and fitted back afterwards).
    public func testSearchBarState(paneWidth: CGFloat? = nil) -> String {
        if let paneWidth { fitAdvancedSearchLink(paneWidth: paneWidth) }
        defer { if paneWidth != nil { fitAdvancedSearchLink() } }
        let link = advancedSearchLink.isHidden ? "hidden" : advancedLinkIsCompact ? "symbol" : "title"
        let focused = searchField.currentEditor() != nil
        return "visible=\(searchVisible ? "yes" : "no") focused=\(focused ? "yes" : "no") link=\(link)"
    }
    #endif

    @objc private func caseSensitiveChanged(_ sender: NSButton) {
        let on = sender.state == .on
        UserDefaults.standard.set(on, forKey: Self.caseSensitiveKey)
        model.searchCaseSensitive = on
        styleCaseButton()
    }

    /// On: the letters in the accent color, so the state is plain to see.
    private func styleCaseButton() {
        let on = caseButton.state == .on
        caseButton.attributedTitle = NSAttributedString(string: "Aa", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: on ? .heavy : .regular),
            .foregroundColor: on ? NSColor.gubuAccent : NSColor.secondaryLabelColor
        ])
    }

    private func configureCollectionView() {
        let layout = NSCollectionViewFlowLayout()
        applyIconMetrics(to: layout)
        // Room below the last tile, as below the last row of the list: a
        // free spot to right-click for New Folder and Paste, even when full.
        layout.sectionInset = NSEdgeInsets(top: 8, left: 12, bottom: 64, right: 12)
        layout.headerReferenceSize = NSSize(width: 0, height: 26)

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.backgroundColors = [NSColor.clear]
        collectionView.register(
            IconItemView.self,
            forItemWithIdentifier: IconItemView.identifier
        )
        collectionView.register(
            IconSectionHeader.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: IconSectionHeader.identifier
        )
        collectionView.registerForDraggedTypes([NSPasteboard.PasteboardType.fileURL, .gubuRemoteItem] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        collectionView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: true)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        collectionView.menu = makeContextMenu()
        collectionView.onActivate = { [weak self] in self?.activate() }
        collectionView.onRenameClick = { [weak self] in self?.renameAction() }
        collectionView.onQuickLook = { [weak self] in self?.performQuickLook() }
        collectionView.onCancel = { [weak self] in self?.cancelOperation(nil) }
        collectionView.onType = { [weak self] event in self?.typeSelectInIcons(event) ?? false }
        collectionView.onContextMenu = { [weak self] in self?.updateContextMenuItems() }
        collectionView.onOpen = { [weak self] in self?.openSelection() }
        collectionView.onOpenElsewhere = { [weak self] destination in self?.openFocused(in: destination) }
        collectionView.onZoomScroll = { [weak self] event in self?.zoomIcons(scroll: event) }
        collectionView.onMagnify = { [weak self] event in self?.zoomIcons(magnify: event) }
        observers.add(NotificationCenter.default.addObserver(forName: .gubuIconSizeDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.iconSizeDidChange() }
        })

        // Double-clicks come from the click count in mouseDown: a double-click
        // gesture recognizer would hold back every single click until the
        // double-click time has passed.
        collectionView.onDoubleClick = { [weak self] point in self?.collectionDoubleClicked(at: point) }

        iconScrollView.documentView = collectionView
        iconScrollView.hasVerticalScroller = true
        iconScrollView.autohidesScrollers = true
        iconScrollView.drawsBackground = false
        iconScrollView.isHidden = model.settings.mode != .icon
        iconScrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.isHidden = model.settings.mode == .icon
    }

    private func configureTable() {
        tableView.style = .inset
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        // The Name column absorbs width changes so the table never gets wider
        // than its pane; otherwise the inset style's rounded row ends scroll
        // out of view and one pane looks flat while the other is rounded.
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 22
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onActivate = { [weak self] in self?.activate() }
        tableView.onRenameClick = { [weak self] in self?.renameAction() }
        tableView.onQuickLook = { [weak self] in self?.performQuickLook() }
        tableView.onMagnify = { [weak self] event in self?.zoomListText(magnify: event) }
        tableView.onContextMenu = { [weak self] in self?.updateContextMenuItems() }
        tableView.onOpen = { [weak self] in self?.openSelection() }
        tableView.onOpenElsewhere = { [weak self] destination in self?.openFocused(in: destination) }
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))
        tableView.menu = makeContextMenu()
        tableView.registerForDraggedTypes([.fileURL, .gubuRemoteItem] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        tableView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        tableView.sortDescriptors = [NSSortDescriptor(key: model.settings.sort.key.rawValue, ascending: model.settings.sort.ascending)]

        addColumn(id: "name", title: NSLocalizedString("Name", comment: "Column header"), width: 260)
        addColumn(id: "path", title: NSLocalizedString("Path", comment: "Column header"), width: 300, sortable: false)
        addColumn(id: "size", title: NSLocalizedString("Size", comment: "Column header"), width: 80, alignment: .right)
        addColumn(id: "kind", title: NSLocalizedString("Kind", comment: "Column header"), width: 130)
        addColumn(id: "modified", title: NSLocalizedString("Date Modified", comment: "Column header"), width: 160)
        // Optional columns, off until chosen in the header menu.
        addColumn(id: "created", title: NSLocalizedString("Date Created", comment: "Column header"), width: 160)
        addColumn(id: "added", title: NSLocalizedString("Date Added", comment: "Column header"), width: 160)
        addColumn(id: "tags", title: NSLocalizedString("Tags", comment: "Column header"), width: 120, sortable: false)
        addColumn(id: "permissions", title: NSLocalizedString("Permissions", comment: "Column header"), width: 100, sortable: false)

        // Right-click a column header to choose the columns, as in Finder.
        let headerMenu = NSMenu()
        headerMenu.delegate = columnMenuDelegate
        columnMenuDelegate.pane = self
        tableView.headerView?.menu = headerMenu
        observers.add(NotificationCenter.default.addObserver(forName: .gubuListColumnsDidChange, object: nil, queue: .main) { [weak self] note in
            let reset = note.userInfo?["reset"] as? Bool == true
            MainActor.assumeIsolated {
                if reset { self?.restoreDefaultColumnLayout() }
                self?.applyHiddenColumns()
            }
        })

        configureCommanderSelection()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
    }

    private func addColumn(
        id: String,
        title: String,
        width: CGFloat,
        alignment: NSTextAlignment = .left,
        sortable: Bool = true
    ) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = 50
        column.headerCell.alignment = alignment
        column.isHidden = id == "path" || Self.hiddenColumns.contains(id)
        defaultColumnLayout.append((id, width))
        if sortable {
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
        }
        tableView.addTableColumn(column)
    }

    // MARK: Choosing columns

    private let columnMenuDelegate = ColumnMenuDelegate()
    /// The columns' original order and widths, for Reset.
    private var defaultColumnLayout: [(id: String, width: CGFloat)] = []

    /// Back to the original columns: which show, their order and widths.
    static func resetColumns() {
        UserDefaults.standard.removeObject(forKey: hiddenColumnsKey)
        NotificationCenter.default.post(name: .gubuListColumnsDidChange, object: nil, userInfo: ["reset": true])
    }

    fileprivate func restoreDefaultColumnLayout() {
        for (index, entry) in defaultColumnLayout.enumerated() {
            let current = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(entry.id))
            guard current >= 0 else { continue }
            if current != index { tableView.moveColumn(current, toColumn: index) }
            tableView.tableColumns[index].width = entry.width
        }
    }

    /// Columns the user hid, for every list; Name always shows.
    static let hiddenColumnsKey = "Gubu.hiddenListColumns"
    /// Hidden until the user picks them.
    static let optionalColumns: Set<String> = ["created", "added", "tags", "permissions"]
    static var hiddenColumns: Set<String> {
        get { UserDefaults.standard.stringArray(forKey: hiddenColumnsKey).map(Set.init) ?? optionalColumns }
        set {
            UserDefaults.standard.set(newValue.sorted(), forKey: hiddenColumnsKey)
            NotificationCenter.default.post(name: .gubuListColumnsDidChange, object: nil)
        }
    }

    /// The columns the header menu offers, in table order (Path only shows
    /// with search results, Name always).
    fileprivate var choosableColumns: [NSTableColumn] {
        tableView.tableColumns.filter { !["name", "path"].contains($0.identifier.rawValue) }
    }

    fileprivate func applyHiddenColumns() {
        let hidden = Self.hiddenColumns
        for column in choosableColumns {
            column.isHidden = hidden.contains(column.identifier.rawValue)
        }
    }

    private func configureStatusBar() {
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        // A long file name gives way in the middle, so speed and time left stay visible.
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false

        transferStack.orientation = .vertical
        transferStack.alignment = .width
        transferStack.spacing = 3
        transferStack.translatesAutoresizingMaskIntoConstraints = false

        previewButton.isBordered = false
        previewButton.bezelStyle = .inline
        previewButton.imagePosition = .imageOnly
        previewButton.imageScaling = .scaleProportionallyDown
        previewButton.target = self
        previewButton.action = #selector(previewButtonPressed(_:))
        previewButton.translatesAutoresizingMaskIntoConstraints = false
        setPreviewButtonState(false)
    }

    /// Called right before a context menu opens, with the selection final.
    private func updateContextMenuItems() {
        // Only what applies is shown: a right-click on a free spot is about
        // the folder shown (new items, paste), one on items about them.
        let items = selectedItems
        let none = items.isEmpty
        let hasFile = items.contains { !$0.isBrowsableDirectory }
        let onlyFolders = !none && items.allSatisfy(\.isBrowsableDirectory)
        let canRun = runnableSelection != nil
        let hasCloud = !cloudSelection.isEmpty
        let canOpenWith = focusedItem != nil
        let canAlwaysOpenWith = focusedItem.map { !$0.isBrowsableDirectory } ?? false
        func windowCommandApplies(_ action: Selector, _ item: NSMenuItem) -> Bool {
            guard let target = NSApp.target(forAction: action, to: nil, from: item) as? NSMenuItemValidation else { return false }
            return target.validateMenuItem(item)
        }
        let itemOnly: Set<Selector> = [
            #selector(cut(_:)), #selector(copy(_:)), #selector(renameAction), #selector(duplicateAction),
            #selector(compressAction), #selector(shareAction), #selector(moveToTrashAction),
            #selector(quickLookAction), Selector(("makeAlias:"))
        ]
        let folderOnly: Set<Selector> = [#selector(newFolderAction), #selector(newFileAction)]
        // Paste puts the files into the folder shown, next to what was
        // clicked: on items it shows while there is something to paste.
        let hasClipboard = !FileClipboard.shared.urls.isEmpty || RemoteClipboard.valid != nil
        for menu in [tableView.menu, collectionView.menu].compactMap({ $0 }) {
            for item in menu.items where !item.isSeparatorItem && !item.isAlternate {
                // An item with a submenu has AppKit's own action
                // (submenuAction:), so these go by the submenu, not the action.
                if let submenu = item.submenu {
                    if item.identifier == Self.extractItemID {
                        item.isHidden = !windowCommandApplies(Selector(("extractHere:")), submenu.items.first ?? item)
                    } else if item.identifier == Self.tagsItemID {
                        item.isHidden = none
                    } else if submenu.delegate === self, submenu.identifier != OpenWithMenu.alwaysIdentifier {
                        item.isHidden = !canOpenWith
                    }
                    continue
                }
                switch item.action {
                case #selector(runInTerminalAction)?:
                    item.isHidden = !canRun
                case #selector(downloadCloudAction)?, #selector(removeCloudDownloadAction)?:
                    item.isHidden = !hasCloud
                case #selector(openSelection)?:
                    // With nothing selected the menu is about the folder
                    // shown, and that one is open already.
                    item.isHidden = !canOpenWith
                case #selector(editSelectionAction)?:
                    item.isHidden = !hasFile || !validateMenuItem(item)
                case #selector(showTreemapAction)?:
                    item.isHidden = !validateMenuItem(item)
                case #selector(paste(_:))?:
                    item.isHidden = !none && !hasClipboard
                case #selector(batchRenameAction)?:
                    item.isHidden = items.count < 2
                case Selector(("viewFile:"))?:
                    item.isHidden = !hasFile
                case Selector(("compareFiles:"))?:
                    item.isHidden = !hasFile || !windowCommandApplies(Selector(("compareFiles:")), item)
                case Selector(("compareFolders:"))?:
                    // Two folders, or the two folders shown when nothing is selected.
                    item.isHidden = !(onlyFolders || none) || !windowCommandApplies(Selector(("compareFolders:")), item)
                case let action? where itemOnly.contains(action):
                    item.isHidden = none
                case let action? where folderOnly.contains(action):
                    item.isHidden = !none
                default:
                    break
                }
            }
            Self.tidySeparators(in: menu)
        }
        // An item shown in place of another while ⌥ is held comes up with
        // ⌥ even when hidden, so one that does not apply is taken out of
        // the menu: its plain item then stays, as it is without ⌥.
        let canDeleteNow = !model.isRemote && !model.isArchive && !selectedItems.isEmpty
        for entry in optionVariants {
            let applies = entry.isDelete ? canDeleteNow : canAlwaysOpenWith
            guard let menu = entry.plain.menu else { continue }
            if applies, entry.variant.menu == nil {
                menu.insertItem(entry.variant, at: menu.index(of: entry.plain) + 1)
            } else if !applies, entry.variant.menu != nil {
                menu.removeItem(entry.variant)
            }
        }
    }

    /// The path bar's items for the folder shown: what a right-click on
    /// empty space in the list offers to create or paste there.
    private func folderShownMenuItems() -> [NSMenuItem] {
        guard !model.isSearchResults, !model.isArchive else { return [] }
        return [
            (NSLocalizedString("New Folder", comment: "Context menu item"), #selector(newFolderAction)),
            (NSLocalizedString("New File", comment: "Context menu item"), #selector(newFileAction)),
            (NSLocalizedString("Paste", comment: "Context menu item"), #selector(paste(_:)))
        ].map { title, action in
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
    }

    /// Hides separators that would stand at the top, at the bottom or next
    /// to another one once the items that do not apply are hidden.
    private static func tidySeparators(in menu: NSMenu) {
        var previousVisibleIsSeparator = true
        var lastSeparator: NSMenuItem?
        for item in menu.items where !item.isAlternate {
            if item.isSeparatorItem {
                item.isHidden = previousVisibleIsSeparator
                if !item.isHidden { lastSeparator = item; previousVisibleIsSeparator = true }
            } else if !item.isHidden {
                previousVisibleIsSeparator = false
                lastSeparator = nil
            }
        }
        lastSeparator?.isHidden = true
    }

    /// The ⌥ variants that depend on the selection (Always Open With,
    /// Delete Immediately…), each with the item it stands in for.
    private var optionVariants: [(plain: NSMenuItem, variant: NSMenuItem, isDelete: Bool)] = []

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, to target: NSMenu = menu) -> NSMenuItem {
            let item = target.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        func window(_ title: String, _ action: String, tip: String, to target: NSMenu = menu) -> NSMenuItem {
            // Window-level commands: no target, so they travel the responder
            // chain to the window controller, which also validates them.
            let item = NSMenuItem(title: title, action: Selector((action)), keyEquivalent: "")
            item.toolTip = tip
            target.addItem(item)
            return item
        }

        _ = add(NSLocalizedString("Open", comment: "Context menu item"), #selector(openSelection))
        let openWithItem = NSMenuItem(title: NSLocalizedString("Open With", comment: "Context menu submenu"), action: nil, keyEquivalent: "")
        let openWithMenu = NSMenu(title: NSLocalizedString("Open With", comment: "Context menu submenu"))
        openWithMenu.delegate = self
        openWithItem.submenu = openWithMenu
        menu.addItem(openWithItem)
        // As in Finder: with ⌥ held, Open With becomes Always Open With,
        // which also makes the application the file's own from now on.
        let alwaysTitle = NSLocalizedString("Always Open With", comment: "Context menu submenu, shown in place of Open With while ⌥ is held")
        let alwaysItem = NSMenuItem(title: alwaysTitle, action: nil, keyEquivalent: "")
        let alwaysMenu = NSMenu(title: alwaysTitle)
        alwaysMenu.identifier = OpenWithMenu.alwaysIdentifier
        alwaysMenu.delegate = self
        alwaysItem.submenu = alwaysMenu
        alwaysItem.isAlternate = true
        alwaysItem.keyEquivalentModifierMask = [.option]
        menu.addItem(alwaysItem)
        optionVariants.append((openWithItem, alwaysItem, false))
        _ = add(NSLocalizedString("Edit", comment: "Context menu item: open in external editor"), #selector(editSelectionAction))
        // The places to open in, gathered in one submenu.
        let openInMenu = NSMenu(title: NSLocalizedString("Open In", comment: "Context menu submenu: other pane, new tab, Terminal, Finder"))
        _ = add(NSLocalizedString("Open in Other Pane", comment: "Context menu item"), #selector(openInOtherPane), to: openInMenu)
        _ = add(NSLocalizedString("Open in New Tab in Other Pane", comment: "Context menu item"), #selector(openInNewTabInOtherPane), to: openInMenu)
        openInMenu.addItem(.separator())
        _ = add(NSLocalizedString("Open in Terminal", comment: "Context menu item"), #selector(openInTerminalAction), to: openInMenu)
        _ = add(NSLocalizedString("Reveal in Finder", comment: "Context menu item"), #selector(revealInFinderAction), to: openInMenu)
        let openInItem = NSMenuItem(title: openInMenu.title, action: nil, keyEquivalent: "")
        openInItem.submenu = openInMenu
        menu.addItem(openInItem)
        _ = add(NSLocalizedString("Run in Terminal", comment: "Context menu item"), #selector(runInTerminalAction))
        menu.addItem(.separator())
        _ = add(NSLocalizedString("Quick Look", comment: "Context menu item"), #selector(quickLookAction))
        _ = window(
            NSLocalizedString("View as Text", comment: "File menu item"), "viewFile:",
            tip: NSLocalizedString("Open the selected file in the text viewer, with line numbers and a formatted Markdown view", comment: "File menu item tooltip")
        )
        _ = add(NSLocalizedString("Get Info", comment: "Context menu item"), #selector(getInfoAction))
        _ = add(NSLocalizedString("Show Treemap", comment: "Context menu item: folder sizes as a map"), #selector(showTreemapAction))
        menu.addItem(.separator())
        _ = window(
            NSLocalizedString("Compare Files…", comment: "Context menu item"), "compareFiles:",
            tip: NSLocalizedString("Compare two selected files line by line: two files in one pane, or one file in each pane", comment: "File menu item tooltip")
        )
        _ = window(
            NSLocalizedString("Compare Folders…", comment: "File menu item"), "compareFolders:",
            tip: NSLocalizedString("Compare two selected folders and sync them: two folders in one pane, or one folder in each pane", comment: "Context menu tooltip")
        )
        let extractMenu = NSMenu(title: NSLocalizedString("Extract", comment: "File menu item"))
        extractMenu.autoenablesItems = true
        _ = window(
            NSLocalizedString("Extract Here", comment: "File menu item"), "extractHere:",
            tip: NSLocalizedString("Unpack the selected archives next to them. Several top-level items get a folder named after the archive.", comment: "File menu item tooltip"),
            to: extractMenu
        )
        _ = window(
            NSLocalizedString("Extract To…", comment: "File menu item"), "extractTo:",
            tip: NSLocalizedString("Unpack the selected archive into a folder you choose", comment: "File menu item tooltip"),
            to: extractMenu
        )
        _ = window(
            NSLocalizedString("Extract to Other Pane", comment: "File menu item"), "extractToOtherPane:",
            tip: NSLocalizedString("Unpack into the folder shown in the other pane", comment: "File menu item tooltip"),
            to: extractMenu
        )
        _ = window(
            NSLocalizedString("Extract to Other Pane As…", comment: "File menu item"), "extractToOtherPaneAs:",
            tip: NSLocalizedString("Unpack into a new folder in the other pane, with a name you choose", comment: "File menu item tooltip"),
            to: extractMenu
        )
        let extractItem = NSMenuItem(title: NSLocalizedString("Extract", comment: "File menu item"), action: nil, keyEquivalent: "")
        extractItem.submenu = extractMenu
        extractItem.identifier = Self.extractItemID
        menu.addItem(extractItem)
        menu.addItem(.separator())
        _ = add(NSLocalizedString("Cut", comment: "Context menu item"), #selector(cut(_:)))
        _ = add(NSLocalizedString("Copy", comment: "Context menu item"), #selector(copy(_:)))
        // As in Finder: with ⌥ held, Copy becomes Copy Path.
        let copyPath = add(NSLocalizedString("Copy Path", comment: "Context menu item"), #selector(copyPathAction))
        copyPath.isAlternate = true
        copyPath.keyEquivalentModifierMask = [.option]
        // macOS gives Copy its symbol by itself; the item that stands in
        // for it gets the same one, so the row does not lose its symbol.
        copyPath.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        _ = add(NSLocalizedString("Paste", comment: "Context menu item"), #selector(paste(_:)))
        menu.addItem(.separator())
        _ = add(NSLocalizedString("New Folder", comment: "Context menu item"), #selector(newFolderAction))
        _ = add(NSLocalizedString("New File", comment: "Context menu item"), #selector(newFileAction))
        menu.addItem(.separator())
        _ = add(NSLocalizedString("Rename…", comment: "Context menu item"), #selector(renameAction))
        _ = add(NSLocalizedString("Batch Rename…", comment: "Context menu item"), #selector(batchRenameAction))
        _ = add(NSLocalizedString("Duplicate", comment: "Context menu item"), #selector(duplicateAction))
        _ = window(
            NSLocalizedString("Make Alias", comment: "File menu item"), "makeAlias:",
            tip: NSLocalizedString("Make an alias of each selected item next to it", comment: "Context menu tooltip")
        )
        _ = add(NSLocalizedString("Compress", comment: "Context menu item"), #selector(compressAction))
        menu.addItem(.separator())
        _ = add(NSLocalizedString("Share…", comment: "Context menu item"), #selector(shareAction))
        let tagsItem = TagsMenu.makeItem()
        tagsItem.identifier = Self.tagsItemID
        menu.addItem(tagsItem)
        menu.addItem(.separator())
        let moveToTrash = add(NSLocalizedString("Move to Trash", comment: "Context menu item"), #selector(moveToTrashAction))
        let deleteNow = add(NSLocalizedString("Delete Immediately…", comment: "Context menu item"), #selector(deleteImmediatelyAction))
        // As in Finder: shown in place of Move to Trash while ⌥ is held.
        deleteNow.isAlternate = true
        deleteNow.keyEquivalentModifierMask = [.option]
        optionVariants.append((moveToTrash, deleteNow, true))
        menu.addItem(.separator())
        _ = add(NSLocalizedString("Download Now", comment: "Context menu item for cloud files"), #selector(downloadCloudAction))
        _ = add(NSLocalizedString("Remove Download", comment: "Context menu item for cloud files"), #selector(removeCloudDownloadAction))
        return menu
    }

    private static let extractItemID = NSUserInterfaceItemIdentifier("gubu.context.extract")
    private static let tagsItemID = NSUserInterfaceItemIdentifier("gubu.context.tags")

    /// Formatted names wrap unless told otherwise; keep them on one line and
    /// shorten the middle, so the end (extension, tags, Git badge) stays visible.
    static func singleLine(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        return result
    }

    /// A small cloud after the name of a file that is only in the cloud.
    static func cloudMark(size: CGFloat) -> NSAttributedString {
        let attachment = NSTextAttachment()
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
        attachment.image = NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: NSLocalizedString("Not downloaded", comment: "Accessibility: cloud-only file"))?
            .withSymbolConfiguration(config)
        let text = NSMutableAttributedString(string: "  ")
        text.append(NSAttributedString(attachment: attachment))
        return text
    }

    /// Finder-style colored dots for a file's tags (overlapping a little,
    /// like Finder), drawn after the name.
    static func tagDots(_ tags: [FileTag], size: CGFloat) -> NSAttributedString {
        guard !tags.isEmpty else { return NSAttributedString() }
        let colors = NSWorkspace.shared.fileLabelColors
        let text = NSMutableAttributedString(string: " ")
        for (index, tag) in tags.prefix(5).enumerated() {
            let color = tag.color > 0 && tag.color < colors.count ? colors[tag.color] : NSColor.tertiaryLabelColor
            text.append(NSAttributedString(string: tag.color == 0 ? "○" : "●", attributes: [
                .font: NSFont.systemFont(ofSize: size + 1),
                .foregroundColor: color,
                .kern: index < min(tags.count, 5) - 1 ? -3 : 0
            ]))
        }
        return text
    }

    // MARK: - Rendering

    enum Row {
        case group(String)
        case item(FileItem)
    }

    var rows: [Row] { rowCache }

    private func makeRows() -> [Row] {
        guard model.settings.group != .none else {
            return model.displayItems.map(Row.item)
        }
        return model.groupedItems.flatMap { group -> [Row] in
            [.group(group.title)] + group.items.map(Row.item)
        }
    }

    private func makeIconSections() -> [(title: String, items: [FileItem])] {
        if model.settings.group == .none {
            return [("", model.displayItems)]
        }
        return model.groupedItems.map { ($0.title, $0.items) }
    }

    private func reloadView() {
        // Reloading the list would close a name being edited (a folder
        // watcher reload, say, right after New File); it waits until then.
        if reloadBlockedByRename { return }
        let resultsMode = model.isSearchResults
        let virtualLocation = model.isRemote || model.isArchive
        pathHeight?.constant = resultsMode ? 0 : 24
        if isEditingPath, resultsMode || virtualLocation {
            endPathEditing(commit: false, refocus: false)
        }
        pathControl.isHidden = resultsMode || virtualLocation || isEditingPath
        remotePathLabel.isHidden = !virtualLocation
        if model.isRemote {
            remotePathLabel.stringValue = model.directory.absoluteString
            remotePathLabel.toolTip = model.directory.absoluteString
        } else if model.isArchive, let archiveProvider {
            let relative = archiveProvider.relativePath(for: model.directory)
            let text = relative.isEmpty
                ? archiveProvider.displayName
                : "\(archiveProvider.displayName) / \(relative)"
            remotePathLabel.stringValue = text
            remotePathLabel.toolTip = text
        }
        searchOptionsButton.isHidden = resultsMode || virtualLocation
        updateAdvancedSearchLink()
        updateNavigation()
        if !resultsMode, !model.isRemote {
            pathControl.url = model.directory
        }
        tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("path"))?.isHidden = !resultsMode
        searchField.placeholderString = String(
            format: NSLocalizedString("Search in “%@”", comment: "Search field placeholder; %@ is the folder name"),
            model.directory.lastPathComponent
        )
        if model.searchQuery.isEmpty, searchField.currentEditor() == nil {
            searchField.stringValue = ""
        }

        let directoryChanged = lastListingDirectory != model.directory
        if directoryChanged {
            if let previous = lastListingDirectory {
                // Marks end with the folder, as in Total Commander; the
                // cursor comes back.
                rememberedSelections[previous] = usesMarks ? (cursorURL.map { [$0] } ?? []) : selectedURLCache
            }
            clearMarkState()
            lastListingDirectory = model.directory
            pendingSelectionDirectory = model.directory
        }

        rowCache = makeRows()
        iconSectionCache = makeIconSections()

        let iconMode = model.settings.mode == .icon
        scrollView.isHidden = iconMode
        iconScrollView.isHidden = !iconMode

        tableView.reloadData()
        collectionView.reloadData()

        var selection: Set<URL> = []
        var shouldScroll = directoryChanged
        if pendingSelectionDirectory == model.directory {
            let items = model.displayItems
            if !items.isEmpty {
                let remembered = listed(rememberedSelections[model.directory] ?? [], in: items)
                if remembered.isEmpty {
                    selection = items.first.map { [$0.url] } ?? []
                } else {
                    selection = remembered
                }
                pendingSelectionDirectory = nil
                shouldScroll = true
            }
        } else {
            selection = selectedURLCache
        }
        if usesMarks, marksAreCurrent, !directoryChanged, pendingSelectionDirectory == nil, !shouldScroll {
            restoreMarks()
        } else {
            applySelection(selection, scroll: shouldScroll)
        }

        // A new file waits for its listing, then opens its name for editing.
        if let url = pendingInlineRename, model.displayItems.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            pendingInlineRename = nil
            applySelection([url], scroll: true)
            selectedURLCache = [url]
            DispatchQueue.main.async { [weak self] in
                guard let self, self.usesMarks ? self.cursorURL == url : self.selectedURLCache == [url] else { return }
                let list: NSView = self.model.settings.mode == .icon ? self.collectionView : self.tableView
                self.view.window?.makeFirstResponder(list)
                // The new row must be on screen before its name can be edited.
                list.layoutSubtreeIfNeeded()
                self.renameAction()
            }
        }

        if gitDirectory != model.directory {
            gitDirectory = model.directory
            gitSnapshot = nil
        }
        updateStatus()
        updateProgress()
        syncSortDescriptors()
        refreshGitStatus()
        calculateFolderSizesAutomatically()
        #if DEBUG
        logListingTiming()
        #endif
    }

    #if DEBUG
    private var lastTimedLoad = Date.distantPast

    /// Test runs: how long a folder took from being asked for until its
    /// list was built, and until the window had drawn it.
    private func logListingTiming() {
        guard TestWindowPlacement.isActive, !model.isLoading, model.loadStartedAt != lastTimedLoad else { return }
        let started = model.loadStartedAt
        lastTimedLoad = started
        let path = model.directory.path
        let count = model.items.count
        let built = Date().timeIntervalSince(started)
        DispatchQueue.main.async { [weak self] in
            self?.view.window?.displayIfNeeded()
            let shown = Date().timeIntervalSince(started)
            ScriptedDialogAnswers.log(String(format: "[timing] items=%d built=%.0fms shown=%.0fms %@", count, built * 1000, shown * 1000, path))
        }
    }
    #endif

    /// With automatic folder sizes on, sizes every folder of a newly opened
    /// listing in the background, one after another. Earlier results stay on
    /// screen until fresh ones arrive; leaving the folder stops the work.
    private func calculateFolderSizesAutomatically() {
        guard FolderSizer.isAutomatic,
              model.directory.isFileURL, !model.isRemote, !model.isArchive, !model.isSearchResults,
              !model.isLoading else { return }
        if autoSizedDirectory != model.directory {
            isNetworkOrCloudDirectory = FolderSizer.isNetworkOrCloud(model.directory)
        }
        if isNetworkOrCloudDirectory, !FolderSizer.isAutomaticForRemote {
            autoSizedDirectory = model.directory
            autoSizeCancel?.cancel()
            return
        }
        guard autoSizedDirectory != model.directory else {
            // Same folder: only size folders that appeared since.
            let missing = model.displayItems.filter { $0.isDirectory && folderSizes[$0.url] == nil && !pendingFolderSizes.contains($0.url) }
            if !missing.isEmpty { startAutomaticSizing(missing.map(\.url)) }
            return
        }
        autoSizedDirectory = model.directory
        autoSizeCancel?.cancel()
        pendingFolderSizes.removeAll()
        let folders = model.displayItems.filter(\.isDirectory).map(\.url)
        guard !folders.isEmpty else { return }
        startAutomaticSizing(folders)
    }

    private func startAutomaticSizing(_ urls: [URL]) {
        let cancel = autoSizeCancel.flatMap { $0.isCancelled ? nil : $0 } ?? FolderSizer.CancelFlag()
        autoSizeCancel = cancel
        let directory = model.directory
        let skipsRemote = !FolderSizer.isAutomaticForRemote
        for url in urls where folderSizes[url] == nil {
            pendingFolderSizes.insert(url)
        }
        reloadRows(containing: Set(urls))
        Task { [weak self] in
            for url in urls {
                guard let self, !cancel.isCancelled, self.model.directory == directory else { return }
                let size = await FolderSizer.size(of: url, cancel: cancel, skippingNetworkAndCloud: skipsRemote)
                guard !cancel.isCancelled else { return }
                self.pendingFolderSizes.remove(url)
                if let size { self.folderSizes[url] = size }
                self.reloadRows(containing: [url])
            }
            self?.updateStatus()
        }
    }

    /// Turns automatic folder sizes on or off for this pane's listing.
    public func automaticFolderSizesChanged() {
        autoSizedDirectory = nil
        if FolderSizer.isAutomatic {
            calculateFolderSizesAutomatically()
        } else {
            autoSizeCancel?.cancel()
            pendingFolderSizes.removeAll()
            reloadListKeepingSelection()
        }
    }

    /// Applies one selection to both list and icon views. Remembering the URLs
    /// keeps the cursor stable across refreshes, sorting and view-mode changes.
    /// Opens the folder that holds `url` and selects it, without taking focus.
    public func reveal(_ url: URL) {
        reveal([url], in: url.deletingLastPathComponent())
    }

    /// The same for several files of one folder.
    public func reveal(_ urls: Set<URL>, in parent: URL) {
        // Remembered for when the listing arrives (a new tab is still loading).
        rememberedSelections[parent.standardizedFileURL] = urls
        rememberedSelections[parent] = urls
        if parent.standardizedFileURL == model.directory.standardizedFileURL {
            applySelection(listed(urls, in: model.displayItems), scroll: true)
            // applySelection is quiet; the preview should follow.
            onSelectionChanged?()
        } else {
            model.navigate(to: parent)
        }
    }

    /// The files as the listing names them: a path from outside may be
    /// written another way (/tmp for /private/tmp).
    private func listed(_ urls: Set<URL>, in items: [FileItem]) -> Set<URL> {
        guard !urls.isEmpty else { return [] }
        let exact = Set(items.lazy.map(\.url).filter(urls.contains))
        guard exact.isEmpty else { return exact }
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        return Set(items.lazy.map(\.url).filter { $0.isFileURL && paths.contains($0.standardizedFileURL.path) })
    }

    func rememberSelection(_ urls: Set<URL>) { selectedURLCache = urls }

    func applySelection(_ urls: Set<URL>, scroll: Bool) {
        if usesMarks {
            placeSelection(urls, scroll: scroll)
            return
        }
        marksAreCurrent = false
        isRestoringSelection = true
        defer { isRestoringSelection = false }
        selectedURLCache = urls

        var indexes = IndexSet()
        var firstRow: Int?
        for (index, row) in rows.enumerated() {
            if case .item(let item) = row, urls.contains(item.url) {
                indexes.insert(index)
                if firstRow == nil { firstRow = index }
            }
        }
        tableView.selectRowIndexes(indexes, byExtendingSelection: false)
        if scroll, let firstRow {
            tableView.scrollRowToVisible(firstRow)
        }

        var paths = Set<IndexPath>()
        var firstPath: IndexPath?
        for (section, group) in iconSections.enumerated() {
            for (index, item) in group.items.enumerated() where urls.contains(item.url) {
                let path = IndexPath(item: index, section: section)
                paths.insert(path)
                if firstPath == nil { firstPath = path }
            }
        }
        // selectItems(at:) only adds to the selection; the tiles that are
        // no longer selected have to go too, as in the list.
        collectionView.selectionIndexPaths = paths
        if scroll, let firstPath {
            collectionView.scrollToItems(at: [firstPath], scrollPosition: .nearestHorizontalEdge)
        }
    }

    // MARK: - Folder sizes

    /// Calculates recursive sizes for the selected folders, or for every
    /// folder in the listing when nothing is selected.
    public func calculateFolderSizes() {
        guard model.directory.isFileURL,
              !model.isRemote,
              !model.isArchive,
              !model.isSearchResults else {
            NSSound.beep()
            return
        }

        // Nothing marked means every folder, as in Total Commander, not the
        // one the cursor happens to be on.
        let selection = usesMarks && markedRows.isEmpty ? [] : selectedItems
        let folders: [FileItem]
        if selection.isEmpty {
            folders = model.displayItems.filter(\.isDirectory)
        } else {
            folders = selection.filter(\.isDirectory)
        }
        guard !folders.isEmpty else {
            NSSound.beep()
            return
        }

        let urls = folders.map(\.url)
        let token = UUID()
        folderSizeToken = token
        pendingFolderSizes.removeAll()
        for url in urls {
            folderSizes.removeValue(forKey: url)
            pendingFolderSizes.insert(url)
        }
        reloadRows(containing: Set(urls))
        updateStatus()

        Task { [weak self] in
            guard let self else { return }
            for url in urls {
                let size = await FolderSizer.size(of: url)
                guard self.folderSizeToken == token else { return }
                self.pendingFolderSizes.remove(url)
                if let size {
                    self.folderSizes[url] = size
                }
                self.reloadRows(containing: [url])
            }
            self.updateStatus()
        }
    }

    private func reloadRows(containing urls: Set<URL>) {
        guard !urls.isEmpty, !reloadBlockedByRename else { return }
        var indexes = IndexSet()
        for (index, row) in rows.enumerated() {
            if case .item(let item) = row, urls.contains(item.url) {
                indexes.insert(index)
            }
        }
        guard !indexes.isEmpty else { return }
        tableView.reloadData(
            forRowIndexes: indexes,
            columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
        )
    }

    // MARK: - Appearance

    /// Applies the theme's row colors. Window appearance is set once by the
    /// window controller, so every pane and sheet follows it together.
    /// Sets the list text size; row height and file icons scale with it.
    public func applyListTextSize(_ size: Int) {
        listTextSize = CGFloat(size)
        tableView.rowHeight = (22 * listTextSize / CGFloat(ListTextSize.standard)).rounded()
        reloadListKeepingSelection()
    }

    /// The list text size and the magnification when the current pinch
    /// began; nil between pinches.
    private var listPinch: (start: Int, scale: Double)?

    /// Pinching on the trackpad over the list sizes its text, as ⌘+ / ⌘−
    /// do, in every pane: the store tells the windows.
    private func zoomListText(magnify event: NSEvent) {
        let store = ListTextSizeStore.shared
        if event.phase.contains(.began) || listPinch == nil {
            listPinch = (store.current, 1)
        }
        guard var pinch = listPinch else { return }
        pinch.scale *= 1 + Double(event.magnification)
        listPinch = pinch
        store.set(ListTextSize.afterPinch(from: pinch.start, scale: pinch.scale))
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            listPinch = nil
        }
    }

    // MARK: - Icon size

    /// The pane shows icons, so ⌘+ / ⌘− / ⌘0 size the icons, not the list text.
    public var showsIcons: Bool { model.settings.mode == .icon }

    /// Tile layout for the global icon size.
    private var iconMetrics: IconSize.Metrics { IconSize.metrics(for: IconSizeStore.shared.current) }

    /// The metrics the icon view was last laid out with, to skip work when
    /// a zoom step does not change a whole point.
    private var appliedIconMetrics: IconSize.Metrics?

    /// The point under the pointer of the zoom gesture in this pane, kept
    /// in place while the size changes; nil zooms around the selection.
    private var pendingZoomAnchor: NSPoint?

    private func applyIconMetrics(to layout: NSCollectionViewFlowLayout) {
        let metrics = iconMetrics
        appliedIconMetrics = metrics
        layout.itemSize = NSSize(width: metrics.tileWidth, height: metrics.tileHeight)
        layout.minimumInteritemSpacing = CGFloat(metrics.interitemSpacing)
        layout.minimumLineSpacing = CGFloat(metrics.lineSpacing)
    }

    /// ⌥ and the scroll wheel, or two fingers on a trackpad: up makes the
    /// icons bigger, at the same rate the preview zooms.
    private func zoomIcons(scroll event: NSEvent) {
        let size = IconSize.afterScroll(
            IconSizeStore.shared.current,
            deltaY: Double(event.scrollingDeltaY),
            precise: event.hasPreciseScrollingDeltas
        )
        setIconSize(size, around: collectionView.convert(event.locationInWindow, from: nil))
    }

    /// Pinching on the trackpad.
    private func zoomIcons(magnify event: NSEvent) {
        let size = IconSize.afterMagnification(IconSizeStore.shared.current, magnification: Double(event.magnification))
        setIconSize(size, around: collectionView.convert(event.locationInWindow, from: nil))
    }

    private func setIconSize(_ size: Double, around point: NSPoint) {
        pendingZoomAnchor = point
        IconSizeStore.shared.set(size)
        pendingZoomAnchor = nil
    }

    /// Follows a new global icon size: the layout changes in place, without
    /// reloading the folder, and the visible tiles resize. The tile under
    /// the pointer (or the selection, or the first visible tile) stays
    /// where it was on screen.
    private func iconSizeDidChange() {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout,
              iconMetrics != appliedIconMetrics else { return }
        let anchor = iconScrollView.isHidden ? nil : iconZoomAnchor(at: pendingZoomAnchor)
        applyIconMetrics(to: layout)
        let metrics = iconMetrics
        for item in collectionView.visibleItems() {
            (item as? IconItemView)?.apply(metrics)
        }
        // A bigger size step needs sharper thumbnails.
        for path in collectionView.indexPathsForVisibleItems() {
            guard let tile = collectionView.item(at: path) as? IconItemView,
                  path.section < iconSections.count,
                  path.item < iconSections[path.section].items.count else { continue }
            loadThumbnail(for: iconSections[path.section].items[path.item], into: tile)
        }
        guard let anchor else { return }
        collectionView.layoutSubtreeIfNeeded()
        iconScrollView.layoutSubtreeIfNeeded()
        guard let frame = layout.layoutAttributesForItem(at: anchor.path)?.frame else { return }
        let clip = iconScrollView.contentView
        let y = frame.minY + anchor.fraction * frame.height - anchor.offset
        let wanted = NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        iconScrollView.reflectScrolledClipView(clip)
    }

    /// The tile to keep in place: its index path, the height within the
    /// tile (0 top, 1 bottom) of the anchor point, and that point's distance
    /// from the top of the visible area.
    private func iconZoomAnchor(at point: NSPoint?) -> (path: IndexPath, fraction: CGFloat, offset: CGFloat)? {
        let visible = collectionView.visibleRect
        let visiblePaths = collectionView.indexPathsForVisibleItems().sorted()
        func frame(_ path: IndexPath) -> NSRect? { collectionView.layoutAttributesForItem(at: path)?.frame }

        if let point, visible.contains(point) {
            // The tile under the pointer, or the nearest one beside it.
            let nearest = visiblePaths.compactMap { path in frame(path).map { (path, $0) } }
                .min { abs($0.1.midY - point.y) + abs($0.1.midX - point.x) < abs($1.1.midY - point.y) + abs($1.1.midX - point.x) }
            if let (path, tile) = nearest, tile.height > 0 {
                let fraction = min(max((point.y - tile.minY) / tile.height, 0), 1)
                return (path, fraction, tile.minY + fraction * tile.height - visible.minY)
            }
        }
        let selected = collectionView.selectionIndexPaths.sorted().first { path in
            frame(path)?.intersects(visible) == true
        }
        guard let path = selected ?? visiblePaths.first, let tile = frame(path) else { return nil }
        return (path, 0.5, tile.midY - visible.minY)
    }

    #if DEBUG
    /// Test runs: drags with the middle mouse button over the shown list or
    /// icons, `distance` points up the screen, through the event queue as a
    /// real drag goes. `done` gets how far the content scrolled.
    public func testMiddleDrag(by distance: CGFloat, done: @escaping (_ moved: CGFloat, _ dragged: CGFloat) -> Void) {
        let scroll = model.settings.mode == .icon ? iconScrollView : scrollView
        guard let window = view.window else { return done(0, distance) }
        // The events pass through screen coordinates; on a display with a
        // scale of its own they come back a little off, so the distance
        // the app is really handed is measured here.
        var first: CGFloat?
        var last: CGFloat = 0
        let start = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        let before = scroll.contentView.bounds.origin.y
        let steps: [(NSEvent.EventType, CGFloat)] = [(.otherMouseDown, 0), (.otherMouseDragged, distance / 2), (.otherMouseDragged, distance), (.otherMouseUp, distance)]
        for (type, offset) in steps {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: start.x, y: start.y + offset), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ), let middle = event.cgEvent else { continue }
            middle.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            if let posted = NSEvent(cgEvent: middle) {
                if first == nil { first = posted.locationInWindow.y }
                last = posted.locationInWindow.y
                NSApp.postEvent(posted, atStart: false)
            }
        }
        let dragged = last - (first ?? last)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            done(scroll.contentView.bounds.origin.y - before, dragged)
        }
    }

    /// Test runs: the tile size the icon view lays out, and whether the
    /// first selected tile is in view.
    public var testIconLayout: (tile: NSSize, selectionVisible: Bool) {
        let tile = (collectionView.collectionViewLayout as? NSCollectionViewFlowLayout)?.itemSize ?? .zero
        let visible = collectionView.selectionIndexPaths.sorted().first.flatMap { path in
            collectionView.layoutAttributesForItem(at: path)?.frame
        }.map { collectionView.visibleRect.intersects($0) } ?? false
        return (tile, visible)
    }

    /// Test runs: renames the selected item in place as a slow click does,
    /// with its row drawn as selected in the active list (white text), ends
    /// the edit the way `end` says (`escape`, `return`, or `click`: another
    /// row is clicked), and answers with the color the name is then drawn
    /// in on its unselected row and the color it should have.
    public func testRenameColor(end: String) -> (shown: NSColor?, expected: NSColor)? {
        guard model.settings.mode == .list, let item = focusedItem,
              let field = nameField(for: item), let cellView = field.superview as? NSTableCellView else { return nil }
        let row = tableView.selectedRow
        // A test window need not be the key window; draw the row as the
        // active list's selection, as on screen.
        cellView.backgroundStyle = .emphasized
        renameAction()
        guard inlineRename.isEditing else { return nil }
        switch end {
        case "escape": inlineRename.end(commit: false)
        case "return": inlineRename.end(commit: true)
        default:
            // A click on another row: the list takes the focus, which ends
            // the edit, then that row is selected.
            view.window?.makeFirstResponder(tableView)
            let other = row == 0 ? 1 : 0
            tableView.selectRowIndexes([other], byExtendingSelection: false)
        }
        cellView.backgroundStyle = .normal
        let text = field.attributedStringValue
        let shown = text.length > 0 ? text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : field.textColor
        return (shown, item.isHidden ? .secondaryLabelColor : .labelColor)
    }
    #endif

    /// One step bigger (step > 0), smaller (< 0) or back to the standard
    /// size (0), for ⌘+ / ⌘− / ⌘0 while the active pane shows icons.
    public static func stepIconSize(_ step: Int) {
        let store = IconSizeStore.shared
        switch step {
        case 1...: store.set(IconSize.bigger(than: store.current))
        case ..<0: store.set(IconSize.smaller(than: store.current))
        default: store.set(IconSize.standard)
        }
    }

    public func applyTheme(_ theme: Theme) {
        self.theme = theme
        let background = theme.backgroundColor ?? .controlBackgroundColor
        tableView.backgroundColor = background
        scrollView.backgroundColor = background
        tableView.usesAlternatingRowBackgroundColors = theme.alternateBackground == nil
        tableView.themeStripes = theme.alternateBackgroundColor.map { (background, $0) }
        iconScrollView.backgroundColor = background
        collectionView.backgroundColors = [background]
        collectionView.reloadData()
        reloadListKeepingSelection()
    }

    /// Redraws every row. AppKit forgets the selection when it reloads.
    private func reloadListKeepingSelection() {
        tableView.reloadData()
        restoreSelection()
    }

    private func restoreSelection() {
        if usesMarks, marksAreCurrent {
            restoreMarks()
        } else {
            applySelection(selectedURLCache, scroll: false)
        }
    }

    // MARK: - Git

    public var currentGitSnapshot: GitSnapshot? { gitSnapshot }

    /// Repository-relative paths for the selected items, used by Git commands.
    public func repositoryRelativePaths(for items: [FileItem]) -> [String] {
        guard let snapshot = gitSnapshot else { return [] }
        return items.compactMap { snapshot.relativePath(of: $0.url) }.filter { !$0.isEmpty }
    }

    public func gitStatus(for item: FileItem) -> GitStatusEntry? {
        guard let snapshot = gitSnapshot,
              let path = snapshot.relativePath(of: item.url) else { return nil }
        return snapshot.status(forPath: path)
    }

    /// Re-reads `git status` for the current folder. Safe to call after any
    /// change; stale results are dropped by the token check.
    public func refreshGitStatus() {
        guard model.directory.isFileURL,
              !model.isRemote,
              !model.isArchive,
              !model.isSearchResults else {
            if gitSnapshot != nil {
                gitSnapshot = nil
                reloadRowsPreservingSelection()
            }
            return
        }
        let directory = model.directory
        let token = UUID()
        gitRefreshToken = token
        Task { [weak self] in
            let root = await GitClient.repositoryRoot(containing: directory)
            var snapshot: GitSnapshot?
            if let root {
                snapshot = try? await GitClient.snapshot(at: root)
            }
            guard let self, self.gitRefreshToken == token else { return }
            self.gitSnapshot = snapshot
            self.reloadRowsPreservingSelection()
        }
    }

    /// Reloads the badge-bearing cells without losing the cursor.
    private func reloadRowsPreservingSelection() {
        guard !reloadBlockedByRename else { return }
        tableView.reloadData()
        if model.settings.mode == .icon {
            collectionView.reloadData()
        }
        restoreSelection()
        updateStatus()
    }

    private func gitBadgeColor(for entry: GitStatusEntry) -> NSColor {
        if entry.isAggregate { return .tertiaryLabelColor }
        if entry.isConflicted { return .systemRed }
        if entry.isUntracked { return .systemGreen }
        if entry.hasUnstagedChanges { return .systemOrange }
        return .systemBlue
    }

    /// Sections shown by the icon view: grouping applies there too.
    var iconSections: [(title: String, items: [FileItem])] { iconSectionCache }

    private func updateProgress() {
        if model.isLoading {
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
        }
    }

    func updateStatus() {
        onSelectionChanged?()
        let resultsMode = model.isSearchResults
        let count = model.displayItems.count
        let selected = usesMarks ? markedRows.count
            : showsIcons ? collectionView.selectionIndexPaths.count : tableView.selectedRowIndexes.count
        var text: String
        if resultsMode {
            text = count == 1
                ? NSLocalizedString("1 result", comment: "Status bar, search results")
                : String(format: NSLocalizedString("%@ results", comment: "Status bar, search results; %@ is a formatted number"), Self.number(count))
        } else if model.searchQuery.isEmpty {
            text = Self.itemCountText(count)
        } else {
            text = String(
                format: NSLocalizedString("%1$@ of %2$@ items", comment: "Status bar while filtering; formatted numbers"),
                Self.number(count),
                Self.number(model.items.count)
            )
        }
        if selected > 0, !resultsMode {
            text = String(
                format: NSLocalizedString("%1$@ of %2$@ selected", comment: "Status bar selection count; formatted numbers"),
                Self.number(selected),
                Self.number(count)
            )
            if let size = selectedSizeText() {
                text += " (\(size))"
            }
        } else if selected > 0 {
            text += ", " + String(format: NSLocalizedString("%@ selected", comment: "Status bar selection count; %@ is a formatted number"), Self.number(selected))
        }
        if let gitSnapshot, !resultsMode {
            text = "\(gitSnapshot.summaryText) — " + text
        }
        if let free = availableCapacity() {
            text += ", " + String(format: NSLocalizedString("%@ available", comment: "Status bar free disk space; %@ is a size"), Formatting.size(free))
        }
        statusLabel.stringValue = text
    }

    /// Combined size of the selection, as shown in parentheses in the status
    /// bar. Folder sizes count once calculated with Calculate Folder Size.
    private func selectedSizeText() -> String? {
        let items = selectedItems
        guard !items.isEmpty else { return nil }
        var total: Int64 = 0
        var known = false
        for item in items {
            if item.isDirectory {
                if let size = folderSizes[item.url] {
                    total += size
                    known = true
                }
            } else if let size = item.size {
                total += size
                known = true
            }
        }
        guard known else { return nil }
        return Formatting.size(total)
    }

    private static func number(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    private static func itemCountText(_ count: Int) -> String {
        count == 1
            ? NSLocalizedString("1 item", comment: "Status bar item count")
            : String(format: NSLocalizedString("%@ items", comment: "Status bar item count; %@ is a formatted number"), number(count))
    }

    /// Free space of the shown folder's volume. Asking a network share can
    /// take a second, so the answer is fetched in the background and the
    /// last one is shown meanwhile; it is asked again at most every few
    /// seconds.
    private func availableCapacity() -> Int64? {
        let directory = model.directory
        guard directory.isFileURL else { return nil }
        let cached = capacityCache
        if cached?.directory != directory || Date().timeIntervalSince(cached?.asked ?? .distantPast) > 5 {
            capacityCache = (directory, Date(), cached?.directory == directory ? cached?.free : nil)
            Task { [weak self] in
                let free = await Task.detached(priority: .utility) {
                    (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                        .volumeAvailableCapacityForImportantUsage
                }.value
                guard let self, self.model.directory == directory else { return }
                let changed = self.capacityCache?.free != free
                self.capacityCache = (directory, self.capacityCache?.asked ?? Date(), free)
                if changed { self.updateStatus() }
            }
        }
        return capacityCache?.directory == directory ? capacityCache?.free : nil
    }

    private var capacityCache: (directory: URL, asked: Date, free: Int64?)?

    private func syncSortDescriptors() {
        let descriptor = NSSortDescriptor(
            key: model.settings.sort.key.rawValue,
            ascending: model.settings.sort.ascending
        )
        if tableView.sortDescriptors.first != descriptor {
            tableView.sortDescriptors = [descriptor]
        }
    }

    private func icon(for item: FileItem) -> NSImage {
        let key = item.contentTypeIdentifier ?? (item.isDirectory ? "folder" : "file")
        if let cached = iconCache[key] { return cached }
        let image: NSImage
        if item.isDirectory {
            image = NSWorkspace.shared.icon(for: .folder)
        } else if let type = item.contentTypeIdentifier.flatMap(UTType.init) {
            image = NSWorkspace.shared.icon(for: type)
        } else {
            image = NSWorkspace.shared.icon(for: .data)
        }
        image.size = NSSize(width: 16, height: 16)
        iconCache[key] = image
        return image
    }

    private func presentListingError(_ error: Error) {
        // The folder shown here is gone (deleted, renamed, or a temporary
        // transfer folder that finished): go up to the nearest one that
        // still exists, as Finder does, instead of an error.
        if let providerError = error as? FileProviderError,
           case .notFound(let missing) = providerError, missing.isFileURL {
            var parent = missing.deletingLastPathComponent()
            while parent.path != "/", !FileManager.default.fileExists(atPath: parent.path) {
                parent = parent.deletingLastPathComponent()
            }
            if parent.standardizedFileURL != missing.standardizedFileURL {
                model.navigate(to: parent, addToHistory: false)
                return
            }
        }
        present(error: error, title: NSLocalizedString("Can’t open folder", comment: "Alert title"))
    }

    private func present(error: Error) {
        present(error: error, title: NSLocalizedString("The operation failed", comment: "Alert title"))
    }

    /// Shows an alert; permission failures offer a jump to Full Disk Access.
    private func present(error: Error, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))

        if Self.isPermissionDenied(error) {
            alert.messageText = NSLocalizedString("Permission denied", comment: "Alert title")
            alert.informativeText = error.localizedDescription + "\n\n" + NSLocalizedString(
                "If this folder is protected, grant Gubu access in System Settings ▸ Privacy & Security ▸ Full Disk Access, then try again.",
                comment: "Permission denied alert explanation"
            )
            alert.buttons.first?.title = NSLocalizedString("Open System Settings", comment: "Alert button")
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))

            let openSettings = {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            }
            if let window = view.window {
                alert.beginSheetModal(for: window) { response in
                    if response == .alertFirstButtonReturn { openSettings() }
                }
            } else if alert.runModal() == .alertFirstButtonReturn {
                openSettings()
            }
            return
        }

        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private static func isPermissionDenied(_ error: Error) -> Bool {
        if let providerError = error as? FileProviderError, case .permissionDenied = providerError {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileReadNoPermissionError
                || nsError.code == NSFileWriteNoPermissionError
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(EPERM) || nsError.code == Int(EACCES)
        }
        return false
    }

    // MARK: - Selection

    /// Adds the items whose names match `pattern` to the selection, or
    /// takes them out of it. Returns how many items matched.
    @discardableResult
    public func selectItems(matching pattern: SelectionPattern, adding: Bool, includeFolders: Bool) -> Int {
        let all = rows.compactMap { row -> FileItem? in
            if case .item(let item) = row { return item }
            return nil
        }
        let matched = Set(all.filter { (includeFolders || !$0.isDirectory) && pattern.matches($0.name) }.map(\.url))
        var urls = usesMarks ? markedURLs : Set(selectedItems.map(\.url))
        if adding {
            urls.formUnion(matched)
        } else {
            urls.subtract(matched)
        }
        if usesMarks { setMarks(urls) } else { applySelection(urls, scroll: adding && !matched.isEmpty) }
        updateStatus()
        activate()
        return matched.count
    }

    /// Selects what was not selected and the other way round.
    /// `filesOnly` leaves folders as they are, selected or not.
    public func invertSelection(filesOnly: Bool = false) {
        let all = rows.compactMap { row -> URL? in
            if case .item(let item) = row, !filesOnly || !item.isDirectory { return item.url }
            return nil
        }
        if usesMarks {
            setMarks(Set(all).symmetricDifference(markedURLs))
        } else {
            applySelection(Set(all).symmetricDifference(selectedItems.map(\.url)), scroll: false)
        }
        updateStatus()
        activate()
    }

    /// Whether the selection can go to AirDrop, Mail and the like: files
    /// on this Mac.
    public var canShareSelection: Bool {
        !model.isRemote && !model.isArchive && !selectedItems.isEmpty && selectedItems.allSatisfy { $0.url.isFileURL }
    }

    /// Opens the system's share menu for the selection, at its first item.
    @objc func shareAction() {
        guard canShareSelection else { NSSound.beep(); return }
        let picker = NSSharingServicePicker(items: selectedItems.map(\.url))
        if model.settings.mode == .icon, let path = collectionView.selectionIndexPaths.sorted().first,
           let frame = collectionView.layoutAttributesForItem(at: path)?.frame {
            picker.show(relativeTo: frame.intersection(collectionView.visibleRect), of: collectionView, preferredEdge: .maxY)
        } else if tableView.selectedRow >= 0 {
            let row = tableView.rect(ofRow: tableView.selectedRow).intersection(tableView.visibleRect)
            picker.show(relativeTo: row.isEmpty ? tableView.visibleRect : row, of: tableView, preferredEdge: .maxY)
        } else {
            picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        }
    }
    public func performShare() { shareAction() }

    public var selectedItems: [FileItem] {
        if showsIcons, !usesMarks {
            let sections = iconSections
            return collectionView.selectionIndexPaths.sorted().compactMap { indexPath -> FileItem? in
                guard indexPath.section < sections.count,
                      indexPath.item < sections[indexPath.section].items.count else { return nil }
                return sections[indexPath.section].items[indexPath.item]
            }
        }
        let rows = self.rows
        return actionRows.compactMap { index in
            guard index < rows.count, case .item(let item) = rows[index] else { return nil }
            return item
        }
    }

    public var focusedItem: FileItem? {
        if showsIcons, !usesMarks {
            return selectedItems.first
        }
        if let contextRows, contextRows.isEmpty { return nil }
        let row = tableView.selectedRow >= 0 ? tableView.selectedRow : tableView.clickedRow
        let rows = self.rows
        guard row >= 0, row < rows.count, case .item(let item) = rows[row] else { return nil }
        return item
    }

    /// Shows whether this side's preview area is open.
    public func setPreviewButtonState(_ open: Bool) {
        let symbol = open ? "rectangle.bottomhalf.filled" : "rectangle.bottomhalf.inset.filled"
        previewButton.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: NSLocalizedString("Preview Area", comment: "Status bar button")
        )
        previewButton.contentTintColor = open ? .gubuAccent : .secondaryLabelColor
        previewButton.toolTip = open
            ? NSLocalizedString("Hide the preview area of this side", comment: "Status bar button tooltip")
            : NSLocalizedString("Show the selected file as text at the bottom of this side", comment: "Status bar button tooltip")
    }

    @objc private func previewButtonPressed(_ sender: Any?) {
        activate()
        onTogglePreview?()
    }

    public func activate() {
        isActivePane = true
        view.window?.makeFirstResponder(model.settings.mode == .icon ? collectionView : tableView)
        onActivate?()
    }

    public func deactivate() {
        isActivePane = false
    }

    /// Redraws the cursor after the pane becomes active or inactive. Row views
    /// consult `showsSelection`; reloading the selected rows restores the
    /// emphasized text color AppKit drops while the cursor is hidden.
    private func refreshCursorAppearance() {
        tableView.enumerateAvailableRowViews { rowView, _ in
            (rowView as? ThemedRowView)?.showsSelection = self.isActivePane
            rowView.needsDisplay = true
        }
        let visibleRows = tableView.rows(in: tableView.visibleRect)
        guard !reloadBlockedByRename else { return }
        let visibleSelected = tableView.selectedRowIndexes.union(markedRows).intersection(
            IndexSet(integersIn: visibleRows.location..<(visibleRows.location + visibleRows.length))
        )
        if !visibleSelected.isEmpty {
            tableView.reloadData(
                forRowIndexes: visibleSelected,
                columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
            )
        }
        // Icons keep their selection; only the highlight follows the pane.
        for case let tile as IconItemView in collectionView.visibleItems() {
            tile.hidesSelection = !isActivePane
        }
    }

    // MARK: - Actions

    @objc private func pathControlClicked(_ sender: NSPathControl) {
        activate()
        guard let url = sender.clickedPathItem?.url else { return }
        openPathFolder(url, in: .forCurrentEvent)
    }

    /// A folder of the path bar: this pane goes there, or with ⌘ or ⌥ held
    /// it opens elsewhere.
    public func openPathFolder(_ url: URL, in destination: OpenDestination) {
        if openElsewhere(url, in: destination) { return }
        model.navigate(to: url)
    }

    /// Swaps the path bar for a text field holding the full path, selected,
    /// so it can be copied or overwritten at once.
    private func beginPathEditing() {
        guard !isEditingPath, !model.isRemote, !model.isArchive, !model.isSearchResults else { return }
        activate()
        isEditingPath = true
        pathEditField.stringValue = model.directory.path
        pathControl.isHidden = true
        pathEditField.isHidden = false
        view.window?.makeFirstResponder(pathEditField)
        pathEditField.currentEditor()?.selectAll(nil)
    }

    /// Leaves path editing. Committing goes to the typed folder (or a file's
    /// folder); an unknown path beeps and keeps the field open.
    private func endPathEditing(commit: Bool, refocus: Bool = true) {
        guard isEditingPath else { return }
        var destination: URL?
        if commit {
            let typed = pathEditField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty {
                let url = URL(fileURLWithPath: (typed as NSString).expandingTildeInPath)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                    NSSound.beep()
                    return
                }
                destination = isDirectory.boolValue ? url : url.deletingLastPathComponent()
            }
        }
        isEditingPath = false
        pathEditField.isHidden = true
        pathControl.isHidden = false
        if refocus {
            activate()
        }
        if let destination {
            model.navigate(to: destination)
        }
    }

    @objc private func tableDoubleClicked(_ sender: Any?) {
        activate()
        openDoubleClicked(row: tableView.clickedRow, in: .forCurrentEvent)
    }

    /// A double-click in the list. With ⌘ or ⌥ held it opens the row that
    /// was double-clicked: ⌘ toggled that row's selection with each of the
    /// two clicks, so the selection alone could name another item. The
    /// row is then the only one selected, so what opened is plain to see.
    func openDoubleClicked(row: Int, in destination: OpenDestination) {
        let rows = self.rows
        guard destination != .here, row >= 0, row < rows.count, case .item(let item) = rows[row] else {
            openSelection()
            return
        }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        open(item, in: destination)
    }

    private func collectionDoubleClicked(at point: NSPoint) {
        let destination = OpenDestination.forCurrentEvent
        if usesMarks {
            guard let row = collectionView.tilePath(at: point).flatMap(row(for:)), case .item(let item) = rows[row] else { return }
            placeCursor(row: row)
            activate()
            open(item, in: destination)
            return
        }
        if destination != .here, let indexPath = collectionView.indexPathForItem(at: point),
           indexPath.section < iconSections.count, indexPath.item < iconSections[indexPath.section].items.count {
            // As in the list: the tile double-clicked opens, alone selected.
            let item = iconSections[indexPath.section].items[indexPath.item]
            collectionView.selectionIndexPaths = [indexPath]
            selectedURLCache = [item.url]
            activate()
            open(item, in: destination)
            return
        }
        if let indexPath = collectionView.indexPathForItem(at: point),
           !collectionView.selectionIndexPaths.contains(indexPath) {
            collectionView.selectionIndexPaths = [indexPath]
            selectedURLCache = Set(selectedItems.map(\.url))
        }
        activate()
        openSelection()
    }

    @objc public func openSelection() {
        guard let item = focusedItem else { return }
        openItem(item)
    }

    /// The focused item opened with keys held, as ⌘↩, ⌥↩ and ⌥⌘↩ do.
    func openFocused(in destination: OpenDestination) {
        guard let item = focusedItem else { return }
        open(item, in: destination)
    }

    /// Opens an item with keys held: a folder goes where `destination`
    /// says. Files, archives and whatever a server or archive lists open
    /// as a plain open does.
    func open(_ item: FileItem, in destination: OpenDestination) {
        guard destination != .here, item.isBrowsableDirectory, !model.isRemote, !model.isArchive else {
            openItem(item)
            return
        }
        openFolder(item.url, in: destination)
    }

    /// The tooltips that name the keys for opening elsewhere; set again
    /// when the settings give a key another destination.
    private func applyOpenKeyTooltips() {
        pathControl.toolTip = OpenDestination.tip(NSLocalizedString("Click a folder to open it, or click the current folder to type a path", comment: "Tooltip of the path bar"))
        backButton.toolTip = OpenDestination.tip(NSLocalizedString("Go back. Hold or right-click for the folders before.", comment: "Toolbar item tooltip"))
        forwardButton.toolTip = OpenDestination.tip(NSLocalizedString("Go forward. Hold or right-click for the folders ahead.", comment: "Toolbar item tooltip"))
        upButton.toolTip = OpenDestination.tip(NSLocalizedString("Go to the enclosing folder", comment: "Toolbar item tooltip"))
    }

    /// Opens a local folder where `destination` says: here, a new tab on
    /// this side, the other pane, or a new tab there. In Single Pane mode
    /// the other side's choices open on this side.
    public func openFolder(_ url: URL, in destination: OpenDestination) {
        let hasOtherPane = (view.window?.windowController as? OtherPaneAvailability)?.hasOtherPane ?? true
        switch destination.resolved(hasOtherPane: hasOtherPane) {
        case .here:
            if model.isSearchResults {
                onOpenSearchResultFolder?(url)
            } else {
                model.navigate(to: url)
            }
        case .newTab:
            onOpenInNewTab?(url)
        case .otherPane:
            NotificationCenter.default.post(name: .gubuOpenInOtherPane, object: self, userInfo: ["url": url])
        case .newTabInOtherPane:
            NotificationCenter.default.post(name: .gubuOpenInNewTabInOtherPane, object: self, userInfo: ["urls": [url]])
        }
    }

    /// A plain open: a folder here, a file in its app, an archive in a tab.
    private func openItem(_ item: FileItem) {
        if model.isRemote {
            if item.isBrowsableDirectory {
                model.navigate(to: item.url)
            } else {
                openRemoteItem(item)
            }
            return
        }
        if model.isArchive {
            if item.isBrowsableDirectory {
                model.navigate(to: item.url)
            } else {
                openArchiveItem(item)
            }
            return
        }
        if ArchiveFormat.detect(item.url) != nil, !ArchiveFormat.opensInSystem(item.url), model.directory.isFileURL {
            NotificationCenter.default.post(
                name: .gubuOpenArchive,
                object: self,
                userInfo: ["url": item.url]
            )
            return
        }
        if item.isBrowsableDirectory {
            if model.isSearchResults {
                onOpenSearchResultFolder?(item.url)
            } else {
                model.navigate(to: item.url)
                onOpenDirectory?(item.url)
            }
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    /// The magnifier: the filter bar opens with the cursor in it, or
    /// closes when it is open, as ⌘F does.
    @objc private func filterFromMenu(_ sender: Any?) {
        activate()
        beginSearch()
    }

    @objc private func advancedSearchFromMenu(_ sender: Any?) {
        guard !model.isSearchResults, !model.isRemote, !model.isArchive else { return }
        NotificationCenter.default.post(
            name: .gubuAdvancedSearch,
            object: self,
            userInfo: ["root": model.directory]
        )
    }

    /// Reveals the in-folder search field, or closes it when already open.
    public func beginSearch() {
        if searchVisible {
            endSearch()
            return
        }
        searchField.placeholderString = String(
            format: NSLocalizedString("Search in “%@”", comment: "Search field placeholder; %@ is the folder name"),
            model.directory.lastPathComponent
        )
        searchVisible = true
        searchField.isHidden = false
        // The case setting is shared: the last choice applies to every search.
        let caseSensitive = UserDefaults.standard.bool(forKey: Self.caseSensitiveKey)
        caseButton.state = caseSensitive ? .on : .off
        styleCaseButton()
        model.searchCaseSensitive = caseSensitive
        caseButton.isHidden = false
        searchBarHeight?.constant = 24
        updateAdvancedSearchLink()
        searchOptionsButton.contentTintColor = .controlAccentColor

        // The field editor consumes Escape before it reaches the pane, so the
        // search bar gets its own local monitor while it is open.
        searchKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            self?.endSearch()
            return nil
        }

        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    /// Hides the search field and restores the full listing.
    public func endSearch() {
        guard searchVisible || !model.searchQuery.isEmpty else { return }
        searchVisible = false
        if let monitor = searchKeyMonitor {
            NSEvent.removeMonitor(monitor)
            searchKeyMonitor = nil
        }
        searchField.stringValue = ""
        searchBarHeight?.constant = 0
        searchField.isHidden = true
        caseButton.isHidden = true
        updateAdvancedSearchLink()
        searchOptionsButton.contentTintColor = nil
        model.searchQuery = ""
        view.window?.makeFirstResponder(tableView)
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        model.searchQuery = sender.stringValue.trimmingCharacters(in: .whitespaces)
    }

    /// Shows (or dismisses) Quick Look for the current selection.
    public func performQuickLook() {
        if model.isRemote {
            quickLookRemoteSelection()
            return
        }
        if model.isArchive {
            quickLookArchiveSelection()
            return
        }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        QuickLookController.shared.present(urls)
    }

    private func openRemoteItem(_ item: FileItem) {
        guard let transfer = remoteTransfer else { NSSound.beep(); return }
        let target = remoteCacheURL(for: item)
        Task { [weak self] in
            do {
                if !FileManager.default.fileExists(atPath: target.path) {
                    try await transfer.download(item.url, to: target)
                }
                NSWorkspace.shared.open(target)
            } catch {
                self?.present(error: error)
            }
        }
    }

    private func quickLookRemoteSelection() {
        guard let transfer = remoteTransfer else { NSSound.beep(); return }
        let files = selectedItems.filter { !$0.isDirectory }
        guard !files.isEmpty else { NSSound.beep(); return }

        Task { [weak self] in
            guard let self else { return }
            var localURLs: [URL] = []
            for item in files {
                let target = self.remoteCacheURL(for: item)
                do {
                    if !FileManager.default.fileExists(atPath: target.path) {
                        try await transfer.download(item.url, to: target)
                    }
                    localURLs.append(target)
                } catch {
                    self.present(error: error)
                }
            }
            if !localURLs.isEmpty {
                QuickLookController.shared.present(localURLs)
            }
        }
    }

    private func archiveCacheURL(for item: FileItem) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let archiveName = (archiveProvider?.archiveURL.lastPathComponent ?? "archive")
            .replacingOccurrences(of: "/", with: "_")
        let relative = archiveProvider?.relativePath(for: item.url) ?? item.name
        var url = base
            .appendingPathComponent("Gubu", isDirectory: true)
            .appendingPathComponent("Archives", isDirectory: true)
            .appendingPathComponent(archiveName, isDirectory: true)
        for component in relative.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return url
    }

    private func openArchiveItem(_ item: FileItem) {
        guard let provider = archiveProvider else { NSSound.beep(); return }
        let target = archiveCacheURL(for: item)
        let relative = provider.relativePath(for: item.url)
        Task { [weak self] in
            do {
                if !FileManager.default.fileExists(atPath: target.path) {
                    try await provider.extract(relative, to: target)
                }
                NSWorkspace.shared.open(target)
            } catch {
                self?.present(error: error)
            }
        }
    }

    private func quickLookArchiveSelection() {
        guard let provider = archiveProvider else { NSSound.beep(); return }
        let files = selectedItems.filter { !$0.isDirectory }
        guard !files.isEmpty else { NSSound.beep(); return }

        Task { [weak self] in
            guard let self else { return }
            var localURLs: [URL] = []
            for item in files {
                let target = self.archiveCacheURL(for: item)
                do {
                    if !FileManager.default.fileExists(atPath: target.path) {
                        try await provider.extract(provider.relativePath(for: item.url), to: target)
                    }
                    localURLs.append(target)
                } catch {
                    self.present(error: error)
                }
            }
            if !localURLs.isEmpty {
                QuickLookController.shared.present(localURLs)
            }
        }
    }

    private func remoteCacheURL(for item: FileItem) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let host = (model.directory.host ?? "remote").replacingOccurrences(of: "/", with: "_")
        var url = base
            .appendingPathComponent("Gubu", isDirectory: true)
            .appendingPathComponent("Remote", isDirectory: true)
            .appendingPathComponent(host, isDirectory: true)
        for component in item.url.pathComponents where component != "/" && component != "." && component != ".." {
            url.appendPathComponent(component)
        }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return url
    }

    @objc func quickLookAction() {
        performQuickLook()
    }

    /// Opens the selected files in the configured editor (TextEdit by default).
    public func editSelection() {
        guard !model.isRemote, !model.isArchive else {
            NSSound.beep()
            return
        }
        let files = selectedItems.filter { !$0.isDirectory }
        guard !files.isEmpty else {
            NSSound.beep()
            return
        }
        let editorPath = EditorStore.shared.resolvedApplicationPath
        guard FileManager.default.fileExists(atPath: editorPath) else {
            present(
                error: NSError(
                    domain: "dev.gubu.editor",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            String(
                                format: NSLocalizedString("The configured editor “%@” could not be found.", comment: "Error; %@ is the editor name"),
                                EditorStore.shared.displayName
                            )
                    ]
                ),
                title: NSLocalizedString("Could not edit the selection", comment: "Alert title")
            )
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(
            files.map(\.url),
            withApplicationAt: URL(fileURLWithPath: editorPath),
            configuration: configuration
        ) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                self?.present(error: error, title: NSLocalizedString("Could not open the editor", comment: "Alert title"))
            }
        }
    }

    @objc func editSelectionAction() {
        editSelection()
    }

    /// What Copy Path and Get Info act on: the selection, or with nothing
    /// selected the folder shown, as in Finder (a right-click on empty
    /// space). Results lists, servers and archives are not a folder on disk.
    public var selectionOrFolderURLs: [URL] {
        let urls = selectedItems.map(\.url)
        if !urls.isEmpty { return urls }
        guard model.directory.isFileURL, !model.isRemote, !model.isArchive, !model.isSearchResults else { return [] }
        return [model.directory]
    }

    @objc func copyPathAction() {
        let urls = selectionOrFolderURLs
        guard !urls.isEmpty else { return }
        let text = urls.map(\.path).joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func getInfoAction() {
        let urls = selectionOrFolderURLs
        guard !urls.isEmpty else { return }
        NotificationCenter.default.post(
            name: .gubuGetInfo,
            object: self,
            userInfo: ["urls": urls]
        )
    }

    @objc func openWithApplication(_ sender: Any?) {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        guard let application = (sender as? NSMenuItem)?.representedObject as? URL,
              let url = focusedItem?.url else { return }
        OpenWithMenu.open(url, with: application)
    }

    @objc func alwaysOpenWithApplication(_ sender: Any?) {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        guard let application = (sender as? NSMenuItem)?.representedObject as? URL,
              let url = focusedItem?.url else { return }
        OpenWithMenu.alwaysOpen(url, with: application)
    }

    @objc func chooseAlwaysOpenWithApplication(_ sender: Any?) {
        chooseOpenWithApplication(always: true)
    }

    @objc func chooseOpenWithApplication(_ sender: Any?) {
        chooseOpenWithApplication(always: false)
    }

    private func chooseOpenWithApplication(always: Bool) {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        guard let url = focusedItem?.url else { return }
        let panel = NSOpenPanel()
        panel.message = String(
            format: NSLocalizedString("Choose an application to open “%@”.", comment: "Open panel message; %@ is the file name"),
            url.lastPathComponent
        )
        panel.prompt = NSLocalizedString("Open", comment: "Open panel button")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let application = panel.url else { return }
            if always {
                OpenWithMenu.alwaysOpen(url, with: application)
            } else {
                OpenWithMenu.open(url, with: application)
            }
        }
    }

    /// Shows how the selected folder's space is used, in the preview area.
    @objc func showTreemapAction() {
        guard !model.isRemote, !model.isArchive, let item = focusedItem, item.isDirectory else { NSSound.beep(); return }
        NotificationCenter.default.post(name: .gubuShowTreemap, object: self, userInfo: ["url": item.url])
    }

    @objc func openInOtherPane() {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        guard let item = focusedItem else { return }
        NotificationCenter.default.post(
            name: .gubuOpenInOtherPane,
            object: self,
            userInfo: item.isBrowsableDirectory
                ? ["url": item.url]
                // A file: its folder opens there with the file selected, so
                // the preview under that pane shows it.
                : ["url": item.url.deletingLastPathComponent(), "select": item.url]
        )
    }

    /// ⌥⌘T: the selection opens as new tabs in the other pane.
    @objc public func openInNewTabInOtherPane() {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let items = selectedItems.isEmpty ? (focusedItem.map { [$0] } ?? []) : selectedItems
        guard !items.isEmpty else { NSSound.beep(); return }
        NotificationCenter.default.post(
            name: .gubuOpenInNewTabInOtherPane,
            object: self,
            userInfo: ["urls": items.map(\.url)]
        )
    }

    /// Shows a folder or file just made at once and opens its name for
    /// editing; the full listing follows (it waits while the name is edited).
    private func showCreated(_ url: URL) {
        if let item = LocalFileProvider().item(at: url) {
            model.insertCreated(item)
        }
        model.reload()
    }

    @objc func newFolderAction() {
        guard !model.isSearchResults, !model.isArchive else {
            NSSound.beep()
            return
        }
        // Locally as in Finder: "New Folder" appears and is named in place.
        if !model.isRemote, model.directory.isFileURL {
            do {
                let url = try NewFolder.create(in: model.directory)
                onOperation?(FileOperationRecord(kind: .createDirectory, pairs: [.init(source: url, target: url)]))
                selectedURLCache = [url]
                pendingInlineRename = url
                showCreated(url)
            } catch {
                present(error: error, title: NSLocalizedString("Could not create the folder", comment: "Alert title"))
            }
            return
        }
        let operation = NewFolderOperation(
            in: model.directory,
            provider: model.isRemote ? model.fileProvider : LocalFileProvider(),
            isRemote: model.isRemote,
            questions: dialogs
        )
        guard operation.prepare() else { return }
        operation.onRecord = { self.onOperation?($0) }
        Task {
            if await operation.run() { model.reload() }
        }
    }

    /// An empty "New File.txt", named in place right away: "New File" is
    /// selected, ".txt" stays. Local folders only.
    @objc func newFileAction() {
        guard !model.isSearchResults, !model.isArchive, !model.isRemote, model.directory.isFileURL else {
            NSSound.beep()
            return
        }
        do {
            let url = try NewFile.create(in: model.directory)
            onOperation?(FileOperationRecord(kind: .createFile, pairs: [.init(source: url, target: url)]))
            selectedURLCache = [url]
            pendingInlineRename = url
            showCreated(url)
        } catch {
            present(error: error, title: NSLocalizedString("Could not create the file", comment: "Alert title"))
        }
    }

    @objc func renameAction() {
        guard !model.isArchive else { NSSound.beep(); return }
        guard let item = focusedItem else { return }
        // In place, as in Finder; the dialog only when the name can't be
        // shown for editing.
        if let field = nameField(for: item), field.window != nil {
            let list: NSResponder = model.settings.mode == .icon ? collectionView : tableView
            inlineRename.begin(on: field, name: item.name, isFolder: item.isDirectory, returnFocus: list) { [weak self] name in
                self?.rename(item, to: name)
            }
            return
        }
        let operation = RenameOperation(
            item: item,
            provider: model.isRemote ? model.fileProvider : LocalFileProvider(),
            isRemote: model.isRemote,
            questions: dialogs
        )
        guard operation.prepare() else { return }
        operation.onRecord = { self.onOperation?($0) }
        Task {
            guard await operation.run() else { return }
            if let destination = operation.destination {
                selectedURLCache = [destination]
                moveMark(from: item.url, to: destination)
            }
            model.reload()
        }
    }

    let inlineRename = InlineRenameEditor()
    /// A file just made by New File, named in place once it is listed.
    var pendingInlineRename: URL?
    /// A reload that came while a name was being edited.
    var reloadWaitsForRename = false

    /// True while a name is edited in place: reloading rows would close the
    /// field, so the reload is noted and done once editing ends.
    var reloadBlockedByRename: Bool {
        guard inlineRename.isEditing else { return false }
        reloadWaitsForRename = true
        return true
    }

    /// Renames after the name was typed in place.
    private func rename(_ item: FileItem, to name: String) {
        let operation = RenameOperation(
            item: item,
            provider: model.isRemote ? model.fileProvider : LocalFileProvider(),
            isRemote: model.isRemote,
            questions: dialogs
        )
        guard operation.prepare(newName: name) else { return }
        operation.onRecord = { [weak self] in self?.onOperation?($0) }
        Task { [weak self] in
            guard await operation.run(), let self else { return }
            // The renamed item stays selected, as in Finder.
            if let destination = operation.destination {
                self.selectedURLCache = [destination]
                self.moveMark(from: item.url, to: destination)
                // Shown under its new name at once; the listing follows.
                if !self.model.isRemote, let renamed = LocalFileProvider().item(at: destination) {
                    self.model.replaceRenamed(item.url, with: renamed)
                }
            }
            self.model.reload()
        }
    }

    /// The text field showing the selected item's name, scrolled into view,
    /// for renaming in place.
    private func nameField(for item: FileItem) -> NSTextField? {
        if model.settings.mode == .icon {
            guard let path = collectionView.selectionIndexPaths.first else { return nil }
            collectionView.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            return (collectionView.item(at: path) as? IconItemView)?.nameField
        }
        let row = tableView.selectedRow
        let column = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        guard row >= 0, column >= 0 else { return nil }
        tableView.scrollRowToVisible(row)
        return (tableView.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
    }

    /// Opens the batch rename sheet for the current selection.
    public func performBatchRename() {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }

        let controller = BatchRenameWindowController(urls: urls)
        batchRenameController = controller
        controller.onApply = { [weak self] pairs in
            guard let self, !pairs.isEmpty else { return }
            self.onOperation?(FileOperationRecord(kind: .rename, pairs: pairs))

            let title = pairs.count == 1
                ? String(format: NSLocalizedString("Batch Rename “%@”", comment: "Activity title; %@ is the item name"), pairs[0].source.lastPathComponent)
                : String(format: NSLocalizedString("Batch Rename %ld items", comment: "Activity title"), pairs.count)
            let id = ActivityLog.shared.begin(
                title: title,
                detail: String(format: NSLocalizedString("%ld items", comment: "Item count"), pairs.count)
            )
            ActivityLog.shared.finish(id, status: .completed)
            self.model.reload()
        }
        controller.onDismiss = { [weak self] in
            self?.batchRenameController = nil
        }
        controller.present(on: view.window)
    }

    @objc func batchRenameAction() {
        performBatchRename()
    }

    @objc func duplicateAction() {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        let operation = DuplicateOperation(items: items, questions: dialogs)
        operation.onRecord = { self.onOperation?($0) }
        operation.begin()
        Task {
            await operation.run()
            // Gone from the list at once; the new listing follows.
            model.removeGone(items.map(\.url))
            model.reload()
        }
    }

    /// Compresses the selection into a ZIP next to it.
    public func compressSelection() {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        let sources = items.map(\.url)
        let destination = ArchiveCreator.destination(for: sources, in: model.directory)
        let title = sources.count == 1
            ? String(format: NSLocalizedString("Compress “%@”", comment: "Activity title; %@ is the item name"), sources[0].lastPathComponent)
            : String(format: NSLocalizedString("Compress %ld items", comment: "Activity title"), sources.count)
        let activityID = ActivityLog.shared.begin(
            title: title,
            detail: sources.count == 1
                ? String(format: NSLocalizedString("1 item → “%@”", comment: "Activity detail; %@ is the archive name"), destination.lastPathComponent)
                : String(format: NSLocalizedString("%1$ld items → “%2$@”", comment: "Activity detail; count and archive name"), sources.count, destination.lastPathComponent)
        )

        Task {
            do {
                _ = try await ArchiveCreator().createArchive(containing: sources, to: destination)
                ActivityLog.shared.finish(activityID, status: .completed)
                model.reload()
            } catch {
                ActivityLog.shared.finish(activityID, status: .failed, message: error.localizedDescription)
                present(error: error)
            }
        }
    }

    @objc func compressAction() {
        compressSelection()
    }

    @objc func moveToTrashAction() { trashSelection(immediately: false) }

    /// Deletes the selection for good, past the Trash, after a yes.
    @objc func deleteImmediatelyAction() { trashSelection(immediately: true) }
    public func performDeleteImmediately() { deleteImmediatelyAction() }

    private func trashSelection(immediately: Bool) {
        guard !model.isArchive else { NSSound.beep(); return }
        let items = selectedItems
        guard !items.isEmpty else { return }

        if model.isRemote {
            deleteRemoteSelection(items)
            return
        }
        let operation = TrashOperation(items: items, immediately: immediately, questions: dialogs)
        guard operation.prepare() else { return }
        operation.onRecord = { self.onOperation?($0) }
        Task {
            await operation.run()
            model.reload()
        }
    }

    private func deleteRemoteSelection(_ items: [FileItem]) {
        let operation = RemoteDeleteOperation(items: items, in: model.directory, provider: model.fileProvider, questions: dialogs)
        guard operation.prepare() else { return }
        Task { [weak self] in
            await operation.run()
            self?.model.reload()
        }
    }

    /// Uploads local files/folders into `directory` on this remote pane.
    /// With `move`, the local items that arrived go to the Trash afterwards.
    public func uploadSelection(_ sources: [URL], to directory: URL? = nil, move: Bool = false, onFinish: (() -> Void)? = nil) {
        guard model.isRemote, let transfer = remoteTransfer else {
            NSSound.beep()
            return
        }
        let destination = directory ?? model.directory
        guard !sources.isEmpty else { return }

        let upload = RemoteUpload(sources: sources, to: destination, provider: model.fileProvider, transfer: transfer, questions: dialogs)
        upload.begin()
        Task { [weak self] in
            guard let self else { return }
            await upload.run()
            if move {
                for url in upload.succeeded {
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }
            self.model.reload()
            onFinish?()
        }
    }

    @objc func revealInFinderAction() {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let urls = selectedItems.map(\.url)
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func openInTerminalAction() {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let directory = selectedItems.first(where: { $0.isBrowsableDirectory })?.url ?? model.directory
        TerminalOpener.openFolder(directory) { [weak self] error in
            self?.present(error: error, title: NSLocalizedString("Could not open the terminal", comment: "Alert title"))
        }
    }

    /// The selected file, when it is one script or program to run.
    var runnableSelection: URL? {
        guard !model.isRemote, !model.isArchive, selectedItems.count == 1,
              let item = selectedItems.first, !item.isDirectory else { return nil }
        let url = item.url
        return TerminalSupport.isRunnable(url, isExecutable: FileManager.default.isExecutableFile(atPath: url.path)) ? url : nil
    }

    /// Runs the selected script in the chosen terminal, after asking.
    @objc func runInTerminalAction() {
        guard let url = runnableSelection,
              let command = TerminalSupport.runCommand(for: url, isExecutable: FileManager.default.isExecutableFile(atPath: url.path)) else {
            NSSound.beep()
            return
        }
        let settings = TerminalSettings.shared
        let terminal = TerminalOpener.current.canRunCommands ? TerminalOpener.current : TerminalSupport.appleTerminal
        if settings.confirmsRun {
            let alert = NSAlert()
            alert.messageText = String(format: NSLocalizedString("Run “%@” in %@?", comment: "Alert title; file name, terminal name"), url.lastPathComponent, terminal.name)
            alert.informativeText = NSLocalizedString("Scripts can change or delete files. Run only what you trust.", comment: "Run script alert text") + "\n\n" + command
            alert.addButton(withTitle: NSLocalizedString("Run", comment: "Alert button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = NSLocalizedString("Don't ask again", comment: "Alert checkbox")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { settings.confirmsRun = false }
        }
        TerminalOpener.run(command, in: url.deletingLastPathComponent()) { [weak self] error in
            self?.present(error: error, title: NSLocalizedString("Could not open the terminal", comment: "Alert title"))
        }
    }

    /// Extracts the selected archive entries into a local folder.
    public func extractSelection(to destination: URL) {
        guard model.isArchive, let provider = archiveProvider else {
            NSSound.beep()
            return
        }
        let items = selectedItems
        guard !items.isEmpty else { return }

        let operation = ArchiveEntryExtraction(items: items, from: provider, to: destination, questions: dialogs)
        operation.onRecord = { [weak self] in self?.onOperation?($0) }
        operation.begin()
        Task { [weak self] in
            guard self != nil else { return }
            await operation.run()
        }
    }

    /// Downloads the remote selection into a local folder (normally the other
    /// pane). Directories are walked with the same provider.
    public func downloadSelection(to destination: URL, move: Bool = false, onFinish: (() -> Void)? = nil) {
        download(selectedItems, to: destination, move: move, onFinish: onFinish)
    }

    /// Copies server items to a local folder. With `move`, the items that
    /// arrived are deleted on the server afterwards (only then is it undone
    /// by nothing, as a delete on a server always is).
    public func download(_ items: [FileItem], to destination: URL, move: Bool = false, onFinish: (() -> Void)? = nil) {
        guard model.isRemote, let transfer = remoteTransfer else {
            NSSound.beep()
            return
        }
        guard !items.isEmpty else { return }

        let download = RemoteDownload(items: items, to: destination, provider: model.fileProvider, transfer: transfer, questions: dialogs)
        if !move {
            download.onRecord = { [weak self] in self?.onOperation?($0) }
        }
        download.begin()
        let provider = model.fileProvider
        Task { [weak self] in
            await download.run()
            if move {
                for url in download.succeeded {
                    try? await provider.delete(url)
                }
                self?.model.reload()
            }
            onFinish?()
        }
    }

    /// Whether ⌘V here would bring down items copied on a server.
    public var canPasteFromServer: Bool {
        RemoteClipboard.valid != nil && !model.isRemote && !model.isArchive && !model.isSearchResults
    }

    /// Copies or moves the selection between a server and this Mac, in
    /// either direction. False when neither side is a server.
    public func transferRemote(to other: BrowserPaneViewController, move: Bool) -> Bool {
        if model.isRemote, !other.model.isRemote, !other.model.isArchive, !other.model.isSearchResults {
            downloadSelection(to: other.model.directory, move: move) { [weak other] in other?.model.reload() }
            return true
        }
        if !model.isRemote, !model.isArchive, other.model.isRemote {
            let sources = selectedItems.map(\.url)
            guard !sources.isEmpty else { return true }
            other.uploadSelection(sources, move: move) { [weak self] in
                if move { self?.model.reload() }
            }
            return true
        }
        return false
    }

    /// Items copied or cut in a server pane, for pasting into a local one.
    @MainActor
    final class RemoteClipboard {
        static var current: (pane: BrowserPaneViewController, items: [FileItem], cut: Bool, changeCount: Int)?

        /// What was copied on a server, if the clipboard still holds it.
        static var valid: (pane: BrowserPaneViewController, items: [FileItem], cut: Bool)? {
            guard let current, current.changeCount == NSPasteboard.general.changeCount else { return nil }
            return (current.pane, current.items, current.cut)
        }

        static func write(_ items: [FileItem], from pane: BrowserPaneViewController, cut: Bool) {
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(items.map(\.url.absoluteString).joined(separator: "\n"), forType: .string)
            current = (pane, items, cut, board.changeCount)
        }
    }

    // MARK: - Public command surface (used by MainWindowController)

    public func performNewFolder() { newFolderAction() }
    public func performNewFile() { newFileAction() }
    public func performRename() { renameAction() }
    public func performDuplicate() { duplicateAction() }
    public func performMoveToTrash() { moveToTrashAction() }
    public func performRevealInFinder() { revealInFinderAction() }
    public func performOpenInTerminal() { openInTerminalAction() }

    public func performRunInTerminal() { runInTerminalAction() }

    // MARK: - Cloud files

    /// Selected items in iCloud Drive or a cloud client's folder.
    private var cloudSelection: [URL] {
        guard !model.isRemote, !model.isArchive, CloudFiles.isInCloudFolder(model.directory) || model.isSearchResults else { return [] }
        return selectedItems.map(\.url).filter(CloudFiles.isCloudItem)
    }

    /// Something to download: a cloud-only file or any folder.
    public var canDownloadCloudSelection: Bool {
        selectedItems.contains { $0.isCloudOnly || $0.isDirectory } && !cloudSelection.isEmpty
    }

    /// Something to free: a downloaded file or any folder.
    public var canRemoveCloudDownload: Bool {
        selectedItems.contains { !$0.isCloudOnly } && !cloudSelection.isEmpty
    }

    @objc func downloadCloudAction() {
        let urls = cloudSelection
        // Off the main thread: a folder is walked through item by item.
        Task { [weak self] in
            let failures = await Task.detached(priority: .userInitiated) { CloudFiles.download(urls) }.value
            guard let self else { return }
            self.reportCloudFailures(failures, title: NSLocalizedString("Some items could not be downloaded", comment: "Cloud download error title"))
            // The sync client updates the files over the next moments.
            for delay in [1.0, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.model.reload() }
            }
        }
    }

    @objc func removeCloudDownloadAction() {
        let urls = cloudSelection
        Task { [weak self] in
            let failures = await Task.detached(priority: .userInitiated) { CloudFiles.removeDownloads(urls) }.value
            guard let self else { return }
            self.reportCloudFailures(failures, title: NSLocalizedString("Some downloads could not be removed", comment: "Cloud evict error title"))
            for delay in [0.5, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.model.reload() }
            }
        }
    }

    private func reportCloudFailures(_ failures: [(URL, Error)], title: String) {
        guard !failures.isEmpty, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = failures.prefix(5)
            .map { "\($0.0.lastPathComponent): \($0.1.localizedDescription)" }
            .joined(separator: "\n")
        alert.beginSheetModal(for: window)
    }

    public func performDownloadCloud() { downloadCloudAction() }
    public func performRemoveCloudDownload() { removeCloudDownloadAction() }

    public var canRunInTerminal: Bool { runnableSelection != nil }

    // MARK: - Transfers

    /// Copies or moves the current selection into `destination`.
    public func transferSelection(to destination: URL, kind: TransferKind) {
        // An archive is read-only: copying out extracts, moving can't work.
        if model.isArchive {
            if kind == .copy { extractSelection(to: destination) } else { NSSound.beep() }
            return
        }
        let sources = selectedItems.map(\.url)
        guard !sources.isEmpty else { return }
        transfer(sources: sources, to: destination, kind: kind)
    }

    /// Copies or moves explicit URLs into `destination` (drag & drop, menu).
    /// The flow (questions, queue, cancel, undo record) is `CopyMoveOperation`;
    /// this pane shows its alerts, its progress row and refreshes after it.
    public func transfer(
        sources: [URL],
        to destination: URL,
        kind: TransferKind,
        onFinish: ((TransferOutcome) -> Void)? = nil
    ) {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let operation = CopyMoveOperation(sources: sources, destination: destination, kind: kind, questions: dialogs)
        guard operation.prepare() else { return }
        operation.begin()
        let row = beginTransfer(
            verb: kind == .copy
                ? NSLocalizedString("Copying", comment: "Status bar verb while copying files")
                : NSLocalizedString("Moving", comment: "Status bar verb while moving files"),
            token: operation.token
        )
        operation.onWaiting = { row.showWaiting() }
        operation.onProgress = { row.show($0) }
        operation.onTransferEnded = { self.endTransfer(row) }
        operation.onRecord = { self.onOperation?($0) }

        Task {
            await operation.run { outcome in
                self.model.reload()
                onFinish?(outcome)
            }
        }
    }

    // MARK: - Operation progress

    private func beginTransfer(verb: String, token: CancellationToken) -> TransferRowView {
        let row = TransferRowView(verb: verb, token: token) { [weak self] token in
            self?.cancelTransfer(token)
        }
        transferStack.addArrangedSubview(row)
        // Always the full pane width; only the text inside adapts.
        row.widthAnchor.constraint(equalTo: transferStack.widthAnchor).isActive = true
        return row
    }

    private func endTransfer(_ row: TransferRowView) {
        transferStack.removeArrangedSubview(row)
        row.removeFromSuperview()
    }

    private func cancelTransfer(_ token: CancellationToken) {
        token.cancel()
        transferRows.first { $0.token === token }?.showCancelling()
        TransferQueue.shared.cancelled(token)
    }

    /// Escape closes the search bar first, otherwise cancels a running transfer.
    public override func cancelOperation(_ sender: Any?) {
        if searchVisible {
            endSearch()
            return
        }
        // Esc stops the transfer started last.
        if let row = transferRows.last(where: { !$0.token.isCancelled }) {
            cancelTransfer(row.token)
            return
        }
        if usesMarks, !markedRows.isEmpty {
            setMarks([])
            return
        }
        // NSResponder declares cancelOperation without implementing it:
        // calling super raises an exception.
        nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender)
    }

    // MARK: - Clipboard

    /// A private folder for items unpacked from archives for the clipboard
    /// or a drag; macOS clears it with the other caches.
    private static func archiveStagingFolder() throws -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.gubu.Gubu/From Archives", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// ⌘C in an archive: unpacks the selection to a private folder and puts
    /// those files on the clipboard, so ⌘V works here, in Finder and anywhere.
    private func copyArchiveSelectionToClipboard() {
        guard let provider = archiveProvider else { return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        Task { [weak self] in
            do {
                let folder = try Self.archiveStagingFolder()
                var urls: [URL] = []
                for item in items {
                    let target = folder.appendingPathComponent(item.name)
                    try await provider.extract(provider.relativePath(for: item.url), to: target)
                    urls.append(target)
                }
                FileClipboard.shared.write(urls, mode: .copy)
            } catch {
                self?.presentMessage(
                    title: NSLocalizedString("An item could not be extracted", comment: "Alert title"),
                    message: error.localizedDescription
                )
            }
        }
    }

    @objc public func copy(_ sender: Any?) {
        if model.isArchive {
            copyArchiveSelectionToClipboard()
            return
        }
        if model.isRemote {
            guard !selectedItems.isEmpty else { return }
            RemoteClipboard.write(selectedItems, from: self, cut: false)
            return
        }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        FileClipboard.shared.write(urls, mode: .copy)
    }

    @objc public func cut(_ sender: Any?) {
        if model.isRemote {
            guard !selectedItems.isEmpty else { return }
            RemoteClipboard.write(selectedItems, from: self, cut: true)
            return
        }
        guard !model.isArchive else { NSSound.beep(); return }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        FileClipboard.shared.write(urls, mode: .cut)
    }

    @objc public func paste(_ sender: Any?) {
        // Files copied on a server come down here; local files go up to a server.
        if let remote = RemoteClipboard.valid, !model.isRemote, !model.isArchive, !model.isSearchResults {
            if remote.cut { RemoteClipboard.current = nil }
            remote.pane.download(remote.items, to: model.directory, move: remote.cut) { [weak self] in
                self?.model.reload()
            }
            return
        }
        if model.isRemote, !FileClipboard.shared.urls.isEmpty {
            let clipboard = FileClipboard.shared
            let move = clipboard.isCut
            uploadSelection(clipboard.urls, move: move) {
                if move { clipboard.consumeCut() }
            }
            return
        }
        guard !model.isSearchResults, !model.isRemote, !model.isArchive else {
            NSSound.beep()
            return
        }
        let clipboard = FileClipboard.shared
        let destination = model.directory
        let kind: TransferKind = clipboard.isCut ? .move : .copy

        let urls = clipboard.urls
        // Cutting into the folder the items already live in is a no-op.
        let sources = kind == .move ? DropRules.notAlreadyIn(urls, destination) : urls
        guard !sources.isEmpty else { return }

        transfer(sources: sources, to: destination, kind: kind) { outcome in
            if kind == .move, !outcome.transferred.isEmpty {
                clipboard.consumeCut()
            }
        }
    }

    /// ⌥⌘V: moves the copied items here, whether they were copied or cut.
    @objc public func pasteMoving(_ sender: Any?) {
        guard !model.isSearchResults, !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let clipboard = FileClipboard.shared
        let destination = model.directory
        let sources = DropRules.notAlreadyIn(clipboard.urls, destination)
        guard !sources.isEmpty else { return }
        transfer(sources: sources, to: destination, kind: .move) { outcome in
            if !outcome.transferred.isEmpty, clipboard.isCut { clipboard.consumeCut() }
        }
    }

    /// ⌃⌘A: an alias of each selected item, next to it.
    public func makeAliasesOfSelection() {
        guard !model.isRemote, !model.isArchive, !model.isSearchResults else { NSSound.beep(); return }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        do {
            let made = try DropRules.makeAliases(for: urls, in: model.directory)
            if !made.isEmpty {
                onOperation?(FileOperationRecord(kind: .copy, pairs: zip(urls, made).map { .init(source: $0, target: $1) }))
            }
        } catch {
            present(error: error)
        }
        model.reload()
    }

    /// ⌃⌘N: a new folder holding the selected items, as in Finder.
    public func newFolderWithSelection() {
        guard !model.isRemote, !model.isArchive, !model.isSearchResults else { NSSound.beep(); return }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        let name = NSLocalizedString("New Folder With Items", comment: "Name of a folder made from the selection")
        let folder = ArchiveExtractor.uniqueURL(model.directory.appendingPathComponent(name, isDirectory: true), isFolder: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            present(error: error)
            return
        }
        onOperation?(FileOperationRecord(kind: .createDirectory, pairs: [.init(source: folder, target: folder)]))
        transfer(sources: urls, to: folder, kind: .move) { [weak self] _ in
            self?.model.reload()
        }
    }

    func presentMessage(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

/// Path bar with a context menu: right-clicking a component copies that
/// component's path, right-clicking empty space copies the current folder.
private final class PathBarControl: NSPathControl, NSMenuDelegate {
    /// Marks the folder a right-click menu belongs to while the menu is open.
    private let menuHighlight: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 5
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
        view.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        view.layer?.borderWidth = 1
        view.isHidden = true
        return view
    }()

    func menuDidClose(_ menu: NSMenu) {
        menuHighlight.isHidden = true
    }

    // MARK: Dropping files on a folder of the path

    /// Which operation a folder of the path takes for the dragged files.
    var onDragOperation: ((NSDraggingInfo, URL) -> NSDragOperation)?
    /// Files dropped on a folder of the path.
    var onDrop: ((NSDraggingInfo, URL) -> Bool)?
    private var dropFolder: URL?

    private let dropHighlight: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 5
        view.layer?.borderWidth = 2
        view.isHidden = true
        return view
    }()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL])
    }

    /// The folder of the path under the mouse, and where it is drawn.
    private func component(at info: NSDraggingInfo) -> (URL, NSRect)? {
        guard let cell = cell as? NSPathCell else { return nil }
        let point = convert(info.draggingLocation, from: nil)
        guard let component = cell.pathComponentCell(at: point, withFrame: bounds, in: self),
              let url = component.url else { return nil }
        return (url, cell.rect(of: component, withFrame: bounds, in: self))
    }

    private func updateDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let (url, rect) = component(at: info) else {
            endDrop()
            return []
        }
        let operation = onDragOperation?(info, url) ?? []
        guard !operation.isEmpty else {
            endDrop()
            return []
        }
        dropFolder = url
        if dropHighlight.superview == nil { addSubview(dropHighlight, positioned: .below, relativeTo: nil) }
        dropHighlight.layer?.borderColor = NSColor.gubuAccent.cgColor
        dropHighlight.layer?.backgroundColor = NSColor.gubuAccent.withAlphaComponent(0.18).cgColor
        dropHighlight.frame = rect.insetBy(dx: -1, dy: 1)
        dropHighlight.isHidden = false
        return operation
    }

    private func endDrop() {
        dropFolder = nil
        dropHighlight.isHidden = true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { endDrop() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { dropFolder != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let folder = dropFolder else { return false }
        endDrop()
        return onDrop?(sender, folder) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) { endDrop() }

    /// Called when a click should turn the bar into an editable path field:
    /// on empty space or on the current (last) folder. Clicking a parent
    /// folder still navigates there.
    var onEditRequest: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let cell = cell as? NSPathCell {
            let component = cell.pathComponentCell(at: point, withFrame: bounds, in: self)
            // With ⌘ or ⌥ held the current folder opens elsewhere instead.
            let opensElsewhere = OpenDestination.forKeys(event.modifierFlags) != .here
            if component == nil || (component === cell.pathComponentCells.last && !opensElsewhere) {
                onEditRequest?()
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        var target = url
        var targetRect: NSRect?
        if let cell = cell as? NSPathCell,
           let component = cell.pathComponentCell(at: point, withFrame: bounds, in: self),
           let componentURL = component.url {
            target = componentURL
            targetRect = cell.rect(of: component, withFrame: bounds, in: self)
        }
        guard let target else { return nil }
        if let targetRect {
            if menuHighlight.superview == nil { addSubview(menuHighlight, positioned: .below, relativeTo: nil) }
            menuHighlight.frame = targetRect.insetBy(dx: -1, dy: 1)
            menuHighlight.isHidden = false
        }

        let menu = NSMenu()
        // Show which folder was clicked: its full path first, then the action
        // naming it, so it is clear what gets copied.
        let header = NSMenuItem(title: target.path, action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.image = NSWorkspace.shared.icon(forFile: target.path)
        header.image?.size = NSSize(width: 16, height: 16)
        menu.addItem(header)
        menu.addItem(.separator())
        let name = FileManager.default.displayName(atPath: target.path)
        let item = NSMenuItem(
            title: String(format: NSLocalizedString("Copy Path of “%@”", comment: "Path bar context menu item; folder name"), name),
            action: #selector(copyPath(_:)), keyEquivalent: ""
        )
        item.target = self
        item.representedObject = target
        menu.addItem(item)
        // On the folder shown, the same as a right-click on empty space in
        // the list: new items and paste, also when the list has no free spot.
        if target.standardizedFileURL == url?.standardizedFileURL, let extra = folderMenuItems?(), !extra.isEmpty {
            menu.addItem(.separator())
            extra.forEach(menu.addItem)
        }
        menu.delegate = self
        return menu
    }

    /// Items for the folder shown, added when its own segment is right-clicked.
    var folderMenuItems: (() -> [NSMenuItem])?

    @objc private func copyPath(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }
}

/// Draws theme rows: background, alternating tint and a rounded selection
/// fill. Falls back to AppKit drawing when a theme leaves a color unspecified.
final class ThemedRowView: NSTableRowView {
    /// A folder row that dragged items will land in: orange fill and outline.
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 3, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        NSColor.gubuAccent.withAlphaComponent(0.25).setFill()
        path.fill()
        NSColor.gubuAccent.setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    var theme = Theme.gubu {
        didSet { needsDisplay = true }
    }
    var isAlternateRow = false {
        didSet { needsDisplay = true }
    }
    /// False in the inactive pane: its selection stays, drawn in quiet gray
    /// instead of the accent color.
    var showsSelection = true {
        didSet {
            needsDisplay = true
            if separatesCursor { updateMarkAppearance() }
        }
    }

    /// Commander selection: AppKit's selected row is only the cursor,
    /// drawn as a frame; marked rows are filled.
    var separatesCursor = false {
        didSet { if separatesCursor != oldValue { updateMarkAppearance() } }
    }
    var isMarked = false {
        didSet { if isMarked != oldValue { updateMarkAppearance() } }
    }

    private func updateMarkAppearance() {
        needsDisplay = true
        for case let cell as NSTableCellView in subviews { cell.backgroundStyle = interiorBackgroundStyle }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        guard separatesCursor else { return super.interiorBackgroundStyle }
        return isMarked && showsSelection ? .emphasized : .normal
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if let background = theme.backgroundColor {
            let color = (isAlternateRow ? theme.alternateBackgroundColor : nil) ?? background
            color.setFill()
            dirtyRect.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
        guard separatesCursor, isMarked else { return }
        // Marks keep their color in the inactive pane, only weaker.
        (theme.selectionColor ?? .gubuAccent).withAlphaComponent(showsSelection ? 1 : 0.4).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).fill()
    }

    /// The cursor of the commander selection: a frame, also on marked rows.
    private func drawCursor() {
        // While marked files are pressed or dragged, AppKit has all of them
        // selected; only the row pressed is the cursor.
        if let table = superview as? ActivatingTableView, let pressed = table.pressedRow,
           table.row(for: self) != pressed { return }
        let color: NSColor = !showsSelection ? .tertiaryLabelColor : isMarked ? .labelColor : .gubuAccent
        color.setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2.75, dy: 1.75), xRadius: 5, yRadius: 5)
        path.lineWidth = 1.5
        path.stroke()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        if separatesCursor {
            drawCursor()
            return
        }
        guard showsSelection else {
            NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).fill()
            return
        }
        guard let selection = theme.selectionColor else {
            super.drawSelection(in: dirtyRect)
            return
        }
        selection.withAlphaComponent(isEmphasized ? 1 : 0.65).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 5, yRadius: 5).fill()
    }
}

/// A table that makes its pane active on every click, including clicks on an
/// already selected row. Without this, clicking a row in a pane that is not
/// active leaves commands (copy, trash, paste) pointed at the other pane.
final class ActivatingTableView: NSTableView, FirstClickTarget {
    var onContextMenu: (() -> Void)?
    /// Pinching: sizes the list text.
    var onMagnify: ((NSEvent) -> Void)?
    var onActivate: (() -> Void)?
    var onQuickLook: (() -> Void)?
    /// A second, slow click on the name of the only selected item: rename it.
    var onRenameClick: (() -> Void)?
    private let renameClick = SlowClickRename()
    /// Set while the list selects as in Total Commander.
    weak var commander: CommanderSelecting?
    /// The row under the mouse while AppKit has all marked rows selected.
    private(set) var pressedRow: Int?

    /// As in Finder: there is always some free space below the last row, part
    /// of the list itself, so a click there deselects, a drag draws a
    /// selection frame and a right-click offers New Folder and Paste, even
    /// in a full folder.
    /// Whole rows, so the stripes below go on exactly as in the list.
    static let freeRowsBelow: CGFloat = 2

    /// The height of one row with its spacing: the stripe pitch.
    private var rowPitch: CGFloat { rowHeight + intercellSpacing.height }

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if numberOfRows > 0 {
            let rowsBottom = rect(ofRow: numberOfRows - 1).maxY
            size.height = max(size.height, rowsBottom + Self.freeRowsBelow * rowPitch)
        }
        super.setFrameSize(size)
    }

    /// A theme's own row colors (background, alternate). AppKit continues
    /// its system stripes below the last row by itself; a theme's rows are
    /// drawn by their row views, so below them the stripes are drawn here.
    var themeStripes: (NSColor, NSColor)? {
        didSet { needsDisplay = true }
    }

    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        guard let (background, alternate) = themeStripes, rowPitch > 0 else { return }
        let firstFree = numberOfRows > 0 ? rect(ofRow: numberOfRows - 1).maxY : 0
        guard clipRect.maxY > firstFree else { return }
        var index = numberOfRows
        var y = firstFree
        while y < clipRect.maxY {
            (index % 2 == 0 ? background : alternate).setFill()
            NSRect(x: clipRect.minX, y: y, width: clipRect.width, height: rowPitch).fill()
            y += rowPitch
            index += 1
        }
    }

    override func magnify(with event: NSEvent) {
        guard let onMagnify else { return super.magnify(with: event) }
        onMagnify(event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        // As in Finder: clicking the name of the item that was already the
        // only one selected, in the active list, renames it after a moment
        // (unless it turns into a double-click or a drag). Only soon after
        // the first click: later, a click is just a click.
        let isSecondClick = renameClick.isSecondClick(event, on: clickedRow)
        let wasOnlySelected = isSecondClick && clickedRow >= 0 && selectedRowIndexes == [clickedRow] && window?.firstResponder === self
        renameClick.cancel()
        onActivate?()
        // With the right button marking there is no selection frame, as in
        // Total Commander: the left button drags files from anywhere in
        // their row, and on free space it does nothing.
        let hasFrame = commander?.marksWithLeftButton ?? true
        let grabsItem = isOnItem(point) || (!hasFrame && clickedRow >= 0)
        if let commander {
            commander.endContextMenu()
            if !hasFrame, clickedRow < 0, event.clickCount == 1 { return }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if clickedRow >= 0, flags == .command || flags == .shift, grabsItem || event.clickCount > 1 {
                if flags == .command {
                    commander.toggleMark(row: clickedRow)
                } else if event.clickCount == 1 {
                    commander.markRange(to: clickedRow)
                }
                // The second click still opens the folder elsewhere.
                if event.clickCount > 1 { super.mouseDown(with: event) }
                return
            }
            // With the left button marking, a click takes the marks away,
            // but a press on a marked file may be the start of a drag.
            let pressesMarked = clickedRow >= 0 && grabsItem && commander.isMarked(row: clickedRow)
            if commander.marksWithLeftButton, flags.isEmpty, !pressesMarked { commander.clearMarks() }
            // The table ignores clicks while Gubu is still becoming active.
            if event.clickCount == 1, flags.isEmpty, clickedRow >= 0, !commander.isMarked(row: clickedRow),
               delegate?.tableView?(self, shouldSelectRow: clickedRow) != false {
                selectRowIndexes([clickedRow], byExtendingSelection: false)
            }
            if event.clickCount == 1, flags.isEmpty, grabsItem, commander.isMarked(row: clickedRow) {
                let severalMarked = commander.markedRows.count > 1
                pressMarkedRow(clickedRow, with: event, commander: commander)
                if commander.marksWithLeftButton, !renameClick.dragBegan(since: event) {
                    commander.clearMarks()
                    if severalMarked { return }
                }
                if wasOnlySelected, isOnName(point), selectedRowIndexes == [clickedRow], NSEvent.pressedMouseButtons & 1 == 0 {
                    renameClick.schedule(after: event) { [weak self] in self?.onRenameClick?() }
                }
                return
            }
        }
        // As in Finder's list: dragging from a file's name or icon moves the
        // files; dragging from anywhere else draws a selection frame.
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard event.clickCount == 1, flags.isSubset(of: [.command, .shift]), !grabsItem else {
            let start = NSEvent.mouseLocation
            // The click that brings Gubu forward: the app may become active
            // only a moment later, and until then the table ignores clicks on
            // a name or icon. Select the row here so the first click counts.
            if (window as? ClickThroughWindow)?.isDeliveringActivatingClick == true,
               event.clickCount == 1, flags.isEmpty, clickedRow >= 0,
               !selectedRowIndexes.contains(clickedRow),
               delegate?.tableView?(self, shouldSelectRow: clickedRow) != false {
                selectRowIndexes([clickedRow], byExtendingSelection: false)
            }
            super.mouseDown(with: event)
            if event.clickCount == 1, flags.isEmpty, wasOnlySelected, isOnName(point),
               hypot(NSEvent.mouseLocation.x - start.x, NSEvent.mouseLocation.y - start.y) < 4,
               selectedRowIndexes == [clickedRow] {
                renameClick.schedule(after: event) { [weak self] in self?.onRenameClick?() }
            }
            return
        }
        trackSelectionFrame(from: point, mouseDown: event, flags: flags)
    }

    /// A press on a marked file drags all marked files: AppKit drags the
    /// rows it has selected, so the marks are its selection for the press.
    private func pressMarkedRow(_ row: Int, with event: NSEvent, commander: CommanderSelecting) {
        pressedRow = row
        commander.selectMarksForDrag { super.mouseDown(with: event) }
        pressedRow = nil
        needsDisplay = true
        selectRowIndexes([row], byExtendingSelection: false)
    }

    /// In the commander selection the right button marks (unless the left
    /// one does): a click toggles one file, dragging takes the files passed along. Held still, or on
    /// free space, it opens the context menu (⌃-click does at once).
    override func rightMouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard let commander, !commander.marksWithLeftButton, let window, row >= 0, event.type == .rightMouseDown,
              delegate?.tableView?(self, shouldSelectRow: row) != false else {
            super.rightMouseDown(with: event)
            return
        }
        renameClick.cancel()
        onActivate?()
        commander.endContextMenu()
        let marking = !commander.isMarked(row: row)
        let start = event.locationInWindow
        let deadline = Date().addingTimeInterval(Self.rightHoldDelay)
        var last: Int?
        while true {
            let next = window.nextEvent(
                matching: [.rightMouseDragged, .rightMouseUp],
                until: last == nil ? deadline : .distantFuture, inMode: .eventTracking, dequeue: true
            )
            guard let next else {
                super.rightMouseDown(with: event)
                return
            }
            if next.type == .rightMouseUp {
                if last == nil { commander.setMark(marking, rows: IndexSet(integer: row), cursor: row) }
                return
            }
            let point = next.locationInWindow
            if last == nil, hypot(point.x - start.x, point.y - start.y) < 4 { continue }
            autoscroll(with: next)
            let y = convert(point, from: nil).y
            let current = self.row(at: NSPoint(x: bounds.midX, y: y))
            guard current >= 0 else {
                if last == nil { last = row; commander.setMark(marking, rows: [row], cursor: row) }
                continue
            }
            let from = last ?? row
            commander.setMark(marking, rows: IndexSet(integersIn: min(from, current)...max(from, current)), cursor: current)
            last = current
        }
    }

    static let rightHoldDelay: TimeInterval = 0.6

    /// Select All marks every file; AppKit would refuse it, as only the
    /// cursor is its selection.
    override func selectAll(_ sender: Any?) {
        if let commander { commander.markAll() } else { super.selectAll(sender) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if commander != nil, item.action == #selector(NSResponder.selectAll(_:)) { return numberOfRows > 0 }
        return super.validateUserInterfaceItem(item)
    }

    /// As in Finder: a right-click on a row outside the selection selects
    /// that row first, so the menu acts on what was clicked; inside the
    /// selection it acts on all of it; on empty space nothing stays selected.
    override func menu(for event: NSEvent) -> NSMenu? {
        onActivate?()
        let row = row(at: convert(event.locationInWindow, from: nil))
        if let commander {
            // The marks stay; the menu is about the file clicked.
            commander.beginContextMenu(row: row)
        } else if row < 0 {
            deselectAll(nil)
        } else if !selectedRowIndexes.contains(row), delegate?.tableView?(self, shouldSelectRow: row) != false {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        onContextMenu?()
        return super.menu(for: event)
    }

    override func scrollWheel(with event: NSEvent) {
        renameClick.cancel()
        super.scrollWheel(with: event)
    }

    /// Rows are being dragged out: no slow-click rename for this press.
    func noteDragBegan() { renameClick.noteDragBegan() }

    /// The point is on the text of a file's name.
    private func isOnName(_ point: NSPoint) -> Bool {
        let row = row(at: point), column = column(at: point)
        guard row >= 0, column >= 0, tableColumns[column].identifier.rawValue == "name",
              let field = (view(atColumn: column, row: row, makeIfNecessary: false) as? NSTableCellView)?.textField else { return false }
        var text = field.convert(field.bounds, to: self)
        text.size.width = min(text.width, field.attributedStringValue.size().width + 4)
        return text.insetBy(dx: -2, dy: -2).contains(point)
    }

    /// The point is on a file's icon or the text of its name (or on a
    /// group header), where a press keeps its usual meaning.
    private func isOnItem(_ point: NSPoint) -> Bool {
        let row = row(at: point)
        guard row >= 0 else { return false }
        if delegate?.tableView?(self, shouldSelectRow: row) == false { return true }
        let column = column(at: point)
        guard column >= 0, tableColumns[column].identifier.rawValue == "name",
              let cell = view(atColumn: column, row: row, makeIfNecessary: false) as? NSTableCellView else { return false }
        if let image = cell.imageView, image.convert(image.bounds, to: self).insetBy(dx: -2, dy: -2).contains(point) {
            return true
        }
        if let field = cell.textField {
            var text = field.convert(field.bounds, to: self)
            text.size.width = min(text.width, field.attributedStringValue.size().width + 4)
            return text.insetBy(dx: -2, dy: -2).contains(point)
        }
        return false
    }

    private func trackSelectionFrame(from start: NSPoint, mouseDown: NSEvent, flags: NSEvent.ModifierFlags) {
        guard let window else { return }
        let initial = commander?.markedRows ?? selectedRowIndexes
        var frameView: SelectionFrameView?
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
        defer {
            NSEvent.stopPeriodicEvents()
            frameView?.removeFromSuperview()
        }
        var lastLocation = mouseDown.locationInWindow
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if event.type == .leftMouseUp {
                if frameView == nil {
                    // Only a click: let the table handle it as one.
                    window.postEvent(event, atStart: true)
                    // The commander's cursor stays on a click on free space.
                    if let commander {
                        let row = row(at: start)
                        if row < 0 { return }
                        if flags == .command { return commander.toggleMark(row: row) }
                        if flags == .shift { return commander.markRange(to: row) }
                    }
                    super.mouseDown(with: mouseDown)
                }
                return
            }
            if event.type == .leftMouseDragged {
                lastLocation = event.locationInWindow
                autoscroll(with: event)
            } else if frameView != nil, let drag = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: lastLocation, modifierFlags: [], timestamp: event.timestamp,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                // Held still at the edge: keep scrolling.
                autoscroll(with: drag)
            }
            let current = convert(lastLocation, from: nil)
            if frameView == nil {
                guard hypot(current.x - start.x, current.y - start.y) > 3 else { continue }
                let view = SelectionFrameView()
                addSubview(view)
                frameView = view
                window.makeFirstResponder(self)
            }
            let rect = NSRect(x: min(start.x, current.x), y: min(start.y, current.y),
                              width: abs(current.x - start.x), height: abs(current.y - start.y))
            frameView?.frame = rect
            var touched = IndexSet()
            let range = rows(in: rect)
            if range.length > 0 {
                for row in range.location..<(range.location + range.length)
                where delegate?.tableView?(self, shouldSelectRow: row) != false {
                    touched.insert(row)
                }
            }
            let selection: IndexSet
            if flags.contains(.command) {
                selection = initial.symmetricDifference(touched)
            } else if flags.contains(.shift) || commander != nil {
                selection = initial.union(touched)
            } else {
                selection = touched
            }
            if let commander {
                if selection != commander.markedRows { commander.replaceMarks(rows: selection) }
            } else if selection != selectedRowIndexes {
                selectRowIndexes(selection, byExtendingSelection: false)
            }
        }
    }

    var onOpen: (() -> Void)?
    /// ⌘↩, ⌥↩ or ⌥⌘↩: open the focused folder elsewhere.
    var onOpenElsewhere: ((OpenDestination) -> Void)?

    override func keyDown(with event: NSEvent) {
        renameClick.cancel()
        // A key the user gave a menu command (⌥J, ⌃R, F5 …) must reach the
        // menu before type-select turns it into a letter.
        if MenuKeyRouting.performMenuKey(event) { return }
        if MenuKeyRouting.performOpenElsewhereKey(event, onOpenElsewhere) { return }
        // ⌘↓ opens the selection, as in Finder.
        if event.keyCode == 125, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]) == .command,
           let onOpen {
            onOpen()
            return
        }
        if let commander {
            commander.endContextMenu()
            if commander.performMarkKey(event) { return }
        }
        // Space is Quick Look, as in Finder. Only without modifiers, so it
        // still reaches type-select when one is held.
        if event.keyCode == 49,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
           let onQuickLook {
            onQuickLook()
            return
        }
        if MenuKeyRouting.performPatternKey(event, from: self) { return }
        super.keyDown(with: event)
    }
}

/// The rectangle drawn while selecting files by dragging.
final class SelectionFrameView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.gubuAccent.withAlphaComponent(0.8).cgColor
        layer?.backgroundColor = NSColor.gubuAccent.withAlphaComponent(0.15).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Clicks go through to the table.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Sends keys with ⌥ or ⌃ (and F-keys) to the menu first. AppKit only
/// offers ⌘ keys to the menu before the focused view, so otherwise the
/// list would use ⌥J as type-select.
@MainActor
public enum MenuKeyRouting {
    /// "+" and "−" open Select by Pattern and Deselect by Pattern, and "*"
    /// inverts the selection, as in two-pane commanders.
    static func performPatternKey(_ event: NSEvent, from sender: Any) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        let controller = (sender as? NSView)?.window?.windowController
        func send(_ name: String) -> Bool {
            let action = Selector(name)
            return NSApp.sendAction(action, to: controller?.responds(to: action) == true ? controller : nil, from: sender)
        }
        // ⇧ with the numeric keypad's * leaves folders as they are.
        if event.keyCode == 67, event.modifierFlags.contains(.shift) {
            return send("invertFileSelection:")
        }
        switch event.characters {
        case "+": return send("selectByPattern:")
        case "-": return send("deselectByPattern:")
        case "*": return send("invertSelection:")
        default: return false
        }
    }

    /// Return with ⌘, ⌥ or both opens the focused folder in a new tab, the
    /// other pane or a new tab there, as the same keys do with a
    /// double-click. Called after the menu had its turn, so a layout that
    /// gives one of these keys to a command (⌥↩ is Get Info in the
    /// Commander and Windows layouts) keeps it.
    static func performOpenElsewhereKey(_ event: NSEvent, _ open: ((OpenDestination) -> Void)?) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76, let open else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let destination = OpenDestination.forKeys(flags)
        guard destination != .here, flags.isSubset(of: [.command, .option]) else { return false }
        open(destination)
        return true
    }

    /// Offers a key without ⌘ to the menu bar. The menu item with exactly
    /// this key runs; AppKit alone would also take an item that wants ⇧
    /// as well, and so run Duplicate (⇧F5) for F5 where both have a key.
    public static func performMenuKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        let isFunctionKey = (event.charactersIgnoringModifiers?.unicodeScalars.first?.value).map { (0xF704...0xF70F).contains($0) } ?? false
        // ⌦ (key code 117) is a layout's key for Move to Trash.
        // ⇧Esc is one too; Esc alone belongs to the list.
        let isShiftEscape = event.charactersIgnoringModifiers == ShortcutKey.escape && event.modifierFlags.contains(.shift)
        guard !flags.isEmpty || isFunctionKey || isShiftEscape || event.keyCode == 117, !flags.contains(.command) else { return false }
        guard let mainMenu = NSApp.mainMenu else { return false }
        if let item = exactItem(for: event, in: mainMenu) {
            item.menu?.update()
            guard item.isEnabled, let action = item.action else { return false }
            return NSApp.sendAction(action, to: item.target, from: item)
        }
        return mainMenu.performKeyEquivalent(with: event)
    }

    /// Runs the command a function key has when ⌥ and a digit stand for it
    /// (see `NumberKeys`). A command with the digit key itself goes first.
    public static func performNumberKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        var held: ShortcutModifiers = []
        if flags.contains(.command) { held.insert(.command) }
        if flags.contains(.shift) { held.insert(.shift) }
        if flags.contains(.option) { held.insert(.option) }
        if flags.contains(.control) { held.insert(.control) }
        guard let meant = NumberKeys.functionKey(code: event.keyCode, modifiers: held),
              let mainMenu = NSApp.mainMenu, exactItem(for: event, in: mainMenu) == nil else { return false }
        var meantFlags: NSEvent.ModifierFlags = []
        if meant.modifiers.contains(.shift) { meantFlags.insert(.shift) }
        if meant.modifiers.contains(.option) { meantFlags.insert(.option) }
        if meant.modifiers.contains(.control) { meantFlags.insert(.control) }
        let key = meant.key
        guard let press = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: meantFlags, timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: event.isARepeat, keyCode: 0
        ), let item = exactItem(for: press, in: mainMenu) else { return false }
        item.menu?.update()
        guard item.isEnabled, let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    /// Whether a menu command has exactly this key.
    public static func hasCommand(for event: NSEvent) -> Bool {
        NSApp.mainMenu.map { exactItem(for: event, in: $0) != nil } ?? false
    }

    /// The menu item whose key and modifiers are exactly the event's.
    private static func exactItem(for event: NSEvent, in menu: NSMenu) -> NSMenuItem? {
        guard var key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return nil }
        // A press of ⌫ (key code 51) says 7F, which a menu item means as ⌦.
        if event.keyCode == 51 { key = ShortcutKey.backspace }
        if key == "\u{F728}" { key = "\u{7F}" }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        func find(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if let submenu = item.submenu {
                    if let found = find(submenu) { return found }
                } else if item.keyEquivalent == key,
                          item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == modifiers {
                    return item
                }
            }
            return nil
        }
        if let item = find(menu) { return item }
        // With ⇧ a key says what it types then (% for 5 on many keyboards);
        // a shortcut is kept under the key itself.
        guard modifiers.contains(.shift), let plain = event.characters(byApplyingModifiers: [])?.lowercased(),
              !plain.isEmpty, plain != key else { return nil }
        key = plain
        return find(menu)
    }
}

// MARK: - Icon view

/// Collection view that reports activation, open-on-double-click and Space
/// the same way the table does.
final class BrowserCollectionView: NSCollectionView, FirstClickTarget {
    /// A double-click on a tile, with the point in this view.
    var onDoubleClick: ((NSPoint) -> Void)?

    /// A tile's icon and name decline the click that brings the window
    /// forward, and macOS then drops it. That one click comes to this view
    /// instead; mouseDown selects the tile under it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        guard let view, view !== self,
              (window as? ClickThroughWindow)?.isDeliveringActivatingClick == true else { return view }
        return self
    }
    var onContextMenu: (() -> Void)?
    var onActivate: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onOpen: (() -> Void)?
    var onRenameClick: (() -> Void)?
    private let renameClick = SlowClickRename()

    /// The tile at a point, from the layout. indexPathForItem(at:) hit-tests,
    /// which finds nothing while hitTest hands the activating click to self.
    func tilePath(at point: NSPoint) -> IndexPath? {
        indexPathsForVisibleItems().first { path in
            layoutAttributesForItem(at: path)?.frame.contains(point) == true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let path = tilePath(at: point)
        let isSecondClick = renameClick.isSecondClick(event, on: path)
        var wasOnlySelected = isSecondClick && path != nil && selectionIndexPaths == [path!] && window?.firstResponder === self
        renameClick.cancel()
        onActivate?()
        if let commander {
            if pressInCommander(event, at: point, tile: path, commander) { return }
            // With the left button marking, a click on a marked tile takes
            // the marks away once it is clear that nothing is dragged.
            let clears = commander.marksWithLeftButton && !commander.markedRows.isEmpty
            unmarkingClick = clears ? event : nil
            if clears, commander.markedRows.count > 1 { wasOnlySelected = false }
        }
        let before = selectionIndexPaths
        super.mouseDown(with: event)
        if commander != nil, NSEvent.pressedMouseButtons & 1 == 0 { finishPressInCommander() }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // NSCollectionView sometimes drops a click: the one that brings the
        // window forward, or the first after a tab switch. A plain click on
        // a tile then selects it here, as it would have.
        if commander == nil, event.clickCount == 1, flags.isEmpty, let path,
           !selectionIndexPaths.contains(path), !before.contains(path) {
            let before = selectionIndexPaths
            selectionIndexPaths = [path]
            if !before.isEmpty { delegate?.collectionView?(self, didDeselectItemsAt: before) }
            delegate?.collectionView?(self, didSelectItemsAt: [path])
        }
        if event.clickCount == 2, path != nil {
            onDoubleClick?(point)
            return
        }
        if event.clickCount == 1, flags.isEmpty, wasOnlySelected, let path,
           let field = (item(at: path) as? IconItemView)?.nameField,
           field.convert(field.bounds, to: self).insetBy(dx: -2, dy: -2).contains(point) {
            renameClick.schedule(after: event) { [weak self] in
                guard let self, self.selectionIndexPaths == [path] else { return }
                self.onRenameClick?()
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        renameClick.cancel()
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishPressInCommander()
    }

    private var unmarkingClick: NSEvent?

    private func finishPressInCommander() {
        if let click = unmarkingClick, !renameClick.dragBegan(since: click) { commander?.clearMarks() }
        unmarkingClick = nil
        // All marked tiles were selected in case they were dragged.
        commander?.showCursorInIcons()
    }

    /// Set while files are selected as in Total Commander.
    weak var commander: CommanderSelecting?

    override func rightMouseDown(with event: NSEvent) {
        if let commander, !commander.marksWithLeftButton, event.type == .rightMouseDown,
           let path = tilePath(at: convert(event.locationInWindow, from: nil)) {
            renameClick.cancel()
            onActivate?()
            if markWithRightButton(event, tile: path, commander) { return }
        }
        super.rightMouseDown(with: event)
    }

    override func selectAll(_ sender: Any?) {
        if let commander { commander.markAll() } else { super.selectAll(sender) }
    }

    /// Tiles are being dragged out: no slow-click rename for this press.
    func noteDragBegan() { renameClick.noteDragBegan() }

    /// ⌥ with the scroll wheel or a two-finger scroll: zoom the icons.
    var onZoomScroll: ((NSEvent) -> Void)?
    /// A pinch on the trackpad: zoom the icons.
    var onMagnify: ((NSEvent) -> Void)?

    /// A ⌥-scroll gesture is under way. Its remaining events (the momentum
    /// after lifting the fingers, or the rest after ⌥ is let go) neither
    /// zoom nor scroll, until a new gesture or a wheel click begins.
    private var isZoomScrolling = false

    override func scrollWheel(with event: NSEvent) {
        renameClick.cancel()
        if event.modifierFlags.contains(.option), let onZoomScroll {
            if event.momentumPhase.isEmpty { onZoomScroll(event) }
            isZoomScrolling = true
            return
        }
        if isZoomScrolling {
            let startsAnew = event.phase.contains(.began) || event.phase.contains(.mayBegin)
                || (event.phase.isEmpty && event.momentumPhase.isEmpty)
            guard startsAnew else {
                if event.momentumPhase.contains(.ended) { isZoomScrolling = false }
                return
            }
            isZoomScrolling = false
        }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard let onMagnify else { return super.magnify(with: event) }
        onMagnify(event)
    }

    /// As in the list: a right-click on a tile outside the selection selects
    /// it first; on empty space nothing stays selected.
    override func menu(for event: NSEvent) -> NSMenu? {
        onActivate?()
        let clicked = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if let commander {
            // The marks stay; the menu is about the file clicked.
            commander.beginContextMenu(row: clicked.flatMap(commander.row(for:)) ?? -1)
        } else if clicked == nil || !selectionIndexPaths.contains(clicked!) {
            let old = selectionIndexPaths
            let new: Set<IndexPath> = clicked.map { [$0] } ?? []
            selectionIndexPaths = new
            // Setting the selection in code does not tell the delegate.
            if !old.isEmpty { delegate?.collectionView?(self, didDeselectItemsAt: old) }
            if !new.isEmpty { delegate?.collectionView?(self, didSelectItemsAt: new) }
        }
        onContextMenu?()
        return super.menu(for: event)
    }

    /// ⌘↩, ⌥↩ or ⌥⌘↩: open the focused folder elsewhere.
    var onOpenElsewhere: ((OpenDestination) -> Void)?
    /// Esc: closes the search, stops a transfer, takes marks away.
    var onCancel: (() -> Void)?
    /// A letter typed: go to the file. False when it is another key.
    var onType: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        renameClick.cancel()
        if MenuKeyRouting.performMenuKey(event) { return }
        if MenuKeyRouting.performOpenElsewhereKey(event, onOpenElsewhere) { return }
        if event.keyCode == 125, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]) == .command,
           let onOpen {
            onOpen()
            return
        }
        // After a click the collection view keeps Esc to itself.
        if event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty, let onCancel {
            onCancel()
            return
        }
        if let commander {
            commander.endContextMenu()
            if commander.performMarkKey(event) { return }
        }
        if event.keyCode == 49,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
           let onQuickLook {
            onQuickLook()
            return
        }
        if MenuKeyRouting.performPatternKey(event, from: self) { return }
        if onType?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// One file tile: icon above a two-line, centered name.
final class IconItemView: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("IconItem")

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let badgeView = NSView()
    private var iconWidth: NSLayoutConstraint?
    private var iconHeight: NSLayoutConstraint?
    private var iconTop: NSLayoutConstraint?

    /// The icon's side and its distance from the top, from the global icon
    /// size. Only constraints change, so resizing a visible tile is cheap.
    func apply(_ metrics: IconSize.Metrics) {
        _ = view
        iconWidth?.constant = CGFloat(metrics.icon)
        iconHeight?.constant = CGFloat(metrics.icon)
        iconTop?.constant = CGFloat(metrics.iconTop)
    }

    override func loadView() {
        let container = NSView()
        container.wantsLayer = true

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 2
        nameLabel.cell?.wraps = true
        nameLabel.cell?.isScrollable = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeView.wantsLayer = true
        badgeView.layer?.cornerRadius = 5
        badgeView.isHidden = true
        badgeView.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(iconView)
        container.addSubview(nameLabel)
        container.addSubview(badgeView)
        let metrics = IconSize.metrics(for: IconSize.standard)
        let top = iconView.topAnchor.constraint(equalTo: container.topAnchor, constant: CGFloat(metrics.iconTop))
        let width = iconView.widthAnchor.constraint(equalToConstant: CGFloat(metrics.icon))
        let height = iconView.heightAnchor.constraint(equalToConstant: CGFloat(metrics.icon))
        iconTop = top
        iconWidth = width
        iconHeight = height
        NSLayoutConstraint.activate([
            top,
            iconView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            width,
            height,

            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 2),
            nameLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -2),

            badgeView.widthAnchor.constraint(equalToConstant: 10),
            badgeView.heightAnchor.constraint(equalToConstant: 10),
            badgeView.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: -2),
            badgeView.topAnchor.constraint(equalTo: iconView.topAnchor, constant: 2)
        ])
        view = container
    }

    /// The name under the icon, for renaming in place.
    var nameField: NSTextField { nameLabel }

    /// The file the tile shows, so a thumbnail that arrives late goes only
    /// to a tile that still shows that file.
    var fileURL: URL?

    func configure(name: String, image: NSImage, badgeColor: NSColor? = nil, badgeTip: String? = nil) {
        nameLabel.stringValue = name
        iconView.image = image
        badgeView.layer?.backgroundColor = badgeColor?.cgColor
        badgeView.isHidden = badgeColor == nil
        view.toolTip = badgeTip.map { "\(name) — \($0)" } ?? name
    }

    func setThumbnail(_ image: NSImage) {
        iconView.image = image
    }

    /// In the inactive pane the selection stays, drawn in quiet gray as in
    /// the list.
    var hidesSelection = false {
        didSet { updateBackground() }
    }

    override var isSelected: Bool {
        didSet { updateBackground() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateBackground() }
    }

    /// Commander selection: marked tiles are filled, the cursor is a
    /// frame, as in the list. Nil for the selection as in Finder.
    struct Mark: Equatable {
        var isMarked: Bool
        var isCursor: Bool
        var color: NSColor
    }

    var mark: Mark? {
        didSet { if mark != oldValue { updateBackground() } }
    }

    private func updateBackground() {
        if let mark, highlightState != .asDropTarget {
            view.layer?.cornerRadius = 6
            // Marks keep their color in the inactive pane, only weaker.
            view.layer?.backgroundColor = !mark.isMarked ? NSColor.clear.cgColor
                : mark.color.withAlphaComponent(hidesSelection ? 0.28 : 0.55).cgColor
            view.layer?.borderWidth = mark.isCursor ? 1.5 : 0
            view.layer?.borderColor = (hidesSelection ? NSColor.tertiaryLabelColor
                : mark.isMarked ? .labelColor : .gubuAccent).cgColor
            return
        }
        let selected = isSelected || highlightState == .forSelection
        let dropTarget = highlightState == .asDropTarget
        view.layer?.cornerRadius = 6
        view.layer?.backgroundColor = dropTarget
            ? NSColor.gubuAccent.withAlphaComponent(0.25).cgColor
            : selected
                ? (hidesSelection
                    ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
                    : NSColor.selectedContentBackgroundColor.withAlphaComponent(0.22).cgColor)
                : NSColor.clear.cgColor
        view.layer?.borderWidth = dropTarget ? 2 : 0
        view.layer?.borderColor = NSColor.gubuAccent.cgColor
    }
}

/// Group header above an icon-view section.
private final class IconSectionHeader: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("IconSectionHeader")

    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String) {
        label.stringValue = title
    }
}

// MARK: - Icon view data source

extension BrowserPaneViewController: NSCollectionViewDataSource {
    public func numberOfSections(in collectionView: NSCollectionView) -> Int {
        iconSections.count
    }

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        guard section < iconSections.count else { return 0 }
        return iconSections[section].items.count
    }

    public func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: IconItemView.identifier, for: indexPath)
        guard let tile = item as? IconItemView,
              indexPath.section < iconSections.count,
              indexPath.item < iconSections[indexPath.section].items.count else {
            return item
        }
        let file = iconSections[indexPath.section].items[indexPath.item]
        tile.hidesSelection = !isActivePane
        tile.apply(iconMetrics)
        let status = gitStatus(for: file)
        tile.configure(
            name: file.name,
            image: icon(for: file),
            badgeColor: status.map(gitBadgeColor(for:)),
            badgeTip: status?.summary
        )
        tile.fileURL = file.url
        showMarks(on: tile, at: indexPath)
        loadThumbnail(for: file, into: tile)
        return tile
    }

    /// Puts the file's Quick Look thumbnail into the tile, now when it is
    /// at hand or once it is made.
    private func loadThumbnail(for file: FileItem, into tile: IconItemView) {
        guard IconThumbnails.wantsThumbnail(url: file.url, isDirectory: file.isDirectory) else { return }
        let url = file.url
        let thumbnail = IconThumbnails.shared.thumbnail(
            for: url,
            modified: file.modified,
            points: CGFloat(iconMetrics.icon),
            scale: view.window?.backingScaleFactor ?? 2
        ) { [weak tile] image in
            guard let tile, tile.fileURL == url else { return }
            tile.setThumbnail(image)
        }
        if let thumbnail { tile.setThumbnail(thumbnail) }
    }

    public func collectionView(
        _ collectionView: NSCollectionView,
        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
        at indexPath: IndexPath
    ) -> NSView {
        let header = collectionView.makeSupplementaryView(
            ofKind: kind,
            withIdentifier: IconSectionHeader.identifier,
            for: indexPath
        )
        if let header = header as? IconSectionHeader, indexPath.section < iconSections.count {
            header.configure(title: iconSections[indexPath.section].title)
        }
        return header
    }
}

// MARK: - Icon view delegate

extension BrowserPaneViewController: NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout {
    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        // In the commander selection the tiles only show marks and cursor.
        guard !isRestoringSelection, !usesMarks else { return }
        selectedURLCache = Set(selectedItems.map(\.url))
        updateStatus()
        activate()
    }

    /// A press on the selected tile's name that turned into a drag must not
    /// open the name for renaming in the middle of the drag.
    public func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        self.collectionView.noteDragBegan()
    }

    public func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        showCursorInIcons()
    }

    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        guard !isRestoringSelection, !usesMarks else { return }
        selectedURLCache = Set(selectedItems.map(\.url))
        updateStatus()
    }

    public func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        referenceSizeForHeaderInSection section: Int
    ) -> NSSize {
        model.settings.group == .none ? .zero : NSSize(width: 0, height: 26)
    }
}

// MARK: - Table data source & delegate

extension BrowserPaneViewController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = ThemedRowView()
        rowView.theme = theme
        rowView.isAlternateRow = row % 2 == 1
        rowView.showsSelection = isActivePane
        rowView.separatesCursor = usesMarks
        rowView.isMarked = usesMarks && markedRows.contains(row)
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn else { return nil }
        let rows = self.rows
        guard row < rows.count else { return nil }

        switch rows[row] {
        case .group(let title):
            let identifier = NSUserInterfaceItemIdentifier("group")
            let cell = reusableCell(for: identifier, showsIcon: false)
            if column.identifier.rawValue == "name" {
                cell.textField?.stringValue = title.uppercased()
                cell.textField?.font = .systemFont(ofSize: listSmallSize, weight: .semibold)
                cell.textField?.textColor = .secondaryLabelColor
            } else {
                cell.textField?.stringValue = ""
            }
            return cell

        case .item(let item):
            let identifier = column.identifier
            let cell = reusableCell(for: identifier, showsIcon: identifier.rawValue == "name")
            guard let textField = cell.textField else { return cell }

            switch identifier.rawValue {
            case "name":
                let nameFont = listFont
                let nameColor: NSColor = item.isHidden ? .secondaryLabelColor : .labelColor
                textField.font = nameFont
                textField.textColor = nameColor
                cell.imageView?.image = icon(for: item)
                if let imageView = cell.imageView {
                    for constraint in imageView.constraints
                    where constraint.firstAttribute == .width || constraint.firstAttribute == .height {
                        constraint.constant = listIconSize
                    }
                }
                let gitBadge = gitStatus(for: item).flatMap { status in status.badgeLetter.map { (status, $0) } }
                if gitBadge == nil, !item.tags.isEmpty {
                    let text = NSMutableAttributedString(
                        string: item.name,
                        attributes: [.font: nameFont, .foregroundColor: nameColor]
                    )
                    text.append(Self.tagDots(item.tags, size: listSmallSize))
                    textField.attributedStringValue = Self.singleLine(text)
                    cell.toolTip = item.name + " — " + item.tags.map(\.name).joined(separator: ", ")
                } else if let (status, badge) = gitBadge {
                    let text = NSMutableAttributedString(
                        string: item.name,
                        attributes: [.font: nameFont, .foregroundColor: nameColor]
                    )
                    text.append(Self.tagDots(item.tags, size: listSmallSize))
                    text.append(NSAttributedString(
                        string: "  \(badge)",
                        attributes: [
                            .font: NSFont.monospacedSystemFont(
                                ofSize: listSmallSize,
                                weight: .bold
                            ),
                            .foregroundColor: gitBadgeColor(for: status)
                        ]
                    ))
                    textField.attributedStringValue = Self.singleLine(text)
                    cell.toolTip = "\(item.name) — \(status.summary)"
                } else {
                    textField.stringValue = item.name
                    cell.toolTip = nil
                }
                if item.isCloudOnly {
                    // Finder's cloud mark: the content is not on this Mac yet.
                    let text = NSMutableAttributedString(attributedString: textField.attributedStringValue)
                    text.append(Self.cloudMark(size: listSmallSize))
                    textField.attributedStringValue = Self.singleLine(text)
                    cell.toolTip = (cell.toolTip ?? item.name) + " — " + NSLocalizedString("In the cloud, not downloaded", comment: "File list tooltip for a cloud-only file")
                }
            case "path":
                textField.stringValue = item.url.path
                textField.font = .systemFont(ofSize: listSmallSize)
                textField.textColor = .secondaryLabelColor
            case "size":
                textField.font = listFont
                if !item.isDirectory {
                    textField.stringValue = Formatting.size(item.size)
                } else if let size = folderSizes[item.url] {
                    textField.stringValue = Formatting.size(size)
                } else if pendingFolderSizes.contains(item.url) {
                    textField.stringValue = "…"
                } else {
                    textField.stringValue = "--"
                }
            case "kind":
                textField.font = listFont
                textField.stringValue = item.kind
            case "modified":
                textField.font = listFont
                textField.stringValue = Formatting.modified(item.modified)
            case "created":
                textField.font = listFont
                textField.stringValue = Formatting.modified(item.created)
            case "added":
                textField.font = listFont
                textField.stringValue = Formatting.modified(item.added)
            case "tags":
                textField.font = listFont
                textField.stringValue = item.tags.map(\.name).joined(separator: ", ")
            case "permissions":
                textField.font = .monospacedSystemFont(ofSize: listSmallSize, weight: .regular)
                textField.stringValue = item.permissions ?? ""
            default:
                textField.stringValue = ""
            }
            return cell
        }
    }

    /// Typing letters goes to the first file whose name starts with them.
    public func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        let rows = self.rows
        guard tableColumn?.identifier.rawValue == "name", row < rows.count, case .item(let item) = rows[row] else { return nil }
        return item.name
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        let rows = self.rows
        guard row < rows.count else { return false }
        if case .group = rows[row] { return false }
        return true
    }

    private func reusableCell(for identifier: NSUserInterfaceItemIdentifier, showsIcon: Bool) -> NSTableCellView {
        if let existing = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            return existing
        }
        let cell = NSTableCellView()
        cell.identifier = identifier

        let textField = NSTextField(labelWithString: "")
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.lineBreakMode = .byTruncatingMiddle
        textField.usesSingleLineMode = true
        textField.maximumNumberOfLines = 1
        textField.cell?.wraps = false
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.font = .systemFont(ofSize: NSFont.systemFontSize)
        cell.addSubview(textField)
        cell.textField = textField

        if showsIcon {
            let imageView = NSImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.imageScaling = .scaleProportionallyDown
            cell.addSubview(imageView)
            cell.imageView = imageView
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 16),
                imageView.heightAnchor.constraint(equalToConstant: 16),
                textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 6)
            ])
        } else {
            textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
        }
        textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4).isActive = true
        textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true

        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        // Restoring the cursor after a refresh must not steal the active pane.
        guard !isRestoringSelection else { return }
        if usesMarks {
            cursorDidMove()
            return
        }
        selectedURLCache = Set(selectedItems.map(\.url))
        updateStatus()
        if tableView.selectedRowIndexes.isEmpty == false {
            activate()
        }
    }

    public func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first,
              let key = descriptor.key.flatMap(SortKey.init(rawValue:)) else { return }
        model.applySort(key, ascending: descriptor.ascending)
    }
}

// MARK: - Search field

extension BrowserPaneViewController: NSSearchFieldDelegate {
    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        // Escape closes the search bar even though the field editor would
        // otherwise just clear the text.
        if control === pathEditField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                endPathEditing(commit: true)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                endPathEditing(commit: false)
                return true
            }
            return false
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endSearch()
            return true
        }
        return false
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        // Clicking elsewhere drops the edit without navigating or taking
        // the focus back from wherever the click went.
        if (notification.object as? NSTextField) === pathEditField {
            endPathEditing(commit: false, refocus: false)
        }
    }
}

// MARK: - Open With submenu

extension BrowserPaneViewController: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let url = focusedItem?.url else {
            let empty = menu.addItem(withTitle: NSLocalizedString("No Selection", comment: "Open With submenu placeholder"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            return
        }
        let always = menu.identifier == OpenWithMenu.alwaysIdentifier
        for application in OpenWithMenu.applications(for: url) {
            let entry = NSMenuItem(
                title: OpenWithMenu.displayName(for: application),
                action: always ? #selector(alwaysOpenWithApplication(_:)) : #selector(openWithApplication(_:)),
                keyEquivalent: ""
            )
            entry.target = self
            entry.representedObject = application
            entry.image = NSWorkspace.shared.icon(forFile: application.path)
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(
            title: NSLocalizedString("Other…", comment: "Open With submenu item"),
            action: always ? #selector(chooseAlwaysOpenWithApplication(_:)) : #selector(chooseOpenWithApplication(_:)),
            keyEquivalent: ""
        )
        other.target = self
        menu.addItem(other)
    }
}

public extension Notification.Name {
    /// Columns were shown or hidden in the lists.
    static let gubuListColumnsDidChange = Notification.Name("gubuListColumnsDidChange")
    /// The sidebar options in Settings changed (for example the Trash entry).
    static let gubuSidebarOptionsDidChange = Notification.Name("gubuSidebarOptionsDidChange")
    static let gubuOpenInOtherPane = Notification.Name("GubuOpenInOtherPane")
    static let gubuOpenInNewTabInOtherPane = Notification.Name("GubuOpenInNewTabInOtherPane")
    /// Shows the treemap of the folder in `userInfo["url"]`; object is the pane.
    static let gubuShowTreemap = Notification.Name("gubuShowTreemap")
    /// Shows `userInfo["url"]` in the other pane: opens its folder and
    /// selects it (or, with `openFolder`, opens the URL itself).
    static let gubuRevealInOtherPane = Notification.Name("gubuRevealInOtherPane")
    /// A file drag from a pane began ("active": true) or ended.
    static let gubuFileDragChanged = Notification.Name("gubuFileDragChanged")
    /// Requests the Get Info panel for the URLs in `userInfo["urls"]`.
    static let gubuGetInfo = Notification.Name("gubuGetInfo")
    /// Opens the advanced search window; `userInfo` carries the root folder,
    /// `recursive` and `focusContent`.
    static let gubuAdvancedSearch = Notification.Name("gubuAdvancedSearch")
    /// Opens a zip/tar archive in a read-only tab; `userInfo["url"]`.
    static let gubuOpenArchive = Notification.Name("gubuOpenArchive")
}

/// Fills the column header's menu: one checked item per column.
@MainActor
private final class ColumnMenuDelegate: NSObject, NSMenuDelegate {
    weak var pane: BrowserPaneViewController?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let name = NSMenuItem(title: NSLocalizedString("Name", comment: "Column header"), action: nil, keyEquivalent: "")
        name.state = .on
        name.isEnabled = false
        menu.addItem(name)
        for column in pane?.choosableColumns ?? [] {
            let item = NSMenuItem(title: column.title, action: #selector(toggle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.identifier.rawValue
            item.state = column.isHidden ? .off : .on
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let reset = NSMenuItem(title: NSLocalizedString("Reset Columns", comment: "Column header menu item"), action: #selector(reset(_:)), keyEquivalent: "")
        reset.target = self
        reset.toolTip = NSLocalizedString("Shows Name, Size, Kind and Date Modified again, in their original order and widths", comment: "Column header menu tooltip")
        menu.addItem(reset)
    }

    @objc private func reset(_ sender: Any?) {
        BrowserPaneViewController.resetColumns()
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var hidden = BrowserPaneViewController.hiddenColumns
        if hidden.contains(id) { hidden.remove(id) } else { hidden.insert(id) }
        BrowserPaneViewController.hiddenColumns = hidden
    }
}


/// Waits a moment after a click on a selected item's name before renaming,
/// so a double-click or a drag can still take over (Finder's slow click).
@MainActor
private final class SlowClickRename {
    private var work: DispatchWorkItem?
    /// When items were last dragged out of the list, in event time.
    private var lastDragBegan: TimeInterval = 0
    /// The last plain click: what it was on, and when, in event time.
    private var lastClick: (target: AnyHashable, time: TimeInterval)?
    /// How soon the second click has to follow the first to rename.
    static let window: TimeInterval = 2.5

    /// Notes a press of the left button, and tells whether it follows a
    /// click on the same item soon enough to rename it.
    func isSecondClick(_ event: NSEvent, on target: AnyHashable) -> Bool {
        let isPlain = event.clickCount == 1
            && event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        let previous = lastClick
        lastClick = isPlain ? (target, event.timestamp) : nil
        guard isPlain, let previous, previous.target == target else { return false }
        return event.timestamp - previous.time <= Self.window
    }

    /// Items are being dragged: a pending rename must not open the name
    /// for editing in the middle of the drag or after the drop.
    func noteDragBegan() {
        cancel()
        lastClick = nil
        lastDragBegan = ProcessInfo.processInfo.systemUptime
    }

    /// Whether the press of `click` turned into a drag.
    func dragBegan(since click: NSEvent) -> Bool { lastDragBegan >= click.timestamp }

    /// Renames after a moment, unless the press of `click` turned into a
    /// drag (the list may only return from the press once the drag has
    /// started or even ended), or the mouse is pressed again by then.
    func schedule(after click: NSEvent, _ action: @escaping () -> Void) {
        cancel()
        guard lastDragBegan < click.timestamp else { return }
        let work = DispatchWorkItem {
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            action()
        }
        self.work = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(NSEvent.doubleClickInterval, 0.5), execute: work)
    }

    func cancel() {
        work?.cancel()
        work = nil
    }
}
