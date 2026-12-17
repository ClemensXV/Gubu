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
    private let observers = ObserverBag()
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
    /// Called with a reversible record after a mutating operation succeeds.
    public var onOperation: ((FileOperationRecord) -> Void)?

    private let pathControl = PathBarControl()
    private let remotePathLabel = NSTextField(labelWithString: "")
    /// Replaces the path bar while the user types a path.
    private let pathEditField = NSTextField()
    private var isEditingPath = false
    private let searchOptionsButton = NSButton()
    /// "Aa" at the right end of the search bar: match case exactly.
    private let caseButton = NSButton()
    static let caseSensitiveKey = "Gubu.searchCaseSensitive"
    private var pathHeight: NSLayoutConstraint?
    private let tableView = ActivatingTableView()
    private let scrollView = NSScrollView()
    private let iconScrollView = NSScrollView()
    private let collectionView = BrowserCollectionView()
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
    private var isRestoringSelection = false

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
    private var archiveProvider: ArchiveFileProvider? {
        model.fileProvider as? ArchiveFileProvider
    }
    /// Selection is remembered by URL so grouping/refresh re-selection is stable.
    private var selectedURLCache: Set<URL> = []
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

        container.addSubview(pathControl)
        container.addSubview(remotePathLabel)
        container.addSubview(pathEditField)
        container.addSubview(searchOptionsButton)
        container.addSubview(searchField)
        container.addSubview(caseButton)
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
            pathControl.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            pathControl.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            pathControl.trailingAnchor.constraint(equalTo: searchOptionsButton.leadingAnchor, constant: -6),
            pathHeight,

            remotePathLabel.leadingAnchor.constraint(equalTo: pathControl.leadingAnchor),
            remotePathLabel.trailingAnchor.constraint(equalTo: searchOptionsButton.leadingAnchor, constant: -6),
            remotePathLabel.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),

            pathEditField.leadingAnchor.constraint(equalTo: pathControl.leadingAnchor),
            pathEditField.trailingAnchor.constraint(equalTo: pathControl.trailingAnchor),
            pathEditField.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),

            searchOptionsButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            searchOptionsButton.centerYAnchor.constraint(equalTo: pathControl.centerYAnchor),
            searchOptionsButton.widthAnchor.constraint(equalToConstant: 22),
            searchOptionsButton.heightAnchor.constraint(equalToConstant: 22),

            searchField.topAnchor.constraint(equalTo: pathControl.bottomAnchor, constant: 2),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: caseButton.leadingAnchor, constant: -4),
            searchBarHeight,

            caseButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            caseButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            caseButton.widthAnchor.constraint(equalToConstant: 26),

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

        view = container
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        reloadView()
        model.reload()
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        fitColumnsToPane()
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
    }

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
        // Files dropped on a folder of the path bar go into that folder.
        pathControl.onDragOperation = { [weak self] info, folder in
            guard let self, self.acceptsFileDrops else { return [] }
            return self.dropOperation(for: info, into: folder)
        }
        pathControl.onDrop = { [weak self] info, folder in
            guard let self, self.acceptsFileDrops else { return false }
            return self.acceptDrop(info, into: folder)
        }
        pathControl.toolTip = NSLocalizedString("Click a folder to open it, or click the current folder to type a path", comment: "Tooltip of the path bar")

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

    private func configureSearchOptionsButton() {
        searchOptionsButton.bezelStyle = .inline
        searchOptionsButton.isBordered = false
        searchOptionsButton.image = NSImage(
            systemSymbolName: "magnifyingglass",
            accessibilityDescription: NSLocalizedString("Search options", comment: "Accessibility label of the search options button")
        )
        searchOptionsButton.toolTip = NSLocalizedString("Search options", comment: "Tooltip of the search options button")
        searchOptionsButton.target = self
        searchOptionsButton.action = #selector(showSearchOptions(_:))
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
    }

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
        layout.itemSize = NSSize(width: 104, height: 104)
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 8, left: 12, bottom: 12, right: 12)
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
        collectionView.registerForDraggedTypes([NSPasteboard.PasteboardType.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        collectionView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: true)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
        collectionView.menu = makeContextMenu()
        collectionView.onActivate = { [weak self] in self?.activate() }
        collectionView.onQuickLook = { [weak self] in self?.performQuickLook() }
        collectionView.onContextMenu = { [weak self] in self?.updateContextMenuItems() }
        collectionView.onOpen = { [weak self] in self?.openSelection() }

        let doubleClick = NSClickGestureRecognizer(
            target: self,
            action: #selector(collectionDoubleClicked(_:))
        )
        doubleClick.numberOfClicksRequired = 2
        collectionView.addGestureRecognizer(doubleClick)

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
        tableView.onQuickLook = { [weak self] in self?.performQuickLook() }
        tableView.onContextMenu = { [weak self] in self?.updateContextMenuItems() }
        tableView.onOpen = { [weak self] in self?.openSelection() }
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))
        tableView.menu = makeContextMenu()
        tableView.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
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

    private static let cloudSeparatorTag = 9_401

    /// Called right before a context menu opens, with the selection final.
    private func updateContextMenuItems() {
        let canRun = runnableSelection != nil
        let hasCloud = !cloudSelection.isEmpty
        for menu in [tableView.menu, collectionView.menu].compactMap({ $0 }) {
            for item in menu.items {
                if item.action == #selector(runInTerminalAction) {
                    item.isHidden = !canRun
                } else if item.action == #selector(downloadCloudAction) || item.action == #selector(removeCloudDownloadAction)
                            || item.tag == Self.cloudSeparatorTag {
                    item.isHidden = !hasCloud
                }
            }
        }
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: NSLocalizedString("Open", comment: "Context menu item"), action: #selector(openSelection), keyEquivalent: "")
        let openWithItem = NSMenuItem(title: NSLocalizedString("Open With", comment: "Context menu submenu"), action: nil, keyEquivalent: "")
        let openWithMenu = NSMenu(title: NSLocalizedString("Open With", comment: "Context menu submenu"))
        openWithMenu.delegate = self
        openWithItem.submenu = openWithMenu
        menu.addItem(openWithItem)
        menu.addItem(withTitle: NSLocalizedString("Edit", comment: "Context menu item: open in external editor"), action: #selector(editSelectionAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Open in Other Pane", comment: "Context menu item"), action: #selector(openInOtherPane), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Open in New Tab in Other Pane", comment: "Context menu item"), action: #selector(openInNewTabInOtherPane), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Show Treemap", comment: "Context menu item: folder sizes as a map"), action: #selector(showTreemapAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Quick Look", comment: "Context menu item"), action: #selector(quickLookAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Get Info", comment: "Context menu item"), action: #selector(getInfoAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Copy Path", comment: "Context menu item"), action: #selector(copyPathAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Cut", comment: "Context menu item"), action: #selector(cut(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Copy", comment: "Context menu item"), action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Paste", comment: "Context menu item"), action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("New Folder", comment: "Context menu item"), action: #selector(newFolderAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Rename…", comment: "Context menu item"), action: #selector(renameAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Duplicate", comment: "Context menu item"), action: #selector(duplicateAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Batch Rename…", comment: "Context menu item"), action: #selector(batchRenameAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Compress", comment: "Context menu item"), action: #selector(compressAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Move to Trash", comment: "Context menu item"), action: #selector(moveToTrashAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Reveal in Finder", comment: "Context menu item"), action: #selector(revealInFinderAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Open in Terminal", comment: "Context menu item"), action: #selector(openInTerminalAction), keyEquivalent: "")
        // These three depend on what is selected. The menu is built once, so
        // they are always in it and `updateContextMenuItems` shows or hides
        // them each time the menu opens.
        menu.addItem(withTitle: NSLocalizedString("Run in Terminal", comment: "Context menu item"), action: #selector(runInTerminalAction), keyEquivalent: "")
        let cloudSeparator = NSMenuItem.separator()
        cloudSeparator.tag = Self.cloudSeparatorTag
        menu.addItem(cloudSeparator)
        menu.addItem(withTitle: NSLocalizedString("Download Now", comment: "Context menu item for cloud files"), action: #selector(downloadCloudAction), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Remove Download", comment: "Context menu item for cloud files"), action: #selector(removeCloudDownloadAction), keyEquivalent: "")
        menu.items.forEach { $0.target = self }

        // Window-level commands: no target, so they travel the responder chain
        // to the window controller, which also validates them (Compare Files
        // needs two files: two here, or one selected on each side).
        menu.insertItem(.separator(), at: 5)
        let compareFiles = NSMenuItem(
            title: NSLocalizedString("Compare Files…", comment: "Context menu item"),
            action: Selector(("compareFiles:")),
            keyEquivalent: ""
        )
        compareFiles.toolTip = NSLocalizedString("Compare two selected files line by line: two files in one pane, or one file in each pane", comment: "File menu item tooltip")
        menu.insertItem(compareFiles, at: 6)
        let compareFolders = NSMenuItem(
            title: NSLocalizedString("Compare Folders…", comment: "File menu item"),
            action: Selector(("compareSelectedFolders:")),
            keyEquivalent: ""
        )
        compareFolders.toolTip = NSLocalizedString("Compare two selected folders and sync them: two folders in one pane, or one folder in each pane", comment: "Context menu tooltip")
        menu.insertItem(compareFolders, at: 7)
        let viewAsText = NSMenuItem(
            title: NSLocalizedString("View as Text", comment: "File menu item"),
            action: Selector(("viewFile:")),
            keyEquivalent: ""
        )
        viewAsText.toolTip = NSLocalizedString("Open the selected file in the text viewer, with line numbers and a formatted Markdown view", comment: "File menu item tooltip")
        menu.insertItem(viewAsText, at: 8)
        let extractHere = NSMenuItem(
            title: NSLocalizedString("Extract Here", comment: "File menu item"),
            action: Selector(("extractHere:")),
            keyEquivalent: ""
        )
        extractHere.toolTip = NSLocalizedString("Unpack the selected archives next to them. Several top-level items get a folder named after the archive.", comment: "File menu item tooltip")
        let extractTo = NSMenuItem(
            title: NSLocalizedString("Extract To…", comment: "File menu item"),
            action: Selector(("extractTo:")),
            keyEquivalent: ""
        )
        extractTo.toolTip = NSLocalizedString("Unpack the selected archive into a folder you choose", comment: "File menu item tooltip")
        let extractOther = NSMenuItem(
            title: NSLocalizedString("Extract to Other Pane", comment: "File menu item"),
            action: Selector(("extractToOtherPane:")),
            keyEquivalent: ""
        )
        extractOther.toolTip = NSLocalizedString("Unpack into the folder shown in the other pane", comment: "File menu item tooltip")
        let extractOtherAs = NSMenuItem(
            title: NSLocalizedString("Extract to Other Pane As…", comment: "File menu item"),
            action: Selector(("extractToOtherPaneAs:")),
            keyEquivalent: ""
        )
        extractOtherAs.toolTip = NSLocalizedString("Unpack into a new folder in the other pane, with a name you choose", comment: "File menu item tooltip")
        let extractMenu = NSMenu(title: NSLocalizedString("Extract", comment: "File menu item"))
        extractMenu.autoenablesItems = true
        [extractHere, extractTo, extractOther, extractOtherAs].forEach(extractMenu.addItem)
        let extractItem = NSMenuItem(title: NSLocalizedString("Extract", comment: "File menu item"), action: nil, keyEquivalent: "")
        extractItem.submenu = extractMenu
        // Its entries are enabled only while archives are selected.
        menu.insertItem(extractItem, at: 9)
        menu.insertItem(TagsMenu.makeItem(), at: 10)
        return menu
    }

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

    private enum Row {
        case group(String)
        case item(FileItem)
    }

    private var rows: [Row] { rowCache }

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
                rememberedSelections[previous] = selectedURLCache
            }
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
                let available = Set(items.map(\.url))
                let remembered = rememberedSelections[model.directory]?
                    .intersection(available) ?? []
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
        applySelection(selection, scroll: shouldScroll)

        if gitDirectory != model.directory {
            gitDirectory = model.directory
            gitSnapshot = nil
        }
        updateStatus()
        updateProgress()
        syncSortDescriptors()
        refreshGitStatus()
        calculateFolderSizesAutomatically()
    }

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
        for url in urls where folderSizes[url] == nil {
            pendingFolderSizes.insert(url)
        }
        reloadRows(containing: Set(urls))
        Task { [weak self] in
            for url in urls {
                guard let self, !cancel.isCancelled, self.model.directory == directory else { return }
                let size = await FolderSizer.size(of: url, cancel: cancel)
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
            tableView.reloadData()
        }
    }

    /// Applies one selection to both list and icon views. Remembering the URLs
    /// keeps the cursor stable across refreshes, sorting and view-mode changes.
    /// Opens the folder that holds `url` and selects it, without taking focus.
    public func reveal(_ url: URL) {
        let parent = url.deletingLastPathComponent()
        // Remembered for when the listing arrives (a new tab is still loading).
        rememberedSelections[parent.standardizedFileURL] = [url]
        rememberedSelections[parent] = [url]
        if parent.standardizedFileURL == model.directory.standardizedFileURL {
            applySelection([url], scroll: true)
            // applySelection is quiet; the preview should follow.
            onSelectionChanged?()
        } else {
            model.navigate(to: parent)
        }
    }

    private func applySelection(_ urls: Set<URL>, scroll: Bool) {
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
        collectionView.selectItems(at: paths, scrollPosition: [])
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

        let selection = selectedItems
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
        guard !urls.isEmpty else { return }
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
        tableView.reloadData()
    }

    public func applyTheme(_ theme: Theme) {
        self.theme = theme
        let background = theme.backgroundColor ?? .controlBackgroundColor
        tableView.backgroundColor = background
        scrollView.backgroundColor = background
        tableView.usesAlternatingRowBackgroundColors = theme.alternateBackground == nil
        iconScrollView.backgroundColor = background
        collectionView.backgroundColors = [background]
        tableView.reloadData()
        collectionView.reloadData()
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
        let selection = selectedURLCache
        tableView.reloadData()
        if model.settings.mode == .icon {
            collectionView.reloadData()
        }
        applySelection(selection, scroll: false)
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
    private var iconSections: [(title: String, items: [FileItem])] { iconSectionCache }

    private func updateProgress() {
        if model.isLoading {
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
        }
    }

    private func updateStatus() {
        onSelectionChanged?()
        let resultsMode = model.isSearchResults
        let count = model.displayItems.count
        let selected = model.settings.mode == .icon
            ? collectionView.selectionIndexPaths.count
            : tableView.selectedRowIndexes.count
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

    private func availableCapacity() -> Int64? {
        guard model.directory.isFileURL else { return nil }
        let values = try? model.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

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
        var urls = Set(selectedItems.map(\.url))
        if adding {
            urls.formUnion(matched)
        } else {
            urls.subtract(matched)
        }
        applySelection(urls, scroll: adding && !matched.isEmpty)
        updateStatus()
        activate()
        return matched.count
    }

    public var selectedItems: [FileItem] {
        if model.settings.mode == .icon {
            let sections = iconSections
            return collectionView.selectionIndexPaths.sorted().compactMap { indexPath -> FileItem? in
                guard indexPath.section < sections.count,
                      indexPath.item < sections[indexPath.section].items.count else { return nil }
                return sections[indexPath.section].items[indexPath.item]
            }
        }
        let rows = self.rows
        return tableView.selectedRowIndexes.compactMap { index in
            guard index < rows.count, case .item(let item) = rows[index] else { return nil }
            return item
        }
    }

    public var focusedItem: FileItem? {
        if model.settings.mode == .icon {
            return selectedItems.first
        }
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
        let visibleSelected = tableView.selectedRowIndexes.intersection(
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
        openSelection()
    }

    @objc private func collectionDoubleClicked(_ sender: NSClickGestureRecognizer) {
        let point = sender.location(in: collectionView)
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

    @objc private func showSearchOptions(_ sender: NSButton) {
        let menu = NSMenu()

        let filter = NSMenuItem(
            title: NSLocalizedString("Filter in This Folder", comment: "Search options menu item"),
            action: #selector(filterFromMenu(_:)),
            keyEquivalent: ""
        )
        filter.target = self
        menu.addItem(filter)
        menu.addItem(.separator())

        // One entry: subfolders, text in files and the rest are options in
        // the window, which keeps them for next time.
        let advanced = NSMenuItem(
            title: NSLocalizedString("Advanced Search…", comment: "Search options menu item"),
            action: #selector(advancedSearchFromMenu(_:)),
            keyEquivalent: ""
        )
        advanced.toolTip = NSLocalizedString("Search this folder and its subfolders by name, extension or text in files", comment: "Tooltip")
        advanced.target = self
        menu.addItem(advanced)

        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: sender.bounds.height + 4),
            in: sender
        )
    }

    @objc private func filterFromMenu(_ sender: Any?) {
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

    @objc func copyPathAction() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let text = items.map { $0.url.path }.joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func getInfoAction() {
        let urls = selectedItems.map(\.url)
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

    @objc func chooseOpenWithApplication(_ sender: Any?) {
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
            OpenWithMenu.open(url, with: application)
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
            userInfo: ["url": item.isBrowsableDirectory ? item.url : item.url.deletingLastPathComponent()]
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

    @objc func newFolderAction() {
        guard !model.isSearchResults, !model.isArchive else {
            NSSound.beep()
            return
        }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("New Folder", comment: "Alert title")
        alert.informativeText = NSLocalizedString("Enter a name for the new folder.", comment: "New folder alert text")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = NSLocalizedString("untitled folder", comment: "Default name for a new folder")
        alert.accessoryView = field
        alert.addButton(withTitle: NSLocalizedString("Create", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let destination = model.directory.appendingPathComponent(name, isDirectory: true)
        let provider: FileProvider = model.isRemote ? model.fileProvider : LocalFileProvider()
        let recordsUndo = !model.isRemote
        let activityID = ActivityLog.shared.begin(title: NSLocalizedString("New Folder", comment: "Activity title"), detail: destination.absoluteString)
        Task {
            do {
                try await provider.createDirectory(at: destination)
                if recordsUndo {
                    onOperation?(
                        FileOperationRecord(
                            kind: .createDirectory,
                            pairs: [.init(source: destination, target: destination)]
                        )
                    )
                }
                ActivityLog.shared.finish(activityID, status: .completed)
                model.reload()
            } catch {
                ActivityLog.shared.finish(activityID, status: .failed, message: error.localizedDescription)
                present(error: error)
            }
        }
    }

    @objc func renameAction() {
        guard !model.isArchive else { NSSound.beep(); return }
        guard let item = focusedItem else { return }
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Rename “%@”", comment: "Rename alert title; %@ is the item name"), item.name)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = item.name
        alert.accessoryView = field
        alert.addButton(withTitle: NSLocalizedString("Rename", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != item.name else { return }
        let destination = item.url.deletingLastPathComponent().appendingPathComponent(newName)
        let provider: FileProvider = model.isRemote ? model.fileProvider : LocalFileProvider()
        let record = FileOperationRecord(kind: .rename, pairs: [.init(source: item.url, target: destination)])
        let recordsUndo = !model.isRemote
        let activityID = ActivityLog.shared.begin(title: record.title, detail: String(format: NSLocalizedString("to “%@”", comment: "Activity detail; %@ is the new name or destination folder"), newName))
        let isRemote = model.isRemote
        let caseOnly = newName.lowercased() == item.name.lowercased()
        Task {
            do {
                // Servers rename over an existing item without a word; a
                // local rename refuses on its own.
                if isRemote, !caseOnly, (try? await provider.metadata(for: destination)) != nil {
                    throw FileProviderError.alreadyExists(destination)
                }
                try await provider.move(item.url, to: destination)
                if recordsUndo {
                    onOperation?(record)
                }
                ActivityLog.shared.finish(activityID, status: .completed)
                model.reload()
            } catch {
                ActivityLog.shared.finish(activityID, status: .failed, message: error.localizedDescription)
                present(error: error)
            }
        }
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
        let provider = LocalFileProvider()
        let items = selectedItems
        guard !items.isEmpty else { return }

        let planned = items.map { ($0.url, Self.uniqueDestination(for: $0.url)) }
        let record = FileOperationRecord(
            kind: .copy,
            pairs: planned.map { .init(source: $0.0, target: $0.1) }
        )
        let activityID = ActivityLog.shared.begin(
            title: record.title,
            detail: planned.count == 1
                ? NSLocalizedString("1 item in place", comment: "Activity detail for Duplicate")
                : String(format: NSLocalizedString("%ld items in place", comment: "Activity detail for Duplicate"), planned.count)
        )

        Task {
            var copied: [FileOperationRecord.Pair] = []
            var failures: [String] = []
            for (source, destination) in planned {
                do {
                    try await provider.copy(source, to: destination)
                    copied.append(.init(source: source, target: destination))
                } catch {
                    failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
                    present(error: error)
                }
            }
            if !copied.isEmpty {
                onOperation?(FileOperationRecord(kind: .copy, pairs: copied))
            }
            ActivityLog.shared.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first
            )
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

    @objc func moveToTrashAction() {
        guard !model.isArchive else { NSSound.beep(); return }
        let items = selectedItems
        guard !items.isEmpty else { return }

        if model.isRemote {
            deleteRemoteSelection(items)
            return
        }
        // A volume without a Trash (many network shares): say that deleting
        // is final there and ask for that, instead of failing item by item.
        let expectsNoTrash = items.allSatisfy { !LocalFileProvider.volumeHasTrash(for: $0.url) }
        if expectsNoTrash {
            guard confirmPermanentDelete(items) else { return }
        } else {
            guard confirmTrash(items) else { return }
        }
        let provider = LocalFileProvider()

        let title = FileOperationRecord(
            kind: .trash,
            pairs: items.map { .init(source: $0.url, target: $0.url) }
        ).title
        let detail = items.count == 1
            ? items[0].url.deletingLastPathComponent().path
            : String(format: NSLocalizedString("%ld items", comment: "Item count"), items.count)
        let activityID = ActivityLog.shared.begin(title: title, detail: detail)

        Task {
            var pairs: [FileOperationRecord.Pair] = []
            var failures: [String] = []
            var withoutTrash: [FileItem] = []
            for item in items {
                do {
                    let trashed = try await provider.trash(item.url)
                    pairs.append(.init(source: item.url, target: trashed))
                } catch FileProviderError.noTrash {
                    withoutTrash.append(item)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                    present(error: error)
                }
            }
            // No Trash there: delete for good, but only with a yes to that.
            if !withoutTrash.isEmpty, expectsNoTrash || confirmPermanentDelete(withoutTrash) {
                for item in withoutTrash {
                    do {
                        try await provider.delete(item.url)
                    } catch {
                        failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                        present(error: error)
                    }
                }
            }
            if !pairs.isEmpty {
                onOperation?(FileOperationRecord(kind: .trash, pairs: pairs))
            }
            ActivityLog.shared.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first
            )
            model.reload()
        }
    }

    /// For volumes without a Trash: deleting is final and has to be confirmed.
    private func confirmPermanentDelete(_ items: [FileItem]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Delete “%@” permanently?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Delete %ld items permanently?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("This volume has no Trash. Deleting here is final and cannot be undone.", comment: "Permanent delete confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Delete Permanently", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Trashing requires explicit confirmation: from a two-pane manager it is
    /// easy to trigger by accident.
    private func confirmTrash(_ items: [FileItem]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Move “%@” to the Trash?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Move %ld items to the Trash?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("You can restore deleted items from the Trash.", comment: "Trash confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Move to Trash", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func deleteRemoteSelection(_ items: [FileItem]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Delete “%@” permanently?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Delete %ld items permanently?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("Remote items do not use the local Trash and cannot be restored.", comment: "Remote delete confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Delete", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let provider = model.fileProvider
        let title = items.count == 1
            ? String(format: NSLocalizedString("Delete “%@”", comment: "Activity title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Delete %ld remote items", comment: "Activity title"), items.count)
        let activityID = ActivityLog.shared.begin(title: title, detail: model.directory.absoluteString)

        Task { [weak self] in
            var failures: [String] = []
            for item in items {
                do {
                    try await provider.delete(item.url)
                } catch {
                    failures.append("\(item.name): \(error.localizedDescription)")
                }
            }
            ActivityLog.shared.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first
            )
            if let first = failures.first {
                self?.presentMessage(
                    title: failures.count == 1
                        ? NSLocalizedString("An item could not be deleted", comment: "Alert title")
                        : String(format: NSLocalizedString("%ld items could not be deleted", comment: "Alert title"), failures.count),
                    message: first
                )
            }
            self?.model.reload()
        }
    }

    /// Uploads local files/folders into `directory` on this remote pane.
    public func uploadSelection(_ sources: [URL], to directory: URL? = nil) {
        guard model.isRemote, let transfer = remoteTransfer else {
            NSSound.beep()
            return
        }
        let destination = directory ?? model.directory
        guard !sources.isEmpty else { return }

        let title = sources.count == 1
            ? String(format: NSLocalizedString("Upload “%@”", comment: "Activity title; %@ is the item name"), sources[0].lastPathComponent)
            : String(format: NSLocalizedString("Upload %ld items", comment: "Activity title"), sources.count)
        let activityID = ActivityLog.shared.begin(title: title, detail: destination.absoluteString)

        Task { [weak self] in
            guard let self else { return }
            var failures: [String] = []
            for source in sources {
                do {
                    let target = try await self.uniqueRemoteDestination(
                        named: source.lastPathComponent,
                        in: destination
                    )
                    try await self.uploadLocalItem(source, to: target, using: transfer)
                } catch {
                    failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
                }
            }
            ActivityLog.shared.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first
            )
            if let first = failures.first {
                self.presentMessage(
                    title: failures.count == 1
                        ? NSLocalizedString("An item could not be uploaded", comment: "Alert title")
                        : String(format: NSLocalizedString("%ld items failed", comment: "Alert title"), failures.count),
                    message: first
                )
            }
            self.model.reload()
        }
    }

    private func uploadLocalItem(
        _ source: URL,
        to target: URL,
        using transfer: RemoteFileTransferring
    ) async throws {
        let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        if isDirectory {
            do {
                try await model.fileProvider.createDirectory(at: target)
            } catch {
                // Merging into an existing folder is fine; keep walking it.
            }
            let children = try FileManager.default.contentsOfDirectory(
                at: source,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )
            for child in children {
                try await uploadLocalItem(
                    child,
                    to: target.appendingPathComponent(child.lastPathComponent),
                    using: transfer
                )
            }
        } else {
            try await transfer.upload(source, to: target)
        }
    }

    private func uniqueRemoteDestination(named name: String, in directory: URL) async throws -> URL {
        var candidate = directory.appendingPathComponent(name)
        var index = 1
        while (try? await model.fileProvider.metadata(for: candidate)) != nil {
            let suffix = index == 1 ? " copy" : " copy \(index)"
            let nsName = name as NSString
            let base = nsName.deletingPathExtension
            let ext = nsName.pathExtension
            let newName = ext.isEmpty ? base + suffix : base + suffix + "." + ext
            candidate = directory.appendingPathComponent(newName)
            index += 1
        }
        return candidate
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
    private var runnableSelection: URL? {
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

        let title = items.count == 1
            ? String(format: NSLocalizedString("Extract “%@”", comment: "Activity title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Extract %ld items", comment: "Activity title"), items.count)
        let activityID = ActivityLog.shared.begin(title: title, detail: destination.path)

        Task { [weak self] in
            guard let self else { return }
            var pairs: [FileOperationRecord.Pair] = []
            var failures: [String] = []
            for item in items {
                let target = FileTransfer.uniqueDestination(
                    for: destination.appendingPathComponent(item.name)
                )
                do {
                    try await provider.extract(provider.relativePath(for: item.url), to: target)
                    pairs.append(.init(source: item.url, target: target))
                } catch {
                    failures.append("\(item.name): \(error.localizedDescription)")
                }
            }
            if !pairs.isEmpty {
                self.onOperation?(FileOperationRecord(kind: .copy, pairs: pairs))
            }
            ActivityLog.shared.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first
            )
            if let first = failures.first {
                self.presentMessage(
                    title: failures.count == 1
                        ? NSLocalizedString("An item could not be extracted", comment: "Alert title")
                        : String(format: NSLocalizedString("%ld items failed", comment: "Alert title"), failures.count),
                    message: first
                )
            }
        }
    }

    /// Downloads the remote selection into a local folder (normally the other
    /// pane). Directories are walked with the same provider.
    public func downloadSelection(to destination: URL) {
        guard model.isRemote, let transfer = remoteTransfer else {
            NSSound.beep()
            return
        }
        let items = selectedItems
        guard !items.isEmpty else { return }

        let title = items.count == 1
            ? String(format: NSLocalizedString("Download “%@”", comment: "Activity title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Download %ld items", comment: "Activity title"), items.count)
        let activityID = ActivityLog.shared.begin(title: title, detail: destination.path)

        Task { [weak self] in
            guard let self else { return }
            var pairs: [FileOperationRecord.Pair] = []
            var failures: [String] = []

            for item in items {
                let target = FileTransfer.uniqueDestination(
                    for: destination.appendingPathComponent(item.name)
                )
                do {
                    try await self.downloadRemoteItem(item, to: target, using: transfer)
                    pairs.append(.init(source: item.url, target: target))
                } catch {
                    failures.append("\(item.name): \(error.localizedDescription)")
                }
            }

            if !pairs.isEmpty {
                self.onOperation?(FileOperationRecord(kind: .copy, pairs: pairs))
            }
            ActivityLog.shared.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first
            )
            if let first = failures.first {
                self.presentMessage(
                    title: failures.count == 1
                        ? NSLocalizedString("An item could not be downloaded", comment: "Alert title")
                        : String(format: NSLocalizedString("%ld items failed", comment: "Alert title"), failures.count),
                    message: first
                )
            }
        }
    }

    private func downloadRemoteItem(
        _ item: FileItem,
        to target: URL,
        using transfer: RemoteFileTransferring
    ) async throws {
        if item.isDirectory {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            let children = try await model.fileProvider.list(
                item.url,
                options: ListOptions(showHidden: true)
            )
            for child in children {
                try await downloadRemoteItem(
                    child,
                    to: target.appendingPathComponent(child.name),
                    using: transfer
                )
            }
        } else {
            try await transfer.download(item.url, to: target)
        }
    }

    static func uniqueDestination(for url: URL) -> URL {
        FileTransfer.uniqueDestination(for: url)
    }

    // MARK: - Public command surface (used by MainWindowController)

    public func performNewFolder() { newFolderAction() }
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
    public func transfer(
        sources: [URL],
        to destination: URL,
        kind: TransferKind,
        onFinish: ((TransferOutcome) -> Void)? = nil
    ) {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let destinationPath = destination.standardizedFileURL.path
        let inPlace = Set(
            sources
                .filter { $0.deletingLastPathComponent().standardizedFileURL.path == destinationPath }
                .map(\.path)
        )

        // Moving an item into its own folder is a no-op; copying one there is a
        // duplicate, so those sources never take part in the conflict dialog.
        var policies: [URL: TransferConflictPolicy] = [:]
        var pending = sources
        if kind == .move {
            pending = sources.filter { !inPlace.contains($0.path) }
        } else {
            for source in sources where inPlace.contains(source.path) {
                policies[source] = .keepBoth
            }
        }
        guard !pending.isEmpty else { return }

        let undecided = pending.filter { policies[$0] == nil }
        let conflicts = FileTransfer.conflicts(for: undecided, in: destination)
        guard let answers = resolveConflicts(conflicts, in: destination) else { return }
        for (url, policy) in answers {
            policies[url] = policy
        }
        // Merging folders: ask once what happens to files found on both sides.
        var mergeFiles: MergeFilePolicy = .keepNewer
        let merged = answers.filter { $0.value == .merge }.map(\.key)
        if !merged.isEmpty {
            let shared = merged.flatMap {
                FileTransfer.mergeFileConflicts(source: $0, target: destination.appendingPathComponent($0.lastPathComponent))
            }
            if !shared.isEmpty {
                guard let choice = askMergeFilePolicy(shared) else { return }
                mergeFiles = choice
            }
        }

        let operationKind: FileOperationRecord.Kind = kind == .copy ? .copy : .move
        let activityTitle = FileOperationRecord(
            kind: operationKind,
            pairs: pending.map {
                .init(source: $0, target: destination.appendingPathComponent($0.lastPathComponent))
            }
        ).title
        let destinationName = destination.lastPathComponent
        let initialDetail = pending.count == 1
            ? String(format: NSLocalizedString("to “%@”", comment: "Activity detail; %@ is the new name or destination folder"), destinationName)
            : String(format: NSLocalizedString("%1$ld items to “%2$@”", comment: "Activity detail; count and destination folder"), pending.count, destinationName)
        let activityID = ActivityLog.shared.begin(title: activityTitle, detail: initialDetail)

        let token = CancellationToken()
        TransferQueue.shared.opened(token)
        let row = beginTransfer(
            verb: kind == .copy
                ? NSLocalizedString("Copying", comment: "Status bar verb while copying files")
                : NSLocalizedString("Moving", comment: "Status bar verb while moving files"),
            token: token
        )

        Task {
            await TransferQueue.shared.waitForTurn(token) { row.showWaiting() }
            // While this transfer waited, an earlier one may have put items
            // with the same names there. Nobody was asked about those yet:
            // ask now instead of replacing them unseen.
            var policies = policies
            if !token.isCancelled {
                let late = FileTransfer.conflicts(for: pending.filter { policies[$0] == nil }, in: destination)
                if let answers = resolveConflicts(late, in: destination) {
                    for (url, policy) in answers { policies[url] = policy }
                } else {
                    token.cancel()
                }
            }
            let outcome = await FileTransfer().transfer(
                pending,
                to: destination,
                kind: kind,
                policy: .replace,
                policies: policies,
                mergeFiles: mergeFiles,
                isCancelled: { token.isCancelled },
                progress: { value in
                    Task { @MainActor in
                        row.show(value)
                        let current = value.currentName.isEmpty
                            ? initialDetail
                            : String(format: NSLocalizedString("“%1$@” → “%2$@”", comment: "Activity detail; item name and destination folder"), value.currentName, destinationName)
                        ActivityLog.shared.update(activityID, detail: current, fraction: value.fraction)
                    }
                }
            )
            endTransfer(row)
            TransferQueue.shared.finished(token)
            if !outcome.cancelled, let failure = outcome.failures.first {
                presentMessage(
                    title: outcome.failures.count == 1
                        ? NSLocalizedString("An item could not be transferred", comment: "Alert title")
                        : String(format: NSLocalizedString("%ld items could not be transferred", comment: "Alert title"), outcome.failures.count),
                    message: "\(failure.url.lastPathComponent): \(failure.reason)"
                )
            }
            // A cancelled move: put it all back, or keep what has moved.
            // The item that was moving when Esc came stays where it was.
            var undone = false
            var keptPartial: URL?
            // Cancelled because the app is quitting: no questions. What is
            // finished stays, the unfinished folder is dropped.
            let quitting = TransferQueue.shared.isQuitting
            if kind == .move, outcome.cancelled, outcome.hasFinishedWork, !quitting {
                if askUndoCancelledMove(outcome, of: pending.count) {
                    let failures = await Task.detached { () -> [(url: URL, reason: String)] in
                        if let partial = outcome.partial { FileTransfer.discardPartial(partial) }
                        return FileTransfer.undoMove(outcome)
                    }.value
                    undone = true
                    if let failure = failures.first {
                        presentMessage(
                            title: NSLocalizedString("Not everything could be moved back", comment: "Alert title"),
                            message: "\(failure.url.lastPathComponent): \(failure.reason)"
                        )
                    }
                }
            }
            // A cancelled copy: keep what was copied, or take it back.
            if kind == .copy, outcome.cancelled, outcome.hasFinishedWork, !quitting {
                if askUndoCancelledCopy(outcome, of: pending.count, into: destinationName) {
                    let failures = await Task.detached { () -> [(url: URL, reason: String)] in
                        if let partial = outcome.partial { FileTransfer.discardPartial(partial) }
                        return FileTransfer.undoCopy(outcome)
                    }.value
                    undone = true
                    if let failure = failures.first {
                        presentMessage(
                            title: NSLocalizedString("Not everything could be moved to the Trash", comment: "Alert title"),
                            message: "\(failure.url.lastPathComponent): \(failure.reason)"
                        )
                    }
                }
            }
            // Kept: the half-done folder becomes visible as "… (incomplete)".
            if let partial = outcome.partial, quitting {
                await Task.detached { FileTransfer.discardPartial(partial) }.value
            } else if let partial = outcome.partial, !undone {
                let name = String(
                    format: NSLocalizedString("%@ (incomplete)", comment: "Name of a folder whose copy was cancelled halfway; %@ is the folder name"),
                    partial.target.lastPathComponent
                )
                do {
                    keptPartial = try FileTransfer.keepPartial(partial, named: name)
                } catch {
                    FileTransfer.discardPartial(partial)
                    presentMessage(
                        title: NSLocalizedString("The unfinished folder could not be kept", comment: "Alert title"),
                        message: error.localizedDescription
                    )
                }
            }
            if !outcome.pairs.isEmpty || keptPartial != nil, !undone {
                var pairs = outcome.pairs.map { FileOperationRecord.Pair(source: $0.source, target: $0.target) }
                // Undoing a copy also takes back the unfinished folder; a move
                // left its source in place, so there is nothing to move back.
                if kind == .copy, let kept = keptPartial, let partial = outcome.partial {
                    pairs.append(.init(source: partial.source, target: kept))
                }
                // Undo also brings back what this transfer replaced.
                let replaced = outcome.replaced.map { FileOperationRecord.Pair(source: $0.target, target: $0.trashed) }
                onOperation?(FileOperationRecord(kind: operationKind, pairs: pairs, replaced: replaced))
            }

            let status: ActivityStatus = outcome.cancelled
                ? .cancelled
                : (outcome.failures.isEmpty ? .completed : .failed)
            let message = outcome.failures.first.map { "\($0.url.lastPathComponent): \($0.reason)" }
            let finalDetail = outcome.cancelled
                ? String(format: NSLocalizedString("Cancelled after %1$ld of %2$ld items", comment: "Activity detail"), outcome.pairs.count, pending.count)
                : String(format: NSLocalizedString("%1$ld of %2$ld items to “%3$@”", comment: "Activity detail; counts and destination folder"), outcome.pairs.count, pending.count, destinationName)
            ActivityLog.shared.update(activityID, detail: finalDetail)
            ActivityLog.shared.finish(activityID, status: status, message: message)

            model.reload()
            onFinish?(outcome)
            TransferQueue.shared.closed(token)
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
        super.cancelOperation(sender)
    }

    /// Asks the user how to resolve existing destination names, one conflict at
    /// a time. Returns a per-item map, or `nil` when the user cancels.
    private func resolveConflicts(
        _ conflicts: [URL],
        in destination: URL
    ) -> [URL: TransferConflictPolicy]? {
        guard !conflicts.isEmpty else { return [:] }

        var answers: [URL: TransferConflictPolicy] = [:]
        // "Merge" with "apply to all" covers the remaining folder pairs only.
        var mergeRemainingFolders = false
        for (index, source) in conflicts.enumerated() {
            if mergeRemainingFolders, FileTransfer.canMerge(source, into: destination) {
                answers[source] = .merge
                continue
            }
            let alert = NSAlert()
            alert.messageText = String(
                format: NSLocalizedString("An item named “%1$@” already exists in “%2$@”.", comment: "Conflict alert; item name and destination folder"),
                source.lastPathComponent,
                destination.lastPathComponent
            )
            alert.informativeText = conflicts.count == 1
                ? NSLocalizedString("Choose how to handle the existing item.", comment: "Conflict alert text")
                : String(format: NSLocalizedString("Conflict %1$ld of %2$ld.", comment: "Conflict alert text"), index + 1, conflicts.count)
            // Two folders can also be merged; that is then the first choice.
            let canMerge = FileTransfer.canMerge(source, into: destination)
            if canMerge {
                alert.informativeText += " " + NSLocalizedString("Merge puts the contents of both folders together, at every depth.", comment: "Conflict alert text for folders")
                alert.addButton(withTitle: NSLocalizedString("Merge", comment: "Conflict alert button"))
            }
            alert.addButton(withTitle: NSLocalizedString("Keep Both", comment: "Conflict alert button"))
            alert.addButton(withTitle: NSLocalizedString("Replace", comment: "Conflict alert button"))
            alert.addButton(withTitle: NSLocalizedString("Skip", comment: "Conflict alert button"))
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
            let choices: [TransferConflictPolicy] = (canMerge ? [.merge] : []) + [.keepBoth, .replace, .skip]

            if conflicts.count > 1 {
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = NSLocalizedString("Apply to all remaining conflicts", comment: "Conflict alert checkbox")
            }

            let response = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard response >= 0, response < choices.count else { return nil }
            let policy = choices[response]

            if alert.suppressionButton?.state == .on {
                if policy == .merge {
                    // Merge only fits folder pairs. Files and other items
                    // are still asked about, one by one: nothing is
                    // replaced that the user has not seen.
                    mergeRemainingFolders = true
                } else {
                    for remaining in conflicts[index...] where answers[remaining] == nil {
                        answers[remaining] = policy
                    }
                    return answers
                }
            }
            answers[source] = policy
        }
        return answers
    }

    /// After Esc during a move: true to undo the part that already moved.
    private func askUndoCancelledMove(_ outcome: TransferOutcome, of total: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Moving was cancelled", comment: "Alert title")
        var text: String
        if let last = outcome.pairs.last {
            text = String(
                format: NSLocalizedString("%1$ld of %2$ld items were moved. The last one was “%3$@”, now in “%4$@”.", comment: "Cancelled move; counts, file name, folder name"),
                outcome.pairs.count, total, last.source.lastPathComponent, last.target.deletingLastPathComponent().lastPathComponent
            )
        } else {
            text = String(format: NSLocalizedString("0 of %ld items were moved.", comment: "Cancelled move; total count"), total)
        }
        if let partial = outcome.partial {
            text += " " + partialText(partial)
        }
        text += "\n\n" + NSLocalizedString("The item that was moving when you cancelled is still in its old place. Undo puts everything back as it was, including files that were replaced.", comment: "Cancelled move explanation")
        alert.informativeText = text
        alert.addButton(withTitle: NSLocalizedString("Undo the Move", comment: "Cancelled move button"))
        alert.addButton(withTitle: NSLocalizedString("Keep What Was Moved", comment: "Cancelled move button"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// "“Photos” is half done (812 of 1,200 files); kept, it is named “Photos (incomplete)”."
    private func partialText(_ partial: PartialTransfer) -> String {
        let name = partial.target.lastPathComponent
        return String(
            format: NSLocalizedString("“%1$@” was half done (%2$ld of %3$ld files). If you keep it, it is named “%4$@”.", comment: "Cancelled transfer; folder name, files done, files total, new name"),
            name, partial.filesCopied, partial.filesTotal,
            String(format: NSLocalizedString("%@ (incomplete)", comment: "Name of a folder whose copy was cancelled halfway; %@ is the folder name"), name)
        )
    }

    /// After a cancelled copy: keep the items already copied, or move them to
    /// the Trash. Returns true for the Trash.
    private func askUndoCancelledCopy(_ outcome: TransferOutcome, of total: Int, into folder: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Copying was cancelled", comment: "Alert title")
        var text = String(
            format: NSLocalizedString("%1$ld of %2$ld items were already copied to “%3$@”.", comment: "Cancelled copy; counts and folder name"),
            outcome.pairs.count, total, folder
        )
        if let partial = outcome.partial {
            text += " " + partialText(partial)
        }
        text += "\n\n" + NSLocalizedString("Move to Trash takes back everything copied and brings back files it replaced.", comment: "Cancelled copy explanation")
        alert.informativeText = text
        alert.addButton(withTitle: NSLocalizedString("Keep What Was Copied", comment: "Cancelled copy button"))
        alert.addButton(withTitle: NSLocalizedString("Move to Trash", comment: "Cancelled copy button"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Asked once per merge: what to do with files that exist in both folders.
    private func askMergeFilePolicy(_ shared: [URL]) -> MergeFilePolicy? {
        let alert = NSAlert()
        alert.messageText = shared.count == 1
            ? String(format: NSLocalizedString("“%@” exists in both folders.", comment: "Merge alert title; file name"), shared[0].lastPathComponent)
            : String(format: NSLocalizedString("%ld files exist in both folders.", comment: "Merge alert title; count"), shared.count)
        let names = shared.prefix(5).map { "• " + $0.lastPathComponent }.joined(separator: "\n")
        alert.informativeText = names + (shared.count > 5 ? "\n…" : "") + "\n\n"
            + NSLocalizedString("Keep Newer keeps whichever version was changed last.", comment: "Merge alert text")
        let choices: [(String, MergeFilePolicy)] = [
            (NSLocalizedString("Keep Newer", comment: "Merge alert button"), .keepNewer),
            (NSLocalizedString("Replace All", comment: "Merge alert button"), .replace),
            (NSLocalizedString("Keep Both", comment: "Conflict alert button"), .keepBoth),
            (NSLocalizedString("Skip", comment: "Conflict alert button"), .skip)
        ]
        for (title, _) in choices { alert.addButton(withTitle: title) }
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        let response = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard response >= 0, response < choices.count else { return nil }
        return choices[response].1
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
        guard !model.isRemote else { NSSound.beep(); return }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        FileClipboard.shared.write(urls, mode: .copy)
    }

    @objc public func cut(_ sender: Any?) {
        guard !model.isRemote, !model.isArchive else { NSSound.beep(); return }
        let urls = selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        FileClipboard.shared.write(urls, mode: .cut)
    }

    @objc public func paste(_ sender: Any?) {
        guard !model.isSearchResults, !model.isRemote, !model.isArchive else {
            NSSound.beep()
            return
        }
        let clipboard = FileClipboard.shared
        let destination = model.directory
        let kind: TransferKind = clipboard.isCut ? .move : .copy

        let urls = clipboard.urls
        // Cutting into the folder the items already live in is a no-op.
        let sources = kind == .move
            ? urls.filter { $0.deletingLastPathComponent().standardizedFileURL != destination.standardizedFileURL }
            : urls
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
        let sources = clipboard.urls.filter { $0.deletingLastPathComponent().standardizedFileURL != destination.standardizedFileURL }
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
        let folder = ArchiveExtractor.uniqueURL(model.directory.appendingPathComponent(name, isDirectory: true))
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

    private func presentMessage(title: String, message: String) {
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
            if component == nil || component === cell.pathComponentCells.last {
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
        menu.delegate = self
        return menu
    }

    @objc private func copyPath(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }
}

/// Draws theme rows: background, alternating tint and a rounded selection
/// fill. Falls back to AppKit drawing when a theme leaves a color unspecified.
private final class ThemedRowView: NSTableRowView {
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
        didSet { needsDisplay = true }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard let background = theme.backgroundColor else {
            super.drawBackground(in: dirtyRect)
            return
        }
        let color = (isAlternateRow ? theme.alternateBackgroundColor : nil) ?? background
        color.setFill()
        dirtyRect.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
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
private final class ActivatingTableView: NSTableView {
    var onContextMenu: (() -> Void)?
    var onActivate: (() -> Void)?
    var onQuickLook: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        // As in Finder's list: dragging from a file's name or icon moves the
        // files; dragging from anywhere else draws a selection frame.
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let point = convert(event.locationInWindow, from: nil)
        guard event.clickCount == 1, flags.isSubset(of: [.command, .shift]), !isOnItem(point) else {
            super.mouseDown(with: event)
            return
        }
        trackSelectionFrame(from: point, mouseDown: event, flags: flags)
    }

    /// As in Finder: a right-click on a row outside the selection selects
    /// that row first, so the menu acts on what was clicked; inside the
    /// selection it acts on all of it; on empty space nothing stays selected.
    override func menu(for event: NSEvent) -> NSMenu? {
        onActivate?()
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row < 0 {
            deselectAll(nil)
        } else if !selectedRowIndexes.contains(row), delegate?.tableView?(self, shouldSelectRow: row) != false {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        onContextMenu?()
        return super.menu(for: event)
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
        let initial = selectedRowIndexes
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
            } else if flags.contains(.shift) {
                selection = initial.union(touched)
            } else {
                selection = touched
            }
            if selection != selectedRowIndexes {
                selectRowIndexes(selection, byExtendingSelection: false)
            }
        }
    }

    var onOpen: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // A key the user gave a menu command (⌥J, ⌃R, F5 …) must reach the
        // menu before type-select turns it into a letter.
        if MenuKeyRouting.performMenuKey(event) { return }
        // ⌘↓ opens the selection, as in Finder.
        if event.keyCode == 125, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]) == .command,
           let onOpen {
            onOpen()
            return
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
private final class SelectionFrameView: NSView {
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
enum MenuKeyRouting {
    /// "+" and "−" open Select by Pattern and Deselect by Pattern, as in
    /// two-pane commanders.
    static func performPatternKey(_ event: NSEvent, from sender: Any) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.characters {
        case "+": return NSApp.sendAction(Selector(("selectByPattern:")), to: nil, from: sender)
        case "-": return NSApp.sendAction(Selector(("deselectByPattern:")), to: nil, from: sender)
        default: return false
        }
    }

    static func performMenuKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        let isFunctionKey = (event.charactersIgnoringModifiers?.unicodeScalars.first?.value).map { (0xF704...0xF70F).contains($0) } ?? false
        guard !flags.isEmpty || isFunctionKey, !flags.contains(.command) else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }
}

/// Unpacks archive items dragged out of an archive tab into the folder the
/// drop receiver names (Finder, another Gubu pane, the desktop).
/// macOS calls these methods on background queues, so none of them may be
/// bound to the main actor.
final class ArchivePromiseWriter: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    static let shared = ArchivePromiseWriter()

    struct Item {
        let name: String
        let path: String
        let provider: ArchiveFileProvider
    }

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (provider.userInfo as? Item)?.name ?? "Untitled"
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let item = provider.userInfo as? Item else { completionHandler(nil); return }
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        Task.detached {
            do { try await item.provider.extract(item.path, to: url) } catch { failure = error }
            semaphore.signal()
        }
        semaphore.wait()
        completionHandler(failure)
    }
}

// MARK: - Icon view

/// Collection view that reports activation, open-on-double-click and Space
/// the same way the table does.
private final class BrowserCollectionView: NSCollectionView {
    var onContextMenu: (() -> Void)?
    var onActivate: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onOpen: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    /// As in the list: a right-click on a tile outside the selection selects
    /// it first; on empty space nothing stays selected.
    override func menu(for event: NSEvent) -> NSMenu? {
        onActivate?()
        let clicked = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if clicked == nil || !selectionIndexPaths.contains(clicked!) {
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

    override func keyDown(with event: NSEvent) {
        if MenuKeyRouting.performMenuKey(event) { return }
        if event.keyCode == 125, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]) == .command,
           let onOpen {
            onOpen()
            return
        }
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

/// One file tile: icon above a two-line, centered name.
private final class IconItemView: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("IconItem")

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let badgeView = NSView()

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
        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            iconView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 60),
            iconView.heightAnchor.constraint(equalToConstant: 60),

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

    func configure(name: String, image: NSImage, badgeColor: NSColor? = nil, badgeTip: String? = nil) {
        nameLabel.stringValue = name
        iconView.image = image
        badgeView.layer?.backgroundColor = badgeColor?.cgColor
        badgeView.isHidden = badgeColor == nil
        view.toolTip = badgeTip.map { "\(name) — \($0)" } ?? name
    }

    /// The inactive pane must not show a cursor at all.
    var hidesSelection = false {
        didSet { updateBackground() }
    }

    override var isSelected: Bool {
        didSet { updateBackground() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateBackground() }
    }

    private func updateBackground() {
        let selected = (isSelected || highlightState == .forSelection) && !hidesSelection
        let dropTarget = highlightState == .asDropTarget
        view.layer?.cornerRadius = 6
        view.layer?.backgroundColor = dropTarget
            ? NSColor.gubuAccent.withAlphaComponent(0.25).cgColor
            : selected
                ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.22).cgColor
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
        let status = gitStatus(for: file)
        tile.configure(
            name: file.name,
            image: icon(for: file),
            badgeColor: status.map(gitBadgeColor(for:)),
            badgeTip: status?.summary
        )
        return tile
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
        guard !isRestoringSelection else { return }
        selectedURLCache = Set(selectedItems.map(\.url))
        updateStatus()
        activate()
    }

    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        guard !isRestoringSelection else { return }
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

    public func collectionView(
        _ collectionView: NSCollectionView,
        pasteboardWriterForItemAt indexPath: IndexPath
    ) -> NSPasteboardWriting? {
        guard indexPath.section < iconSections.count,
              indexPath.item < iconSections[indexPath.section].items.count else { return nil }
        let item = iconSections[indexPath.section].items[indexPath.item]
        if model.isArchive { return archivePromise(for: item) }
        guard !model.isRemote else { return nil }
        return item.url as NSURL
    }

    public func collectionView(
        _ collectionView: NSCollectionView,
        validateDrop draggingInfo: NSDraggingInfo,
        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        guard !model.isRemote, !model.isArchive else { return [] }
        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        if let indexPath = collectionView.indexPathForItem(at: point),
           let folder = folderTarget(iconIndexPath: indexPath, info: draggingInfo) {
            proposedDropIndexPath.pointee = indexPath as NSIndexPath
            proposedDropOperation.pointee = .on
            return dragOperation(for: draggingInfo, destination: folder)
        }
        return dragOperation(for: draggingInfo, destination: model.directory)
    }

    public func collectionView(
        _ collectionView: NSCollectionView,
        acceptDrop draggingInfo: NSDraggingInfo,
        indexPath: IndexPath,
        dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        guard !model.isRemote, !model.isArchive else { return false }
        let folder = dropOperation == .on ? folderTarget(iconIndexPath: indexPath, info: draggingInfo) : nil
        if receivePromises(draggingInfo, into: folder ?? model.directory) { return true }
        guard let urls = draggingInfo.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return false
        }
        performDrop(urls, destination: folder ?? model.directory)
        return true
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
        selectedURLCache = Set(selectedItems.map(\.url))
        updateStatus()
        if tableView.selectedRowIndexes.isEmpty == false {
            activate()
        }
    }

    // MARK: - Drag & drop

    /// While files are dragged from a list, the tab bars widen their +
    /// button into a target for "open as a new tab".
    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        NotificationCenter.default.post(name: .gubuFileDragChanged, object: nil, userInfo: ["active": true])
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        NotificationCenter.default.post(name: .gubuFileDragChanged, object: nil, userInfo: ["active": false])
    }

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let rows = self.rows
        guard row < rows.count, case .item(let item) = rows[row] else { return nil }
        if model.isArchive { return archivePromise(for: item) }
        guard !model.isRemote else { return nil }
        return item.url as NSURL
    }

    public func tableView(
        _ tableView: NSTableView,
        validateDrop info: NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard !model.isSearchResults, !model.isRemote, !model.isArchive else { return [] }
        // Over a folder row the folder is the target and its row lights up;
        // anywhere else the whole pane (its current folder) is the target.
        if let (folderRow, folder) = folderTarget(at: info) {
            tableView.setDropRow(folderRow, dropOperation: .on)
            return dragOperation(for: info, destination: folder)
        }
        tableView.setDropRow(-1, dropOperation: .on)
        return dragOperation(for: info, destination: model.directory)
    }

    public func tableView(
        _ tableView: NSTableView,
        acceptDrop info: NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard !model.isSearchResults, !model.isRemote, !model.isArchive else { return false }
        let destination = folderTarget(at: info)?.1 ?? model.directory
        if receivePromises(info, into: destination) { return true }
        guard let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return false
        }

        performDrop(urls, destination: destination)
        return true
    }

    // MARK: - Drop rules

    /// Finder's rules: ⌥⌘ alias, ⌥ copy, ⌘ move; without a key, move on the
    /// same volume and copy to another. The cursor badge shows which.
    private func dropAction(for urls: [URL], destination: URL) -> DropAction {
        let flags = NSEvent.modifierFlags
        return DropRules.action(
            sources: urls,
            destination: destination,
            option: flags.contains(.option),
            command: flags.contains(.command)
        )
    }

    private func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }

    /// The folder row under the mouse, if items may be dropped into it: not
    /// one of the dragged items and not inside one of them.
    private func folderTarget(at info: NSDraggingInfo) -> (Int, URL)? {
        let point = tableView.convert(info.draggingLocation, from: nil)
        let row = tableView.row(at: point)
        let rows = self.rows
        guard row >= 0, row < rows.count, case .item(let item) = rows[row] else { return nil }
        return isDropFolder(item, dragged: draggedURLs(info)) ? (row, item.url) : nil
    }

    private func folderTarget(iconIndexPath indexPath: IndexPath, info: NSDraggingInfo) -> URL? {
        guard indexPath.section < iconSections.count,
              indexPath.item < iconSections[indexPath.section].items.count else { return nil }
        let item = iconSections[indexPath.section].items[indexPath.item]
        return isDropFolder(item, dragged: draggedURLs(info)) ? item.url : nil
    }

    private func isDropFolder(_ item: FileItem, dragged: [URL]) -> Bool {
        guard item.isBrowsableDirectory else { return false }
        let target = item.url.standardizedFileURL.path
        return !dragged.contains { source in
            let path = source.standardizedFileURL.path
            return target == path || target.hasPrefix(path + "/")
        }
    }

    fileprivate func dragOperation(for info: NSDraggingInfo, destination: URL) -> NSDragOperation {
        let urls = draggedURLs(info)
        // Items dragged out of an archive arrive as promises: always a copy.
        if urls.isEmpty { return Self.hasPromises(info) ? .copy : [] }
        // Dropping items back into the folder they come from does nothing,
        // unless they are copied or aliased.
        let action = dropAction(for: urls, destination: destination)
        if action == .move, urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL }) {
            return []
        }
        switch action {
        case .copy: return .copy
        case .move: return .move
        case .alias: return .link
        }
    }

    fileprivate static func hasPromises(_ info: NSDraggingInfo) -> Bool {
        info.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
    }

    /// Takes in files promised by a drag (from an archive tab, Mail, Photos …).
    fileprivate func receivePromises(_ info: NSDraggingInfo, into destination: URL) -> Bool {
        guard draggedURLs(info).isEmpty,
              let receivers = info.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver],
              !receivers.isEmpty else { return false }
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: destination, options: [:], operationQueue: Self.promiseQueue) { @Sendable [weak self] _, error in
                let message = error?.localizedDescription
                Task { @MainActor in
                    if let message {
                        self?.presentMessage(title: NSLocalizedString("An item could not be extracted", comment: "Alert title"), message: message)
                    }
                    self?.model.reload()
                }
            }
        }
        return true
    }

    fileprivate static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// A dragged archive item: the receiver says where, then it is unpacked.
    fileprivate func archivePromise(for item: FileItem) -> NSPasteboardWriting? {
        guard let provider = archiveProvider else { return nil }
        let type = item.isDirectory ? UTType.folder : (UTType(filenameExtension: item.url.pathExtension) ?? .data)
        let promise = NSFilePromiseProvider(fileType: type.identifier, delegate: ArchivePromiseWriter.shared)
        promise.userInfo = ArchivePromiseWriter.Item(name: item.name, path: provider.relativePath(for: item.url), provider: provider)
        return promise
    }

    /// Whether this pane's folder takes dropped files (not remote, not an archive).
    public var acceptsFileDrops: Bool { !model.isRemote && !model.isArchive }

    /// Drag feedback for files going into another folder (a tab of this side).
    public func dropOperation(for info: NSDraggingInfo, into destination: URL) -> NSDragOperation {
        guard !draggedURLs(info).isEmpty else { return [] }
        return dragOperation(for: info, destination: destination)
    }

    /// Drops files into another folder; progress shows in this pane.
    public func acceptDrop(_ info: NSDraggingInfo, into destination: URL) -> Bool {
        let urls = draggedURLs(info)
        guard !urls.isEmpty, !dragOperation(for: info, destination: destination).isEmpty else { return false }
        performDrop(urls, destination: destination)
        return true
    }

    fileprivate func performDrop(_ urls: [URL], destination: URL) {
        switch dropAction(for: urls, destination: destination) {
        case .copy:
            transfer(sources: urls, to: destination, kind: .copy)
        case .move:
            let sources = urls.filter { $0.deletingLastPathComponent().standardizedFileURL != destination.standardizedFileURL }
            guard !sources.isEmpty else { return }
            transfer(sources: sources, to: destination, kind: .move)
        case .alias:
            do {
                try DropRules.makeAliases(for: urls, in: destination)
            } catch {
                NSAlert(error: error).runModal()
            }
            model.reload()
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

// MARK: - Context menu validation

/// The window tells its panes whether a second pane is showing, so commands
/// that need one can be switched off in Single Pane mode.
@MainActor
public protocol OtherPaneAvailability: AnyObject {
    var hasOtherPane: Bool { get }
}

extension BrowserPaneViewController: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(openInOtherPane) || menuItem.action == #selector(openInNewTabInOtherPane),
           (view.window?.windowController as? OtherPaneAvailability)?.hasOtherPane == false {
            return false
        }
        if menuItem.action == #selector(editSelectionAction) {
            return !model.isRemote
                && !model.isArchive
                && selectedItems.contains { !$0.isDirectory }
        }
        if menuItem.action == #selector(runInTerminalAction) {
            return runnableSelection != nil
        }
        if menuItem.action == #selector(downloadCloudAction) {
            return canDownloadCloudSelection
        }
        if menuItem.action == #selector(removeCloudDownloadAction) {
            return canRemoveCloudDownload
        }
        if menuItem.action == #selector(showTreemapAction) {
            return !model.isRemote && !model.isArchive && selectedItems.count == 1 && selectedItems[0].isDirectory
        }
        if menuItem.action == #selector(copyPathAction) {
            return !model.isArchive && !selectedItems.isEmpty
        }
        guard model.isRemote || model.isArchive else { return true }
        if model.isArchive, menuItem.action == #selector(copy(_:)) {
            return !selectedItems.isEmpty
        }
        switch menuItem.action {
        case #selector(cut(_:)), #selector(copy(_:)), #selector(paste(_:)),
             #selector(duplicateAction), #selector(batchRenameAction),
             #selector(compressAction),
             #selector(revealInFinderAction), #selector(openInTerminalAction),
             #selector(openInOtherPane), #selector(chooseOpenWithApplication):
            return false
        default:
            return true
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
        for application in OpenWithMenu.applications(for: url) {
            let entry = NSMenuItem(
                title: OpenWithMenu.displayName(for: application),
                action: #selector(openWithApplication(_:)),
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
            action: #selector(chooseOpenWithApplication(_:)),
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
