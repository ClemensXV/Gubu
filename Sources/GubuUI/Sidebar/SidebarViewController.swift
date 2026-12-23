import AppKit
import GubuCore

extension NSPasteboard.PasteboardType {
    /// A sidebar row being reordered: "section|<key>" or
    /// "item|<section key>|<item key>".
    static let gubuFavorite = NSPasteboard.PasteboardType("dev.gubu.favorite")
}

/// Sidebar showing favorites, groups and locations.
@MainActor
public final class SidebarViewController: NSViewController {
    /// Notification observers; they go away with this object.
    private let observers = ObserverBag()
    /// Called when the user picks a location.
    public var onSelect: ((URL) -> Void)?
    /// Called when a location is clicked with ⌘ or ⌥ held, with where it
    /// should open; the row does not stay selected.
    public var onOpenLocation: ((URL, OpenDestination) -> Void)?
    /// Called when the user picks a server in the Network section.
    public var onSelectServer: ((NetworkServer) -> Void)?
    /// Called when the user picks a tag in the Tags section.
    public var onSelectTag: ((FileTag) -> Void)?
    /// Files were dropped on a tag and tagged; panes should reload.
    public var onTagged: (() -> Void)?
    /// How files dragged onto a folder row would arrive there (copy, move or
    /// nothing), with the keys held. The window answers by the panes' drop
    /// rules, so the cursor badge is the one a pane shows.
    public var onFileDragOperation: ((_ urls: [URL], _ folder: URL, _ modifiers: NSEvent.ModifierFlags) -> NSDragOperation)?
    /// Files dropped on a folder row: the window copies or moves them there
    /// as a drop into a pane does, with its questions, progress and undo.
    public var onFileDrop: ((_ urls: [URL], _ folder: URL, _ modifiers: NSEvent.ModifierFlags) -> Bool)?
    /// Asked to eject a disk image, removable drive or network share.
    public var onEject: ((URL) -> Void)?
    /// Tags section rows by favorite id.
    private var tagRows: [UUID: FileTag] = [:]
    /// Asked to list the files used last (the Recents row).
    public var onSelectRecents: (() -> Void)?
    /// The Recents row at the top of Favorites; nil while it is hidden.
    private var recentsRowID: UUID?
    /// Asked to open a saved workspace.
    public var onOpenWorkspace: ((Workspace) -> Void)?
    /// Asked to save the current tabs into an existing workspace.
    public var onUpdateWorkspace: ((Workspace) -> Void)?
    /// Asked to save the current tabs as a new workspace (the + row).
    public var onSaveWorkspace: (() -> Void)?
    /// Asked to save the unsaved tab set under a name.
    public var onSaveUnsavedWorkspace: ((Workspace) -> Void)?
    /// The tabs that were open before the last workspace was opened, shown
    /// at the end of Workspaces until they are saved or Gubu quits.
    public var unsavedWorkspace: Workspace? {
        didSet { if unsavedWorkspace != oldValue { reloadFavorites() } }
    }
    private var unsavedWorkspaceRowID: UUID?
    /// The row under the workspaces that saves the open tabs as a new one.
    private var addWorkspaceRowID: UUID?
    /// Workspaces section rows by favorite id.
    private var workspaceRows: [UUID: Workspace] = [:]
    private let workspaceStore = WorkspaceStore()

    private let outlineView = NSOutlineView()
    private let scrollView = NSScrollView()
    private let store: FavoritesStore
    private var roots: [FavoriteNode] = []
    private let networkBrowser = NetworkServerBrowser()
    /// Network section rows by favorite id; they have no file path.
    private var networkServers: [UUID: NetworkServer] = [:]
    /// Saved servers (Connect to Server), shown first in Network.
    public var savedServers: (() -> [RemoteBookmark])?
    /// Whether a saved server is connected now (open tab or mounted share).
    public var isServerConnected: ((RemoteBookmark) -> Bool)?
    /// Asked to connect to (or show) a saved server.
    public var onSelectBookmark: ((RemoteBookmark) -> Void)?
    /// Asked to disconnect a saved server.
    public var onDisconnectBookmark: ((RemoteBookmark) -> Void)?
    /// Configure Favorites… in the menu of a favorite.
    public var onConfigureFavorites: (() -> Void)?
    /// Remove from Sidebar on a saved server: forget it.
    public var onForgetBookmark: ((RemoteBookmark) -> Void)?
    /// The local folder a dragged tab shows ("bar|index" as the tab bar
    /// writes it), so a tab dropped on Favorites adds that folder.
    public var folderOfDraggedTab: ((String) -> URL?)?
    /// Saved-server rows by favorite id.
    private var bookmarkRows: [UUID: RemoteBookmark] = [:]
    /// Server rows the user saved as a server (without a share).
    private var serverBookmarks: [UUID: RemoteBookmark] = [:]
    /// Network rows shown green: mounted shares, and servers with one.
    private var connectedRows: Set<UUID> = []

    public init(store: FavoritesStore = FavoritesStore()) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The theme's sidebar color; nil keeps the translucent system sidebar.
    public func applyTheme(_ theme: Theme) {
        _ = view
        view.wantsLayer = true
        view.layer?.backgroundColor = theme.sidebarBackgroundColor?.cgColor
    }

    public override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("favorite"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowHeight = 24
        outlineView.indentationPerLevel = 12
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.floatsGroupRows = false
        outlineView.registerForDraggedTypes([.fileURL, .gubuFavorite, .gubuTab])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .sourceList
        // A click on a section title shows or hides its items, besides the
        // arrow the title shows under the mouse.
        outlineView.target = self
        outlineView.action = #selector(sidebarClicked(_:))

        let menu = NSMenu()
        let remove = NSMenuItem(
            title: NSLocalizedString("Remove from Sidebar", comment: "Sidebar context menu item"),
            action: #selector(removeClickedFavorite(_:)),
            keyEquivalent: ""
        )
        remove.target = self
        menu.addItem(remove)
        let configure = NSMenuItem(
            title: NSLocalizedString("Configure Favorites…", comment: "Sidebar context menu item"),
            action: #selector(configureFavorites(_:)),
            keyEquivalent: ""
        )
        configure.target = self
        menu.addItem(configure)
        let eject = NSMenuItem(
            title: NSLocalizedString("Eject", comment: "Sidebar context menu item"),
            action: #selector(ejectClickedVolume(_:)),
            keyEquivalent: ""
        )
        eject.target = self
        menu.addItem(eject)
        for (title, action) in [
            (NSLocalizedString("Open Workspace", comment: "Sidebar workspace menu item"), #selector(openClickedWorkspace(_:))),
            (NSLocalizedString("Save Current Tabs Here", comment: "Sidebar workspace menu item: replace the workspace's tabs with the open ones"), #selector(updateClickedWorkspace(_:))),
            (NSLocalizedString("Rename Workspace…", comment: "Sidebar workspace menu item"), #selector(renameClickedWorkspace(_:))),
            (NSLocalizedString("Delete Workspace", comment: "Sidebar workspace menu item"), #selector(deleteClickedWorkspace(_:)))
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.delegate = self
        outlineView.menu = menu

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        view = container

        reloadFavorites()

        networkBrowser.onChange = { [weak self] _ in self?.reloadFavorites() }
        // Test runs stay off the network: looking for servers makes macOS ask
        // for the Local Network permission, and nobody is there to answer.
        if !TestWindowPlacement.isActive { networkBrowser.start() }
        // Mounted and ejected volumes (USB disks, SMB shares) update Locations.
        for name in [Notification.Name.gubuWorkspacesDidChange, .gubuSidebarOptionsDidChange, .gubuOpenKeyRulesDidChange] {
            observers.add(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadFavorites() }
            })
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.add(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadFavorites() }
            }, center: center)
        }
    }

    private let order = SidebarOrder()
    private let sectionState = SidebarSections()
    /// True while a reload opens and closes sections as they were left, so
    /// that is not taken for the user's own change.
    private var isRestoringExpansion = false
    /// Every section the sidebar can show, in the user's order, with its
    /// title: also the hidden ones and those that are left out while empty
    /// (Cloud Drives, Network), so the menu that chooses them
    /// always lists the same sections.
    private var sectionChoices: [(key: String, title: String)] = []

    public func reloadFavorites() {
        // `.smart` groups are generated from the live system on every load.
        let stored = store.load().filter { $0.kind != .smart }
        var sections: [(key: String, favorite: Favorite)] = stored.map { ("stored-\($0.id.uuidString)", $0) }
        sections.append(("locations", Self.dynamicLocations()))
        if let cloudDrives = Self.dynamicCloudDrives() {
            sections.append(("cloud", cloudDrives))
        }
        if let network = networkSection() {
            sections.append(("network", network))
        }
        sections.append(("tags", tagsSection()))
        sections.append(("workspaces", workspacesSection()))
        let choices: [(key: String, title: String)] = stored.map { ("stored-\($0.id.uuidString)", $0.localizedName) } + [
            ("locations", NSLocalizedString("Locations", comment: "Sidebar section")),
            ("cloud", NSLocalizedString("Cloud Drives", comment: "Sidebar section")),
            ("network", NSLocalizedString("Network", comment: "Sidebar section")),
            ("tags", NSLocalizedString("Tags", comment: "Sidebar section")),
            ("workspaces", NSLocalizedString("Workspaces", comment: "Sidebar section"))
        ]
        sectionChoices = SidebarOrder.sorted(choices, key: \.key, order: order.sections)

        // The user's order: sections, then items in the built sections;
        // sections the user hid stay out.
        let hidden = sectionState.hidden
        sections = SidebarOrder.sorted(sections, key: \.key, order: order.sections).filter { !hidden.contains($0.key) }
        // Recents leads the Favorites, as in Finder; it is no folder.
        recentsRowID = nil
        let favoritesKey = sections.first { $0.favorite.kind == .group }?.key
        roots = sections.map { key, favorite in
            var favorite = favorite
            if key == favoritesKey, !hidden.contains(SidebarSections.recentsKey) {
                let recents = Favorite(kind: .smart, name: NSLocalizedString("Recents", comment: "Sidebar item: the files used last"), symbol: "clock")
                recentsRowID = recents.id
                favorite.children = [recents] + (favorite.children ?? [])
            }
            if favorite.kind == .smart, let children = favorite.children {
                favorite.children = SidebarOrder.sorted(children, key: { self.itemKey($0, in: key) }, order: order.items(in: key))
            }
            // The + row stays last, whatever order the workspaces have.
            if key == "workspaces" {
                if let unsaved = unsavedWorkspace {
                    let row = Favorite(kind: .smart, name: unsaved.name, symbol: "clock.arrow.circlepath")
                    unsavedWorkspaceRowID = row.id
                    favorite.children = (favorite.children ?? []) + [row]
                }
                let add = Favorite(kind: .smart, name: NSLocalizedString("New Workspace…", comment: "Sidebar row under Workspaces that saves the open tabs as a new one"), symbol: "plus")
                addWorkspaceRowID = add.id
                favorite.children = (favorite.children ?? []) + [add]
            }
            let node = FavoriteNode(favorite)
            node.key = key
            node.isSection = true
            node.children.forEach { child in
                child.key = self.itemKey(child.favorite, in: key)
                child.children.forEach { $0.key = self.itemKey($0.favorite, in: key) }
            }
            return node
        }
        outlineView.reloadData()
        // Every section open, except those the user closed.
        isRestoringExpansion = true
        let collapsed = sectionState.collapsed
        for root in roots {
            if collapsed.contains(root.key) {
                outlineView.collapseItem(root)
            } else {
                outlineView.expandItem(root)
            }
            // A server's shares show under it, unless the user closed it.
            for child in root.children where !child.children.isEmpty && !collapsed.contains(child.key) {
                outlineView.expandItem(child)
            }
        }
        isRestoringExpansion = false
    }

    /// A click on a section title opens or closes the section.
    @objc private func sidebarClicked(_ sender: Any?) {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? FavoriteNode else { return }
        if node.isSection || node.isGroup {
            toggle(node)
            return
        }
        // A location clicked with ⌘ or ⌥ opens elsewhere; the selection
        // change of the same click left it alone.
        let destination = mouseClickDestination
        guard destination != .here, let url = locationURL(of: node) else { return }
        outlineView.deselectAll(nil)
        onOpenLocation?(url, destination)
    }

    /// Where the click being handled asks to open; `.here` for any event
    /// that is not a click, so the arrow keys with ⌥ held still select.
    private var mouseClickDestination: OpenDestination {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp else { return .here }
        return .forKeys(event.modifierFlags)
    }

    /// The folder of a row that opens in a pane: favorites, locations,
    /// cloud drives and volumes, not servers, tags, workspaces or Recents.
    private func locationURL(of node: FavoriteNode) -> URL? {
        let id = node.favorite.id
        guard bookmarkRows[id] == nil, networkServers[id] == nil, tagRows[id] == nil,
              workspaceRows[id] == nil, !isRecents(node) else { return nil }
        return node.url
    }

    private func toggle(_ section: FavoriteNode) {
        guard !section.children.isEmpty else { return }
        if outlineView.isItemExpanded(section) {
            outlineView.animator().collapseItem(section)
        } else {
            outlineView.animator().expandItem(section)
        }
    }

    #if DEBUG
    /// Opens a location row's folder as a click with keys held does; with
    /// no keys, as a plain click selects it.
    public func testClickLocation(_ url: URL, in destination: OpenDestination) {
        if destination == .here { onSelect?(url) } else { onOpenLocation?(url, destination) }
    }

    /// Opens or closes a section as a click on its title does, then builds
    /// the sidebar anew, as a mounted disk would.
    public func testToggleSection(_ key: String) {
        guard let section = roots.first(where: { $0.key == key }) else { return }
        toggle(section)
        reloadFavorites()
    }

    /// Every section in its order, as "key=open", "key=closed",
    /// "key=hidden" or, while it is left out for having no items, "key=empty".
    public var testSectionStates: String {
        sectionChoices.map { choice in
            let state: String
            if let root = roots.first(where: { $0.key == choice.key }) {
                state = outlineView.isItemExpanded(root) ? "open" : "closed"
            } else {
                state = sectionState.isHidden(choice.key) ? "hidden" : "empty"
            }
            return "\(choice.key)=\(state)"
        }.joined(separator: " ")
    }
    #endif

    /// A stable name for a row, so its place survives relaunches even though
    /// built rows get new ids every time.
    private func itemKey(_ favorite: Favorite, in section: String) -> String {
        if favorite.id == recentsRowID { return SidebarSections.recentsKey }
        if let tag = tagRows[favorite.id] { return "tag:" + tag.name }
        if let workspace = workspaceRows[favorite.id] { return "workspace:" + workspace.id.uuidString }
        if networkServers[favorite.id] != nil { return "server:" + favorite.name }
        if let bookmark = bookmarkRows[favorite.id] { return "saved:" + bookmark.id.uuidString }
        if section.hasPrefix("stored-") { return favorite.id.uuidString }
        return favorite.path ?? favorite.name
    }

    /// The icon color of a connected server or share: a quiet green, a hint
    /// rather than a signal.
    static let connectedTint = NSColor.systemGreen.withAlphaComponent(0.55)

    /// The Trash in Locations is off by default: macOS only lets Gubu read
    /// it with Full Disk Access.
    /// Mounted network shares under their server in Network (the default),
    /// or under Locations, as in Finder.
    public static let sharesUnderNetworkKey = "Gubu.sidebarSharesUnderNetwork"
    public static var sharesUnderNetwork: Bool {
        get { UserDefaults.standard.object(forKey: sharesUnderNetworkKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: sharesUnderNetworkKey)
            NotificationCenter.default.post(name: .gubuSidebarOptionsDidChange, object: nil)
        }
    }

    /// The Trash is held back for the evaluation phase: Gubu can show it but
    /// not empty it, put items back or delete single items for good (see
    /// docs/roadmap.md). While this is false the Settings option is hidden
    /// and the Trash never shows, whatever was stored before.
    public static let trashFeatureEnabled = false

    public static let showsTrashKey = "Gubu.sidebarShowsTrash"
    public static var showsTrash: Bool {
        get { trashFeatureEnabled && UserDefaults.standard.bool(forKey: showsTrashKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: showsTrashKey)
            NotificationCenter.default.post(name: .gubuSidebarOptionsDidChange, object: nil)
        }
    }

    /// Builds the Locations section from mounted volumes.
    private static func dynamicLocations() -> Favorite {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsLocalKey, .volumeIsBrowsableKey, .volumeURLForRemountingKey]
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []

        var children: [Favorite] = []
        for url in volumes {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.volumeIsBrowsable ?? true else { continue }
            // SMB shares are listed under their server in Network, unless
            // the user wants them here.
            if sharesUnderNetwork, MountedShare.smbShare(remountURL: values?.volumeURLForRemounting) != nil { continue }

            let isRoot = url.path == "/"
            let name = isRoot ? "Macintosh HD" : (values?.volumeName ?? url.lastPathComponent)
            let isLocal = values?.volumeIsLocal ?? true
            let symbol = isRoot ? "internaldrive" : (isLocal ? "externaldrive" : "externaldrive.connected.to.line.below")
            children.append(Favorite(kind: .path, name: name, path: url.path, symbol: symbol))
        }

        children.sort { lhs, rhs in
            if lhs.path == "/" { return true }
            if rhs.path == "/" { return false }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        // The Trash of the startup disk (~/.Trash); other volumes keep their
        // own in .Trashes, which Gubu does not merge in.
        if showsTrash, let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            children.append(Favorite(kind: .path, name: NSLocalizedString("Trash", comment: "Sidebar item"), path: trash.path, symbol: "trash"))
        }

        return Favorite(kind: .smart, name: NSLocalizedString("Locations", comment: "Sidebar section"), symbol: "externaldrive", children: children)
    }

    /// Each file server once (saved, found on the local network or with a
    /// share mounted), its saved and mounted shares under it, and the saved
    /// SFTP, FTP and WebDAV servers; hidden while there are none.
    private func networkSection() -> Favorite? {
        networkServers = [:]
        bookmarkRows = [:]
        serverBookmarks = [:]
        connectedRows = []
        // With the shares under Locations, Network keeps only the saved ones.
        let mounted = MountedShare.current()
        var rows = NetworkSidebar.rows(saved: savedServers?() ?? [], discovered: networkBrowser.servers, mounted: mounted)
        if !Self.sharesUnderNetwork {
            rows = NetworkSidebar.withoutMountedShares(rows)
        }
        let children = rows.map { row -> Favorite in
            switch row {
            case .saved(let bookmark):
                let favorite = Favorite(kind: .smart, name: Self.shortName(for: bookmark), symbol: Self.symbol(for: bookmark))
                bookmarkRows[favorite.id] = bookmark
                return favorite
            case .server(let server):
                let shares = server.shares.map { share -> Favorite in
                    switch share {
                    case .saved(let bookmark, let mountPath):
                        // The mount point, while mounted, so the share can be
                        // dragged onto Favorites; a click still goes through the bookmark.
                        let favorite = Favorite(kind: .smart, name: NetworkSidebar.shareName(bookmark), path: mountPath, symbol: "externaldrive.connected.to.line.below")
                        bookmarkRows[favorite.id] = bookmark
                        return favorite
                    case .mounted(let mount):
                        // A folder like any volume: a click opens it, eject unmounts it.
                        let favorite = Favorite(kind: .path, name: mount.name, path: mount.path, symbol: "externaldrive.connected.to.line.below")
                        connectedRows.insert(favorite.id)
                        return favorite
                    }
                }
                let favorite = Favorite(kind: .smart, name: server.name, symbol: "server.rack", children: shares.isEmpty ? nil : shares)
                networkServers[favorite.id] = NetworkServer(name: server.name, url: server.url)
                if let bookmark = server.bookmark { serverBookmarks[favorite.id] = bookmark }
                if server.shares.contains(where: \.isMounted) { connectedRows.insert(favorite.id) }
                return favorite
            }
        }
        guard !children.isEmpty else { return nil }
        return Favorite(kind: .smart, name: NSLocalizedString("Network", comment: "Sidebar section"), symbol: "network", children: children)
    }

    /// The host without .local, and an SMB share's name before it.
    private static func shortName(for bookmark: RemoteBookmark) -> String {
        var host = bookmark.host
        if host.lowercased().hasSuffix(".local") { host = String(host.dropLast(6)) }
        let share = bookmark.path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if bookmark.proto == .smb, !share.isEmpty { return "\(share) (\(host))" }
        return host
    }

    private static func symbol(for bookmark: RemoteBookmark) -> String {
        bookmark.proto == .smb ? "server.rack" : "externaldrive.connected.to.line.below"
    }

    /// A host name compared without case and without its .local suffix.
    public static func hostKey(_ host: String) -> String {
        NetworkSidebar.hostKey(host)
    }

    private func isConnected(_ node: FavoriteNode) -> Bool {
        guard let bookmark = bookmarkRows[node.favorite.id] else { return false }
        return isServerConnected?(bookmark) ?? false
    }

    /// The user's own tags (not color tags), found through Spotlight in the
    /// background; nil until the first search finished.
    private var ownTags: [FileTag]?
    private var isLoadingOwnTags = false

    /// Looks up the tags in use again and rebuilds the sidebar when they changed.
    public func reloadOwnTags() {
        guard !isLoadingOwnTags else { return }
        isLoadingOwnTags = true
        let extra = TagsMenu.systemColorNames()
        let finderNames = TagsMenu.finderTagNames()
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                var tags = FileTags.tagsInUse()
                for name in finderNames where !tags.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    tags.append(FileTag(name: name, color: 0))
                }
                return tags
                    .filter { !FileTags.isColorTag($0, extra: extra) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }.value
            guard let self else { return }
            self.isLoadingOwnTags = false
            if found != self.ownTags {
                self.ownTags = found
                self.reloadFavorites()
            }
        }
    }

    /// Finder's color tags and the user's own tags; picking one lists every
    /// file carrying it.
    private func tagsSection() -> Favorite {
        tagRows = [:]
        if ownTags == nil { reloadOwnTags() }
        let children = (FileTags.standard + (ownTags ?? [])).map { tag -> Favorite in
            let favorite = Favorite(kind: .smart, name: TagsMenu.title(for: tag))
            tagRows[favorite.id] = tag
            return favorite
        }
        return Favorite(kind: .smart, name: NSLocalizedString("Tags", comment: "Sidebar section"), symbol: "tag", children: children)
    }

    /// The saved workspaces. The section is there even without one, so its
    /// + row (added after sorting) shows how to make the first.
    private func workspacesSection() -> Favorite {
        workspaceRows = [:]
        addWorkspaceRowID = nil
        unsavedWorkspaceRowID = nil
        let workspaces = workspaceStore.load()
        let children = workspaces.map { workspace -> Favorite in
            let favorite = Favorite(kind: .smart, name: workspace.name, symbol: "rectangle.split.2x1")
            workspaceRows[favorite.id] = workspace
            return favorite
        }
        return Favorite(kind: .smart, name: NSLocalizedString("Workspaces", comment: "Sidebar section"), symbol: "rectangle.split.2x1", children: children)
    }

    /// Cloud folders kept in sync by installed vendor clients.
    private static func dynamicCloudDrives() -> Favorite? {
        let drives = CloudDriveLocator().locate()
        guard !drives.isEmpty else { return nil }
        let children = drives.map { drive in
            Favorite(
                kind: .path,
                name: drive.name,
                path: drive.url.path,
                symbol: drive.symbol
            )
        }
        return Favorite(kind: .smart, name: NSLocalizedString("Cloud Drives", comment: "Sidebar section"), symbol: "cloud", children: children)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        reloadFavorites()
    }
}

// MARK: - Editing favorites

extension SidebarViewController: NSMenuDelegate {
    /// The Favorites group node, the only one users can edit.
    private var favoritesGroup: FavoriteNode? {
        roots.first { $0.isGroup }
    }

    private func isRecents(_ node: FavoriteNode?) -> Bool {
        node != nil && node?.favorite.id == recentsRowID
    }

    /// Where the user's own favorites start among the Favorites' rows:
    /// after Recents while it is shown.
    private func firstEditableIndex(in section: FavoriteNode) -> Int {
        section === favoritesGroup && recentsRowID != nil ? 1 : 0
    }

    private func isFavorite(_ node: FavoriteNode?) -> Bool {
        guard let node, let group = favoritesGroup, node !== group else { return false }
        return section(of: node) === group
    }

    private func clickedFavorite() -> FavoriteNode? {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? FavoriteNode, isFavorite(node) else { return nil }
        return node
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        // On a section title or on empty space: only the sections to show.
        menu.items.filter { $0.tag == Self.sectionMenuTag }.forEach(menu.removeItem)
        let row = outlineView.clickedRow
        if row < 0 || (outlineView.item(atRow: row) as? FavoriteNode)?.isSection == true {
            menu.items.forEach { $0.isHidden = true }
            addSectionChoices(to: menu)
            return
        }
        // Only the user's own favorites and saved servers can be removed;
        // only volumes ejected.
        let editable = clickedFavorite() != nil || clickedSavedServer() != nil
        let ejectable = clickedVolume() != nil
        let workspace = clickedWorkspace() != nil
        let workspaceActions: Set<Selector> = [
            #selector(openClickedWorkspace(_:)), #selector(updateClickedWorkspace(_:)),
            #selector(renameClickedWorkspace(_:)), #selector(deleteClickedWorkspace(_:))
        ]
        for item in menu.items {
            if item.action == #selector(ejectClickedVolume(_:)) {
                item.isHidden = !ejectable
            } else if let action = item.action, workspaceActions.contains(action) {
                item.isHidden = !workspace
            } else if item.action == #selector(configureFavorites(_:)) {
                item.isHidden = clickedFavorite() == nil
            } else if let favorite = clickedFavorite(), favorite.isGroup, !favorite.children.isEmpty {
                // Its folders would go with it: that takes the window.
                item.isHidden = true
            } else {
                item.isHidden = !editable
            }
        }
    }

    private static let sectionMenuTag = 4711

    /// One checkmarked item per section, in the sidebar's order, to choose
    /// the sections shown. The last shown one cannot be hidden.
    private func addSectionChoices(to menu: NSMenu) {
        let header = NSMenuItem.sectionHeader(title: NSLocalizedString("Show in Sidebar", comment: "Sidebar menu: heading above the sections to show"))
        header.tag = Self.sectionMenuTag
        menu.addItem(header)
        let shown = roots.map(\.key)
        let hidden = sectionState.hidden
        let builtOnlyWithItems: Set<String> = ["cloud", "network"]
        for choice in sectionChoices {
            let isShown = !hidden.contains(choice.key)
            let item = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
            item.tag = Self.sectionMenuTag
            item.state = isShown ? .on : .off
            item.representedObject = choice.key
            if !isShown || SidebarSections.canHide(choice.key, shown: shown) {
                item.action = #selector(toggleSectionShown(_:))
                item.target = self
            }
            if builtOnlyWithItems.contains(choice.key) {
                item.toolTip = String(format: NSLocalizedString("Show or hide “%@” in the sidebar. It appears only while it has items.", comment: "Sidebar section menu tooltip; section name"), choice.title)
            } else {
                item.toolTip = String(format: NSLocalizedString("Show or hide “%@” in the sidebar", comment: "Sidebar section menu tooltip; section name"), choice.title)
            }
            menu.addItem(item)
        }
        // Recents, at the top of Favorites, can be hidden and shown too.
        if favoritesGroup != nil {
            menu.addItem(.separator())
            menu.items.last?.tag = Self.sectionMenuTag
            let recents = NSMenuItem(title: NSLocalizedString("Recents", comment: "Sidebar item: the files used last"), action: #selector(toggleSectionShown(_:)), keyEquivalent: "")
            recents.target = self
            recents.tag = Self.sectionMenuTag
            recents.state = hidden.contains(SidebarSections.recentsKey) ? .off : .on
            recents.representedObject = SidebarSections.recentsKey
            recents.toolTip = NSLocalizedString("Show or hide Recents, the files used last, at the top of Favorites", comment: "Sidebar section menu tooltip")
            menu.addItem(recents)
        }
    }

    @objc private func toggleSectionShown(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        setSection(key, shown: sectionState.isHidden(key))
    }

    /// Shows or hides a section in every window's sidebar.
    private func setSection(_ key: String, shown: Bool) {
        if !shown, key != SidebarSections.recentsKey, !SidebarSections.canHide(key, shown: roots.map(\.key)) { return }
        sectionState.setHidden(!shown, key)
        reloadFavorites()
        NotificationCenter.default.post(name: .gubuSidebarOptionsDidChange, object: nil)
    }

    #if DEBUG
    /// Whether the row of that title gets the menu of a favorite.
    public func testIsFavorite(_ title: String) -> Bool {
        (0..<outlineView.numberOfRows).compactMap { outlineView.item(atRow: $0) as? FavoriteNode }
            .contains { $0.favorite.localizedName == title && isFavorite($0) }
    }

    /// Clicks the Recents row; false while it is hidden.
    public func testSelectRecents() -> Bool {
        let row = (0..<outlineView.numberOfRows).first { isRecents(outlineView.item(atRow: $0) as? FavoriteNode) }
        guard let row else { return false }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return true
    }

    /// Shows or hides a section as its item in the right-click menu does.
    public func testSetSection(_ key: String, shown: Bool) {
        setSection(key, shown: shown)
    }
    #endif

    private func clickedWorkspace() -> Workspace? {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? FavoriteNode else { return nil }
        return workspaceRows[node.favorite.id]
    }

    @objc private func openClickedWorkspace(_ sender: Any?) {
        guard let workspace = clickedWorkspace() else { return }
        onOpenWorkspace?(workspace)
    }

    @objc private func updateClickedWorkspace(_ sender: Any?) {
        guard let workspace = clickedWorkspace() else { return }
        onUpdateWorkspace?(workspace)
    }

    @objc private func renameClickedWorkspace(_ sender: Any?) {
        guard let workspace = clickedWorkspace() else { return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Rename Workspace", comment: "Rename workspace alert title")
        alert.addButton(withTitle: NSLocalizedString("Rename", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        let field = NSTextField(string: workspace.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        workspaceStore.rename(workspace.id, to: field.stringValue)
    }

    @objc private func deleteClickedWorkspace(_ sender: Any?) {
        guard let workspace = clickedWorkspace() else { return }
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Delete the workspace “%@”?", comment: "Delete workspace alert; %@ is its name"), workspace.name)
        alert.informativeText = NSLocalizedString("Only the saved set of tabs is deleted, no files or folders.", comment: "Delete workspace alert message")
        alert.addButton(withTitle: NSLocalizedString("Delete", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        workspaceStore.delete(workspace.id)
    }

    private func clickedVolume() -> URL? {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? FavoriteNode,
              let url = node.url, Self.isEjectable(url) else { return nil }
        return url
    }

    @objc private func ejectClickedVolume(_ sender: Any?) {
        guard let url = clickedVolume() else { return }
        onEject?(url)
    }

    @objc fileprivate func saveUnsavedPressed(_ sender: NSButton) {
        guard let unsaved = unsavedWorkspace else { return }
        onSaveUnsavedWorkspace?(unsaved)
    }

    @objc fileprivate func ejectButtonPressed(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        if path.hasPrefix("bookmark:") {
            let id = String(path.dropFirst("bookmark:".count))
            if let bookmark = bookmarkRows.values.first(where: { $0.id.uuidString == id }) {
                onDisconnectBookmark?(bookmark)
            }
            return
        }
        onEject?(URL(fileURLWithPath: path, isDirectory: true))
    }

    /// Disk images, USB and other removable drives and network shares, the
    /// volumes Finder shows an eject button for. Never the startup disk.
    static func isEjectable(_ url: URL) -> Bool {
        guard url.path != "/" else { return false }
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey, .volumeIsInternalKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.volume?.standardizedFileURL.path == url.standardizedFileURL.path else { return false }
        return values.volumeIsEjectable == true || values.volumeIsRemovable == true
            || values.volumeIsLocal == false || values.volumeIsInternal == false
    }

    /// The saved server (or saved share) a right-click is on.
    private func clickedSavedServer() -> RemoteBookmark? {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? FavoriteNode else { return nil }
        return bookmarkRows[node.favorite.id] ?? serverBookmarks[node.favorite.id]
    }

    @objc private func configureFavorites(_ sender: Any?) { onConfigureFavorites?() }

    @objc private func removeClickedFavorite(_ sender: Any?) {
        if let bookmark = clickedSavedServer() {
            onForgetBookmark?(bookmark)
            return
        }
        guard let node = clickedFavorite() else { return }
        // Recents is no stored favorite: removing it hides it, and the
        // section menu brings it back.
        if isRecents(node) {
            setSection(SidebarSections.recentsKey, shown: false)
            return
        }
        apply(FavoritesEditing.remove(node.favorite.id, in: store.load()))
    }

    private func apply(_ favorites: [Favorite]) {
        store.save(favorites)
        reloadFavorites()
    }

    /// Drag payload: a section or an item in a section.
    private enum Dragged {
        case section(String)
        case item(section: String, key: String)
    }

    private func dragged(_ info: NSDraggingInfo) -> Dragged? {
        guard let text = info.draggingPasteboard.string(forType: .gubuFavorite) else { return nil }
        let parts = text.components(separatedBy: "|")
        if parts.count == 2, parts[0] == "section" { return .section(parts[1]) }
        if parts.count >= 3, parts[0] == "item" {
            return .item(section: parts[1], key: parts[2...].joined(separator: "|"))
        }
        return nil
    }

    private func section(of node: FavoriteNode) -> FavoriteNode? {
        // Shares sit one level deeper, under their server.
        roots.first { $0 === node || $0.children.contains { $0 === node || $0.children.contains { $0 === node } } }
    }

    public func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? FavoriteNode, !isRecents(node),
              node.favorite.id != addWorkspaceRowID, node.favorite.id != unsavedWorkspaceRowID else { return nil }
        let pasteboardItem = NSPasteboardItem()
        if roots.contains(where: { $0 === node }) {
            pasteboardItem.setString("section|" + node.key, forType: .gubuFavorite)
        } else if let section = section(of: node) {
            pasteboardItem.setString("item|\(section.key)|\(node.key)", forType: .gubuFavorite)
        } else {
            return nil
        }
        return pasteboardItem
    }

    /// Sections move among sections; items move only within their own
    /// section; folders from a pane or Finder can be added to Favorites.
    public func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let node = item as? FavoriteNode
        switch dragged(info) {
        case .section:
            var target = index
            if let node, let owner = section(of: node), let rootIndex = roots.firstIndex(where: { $0 === owner }) {
                // Over a section header: before it; inside a section: after it.
                target = (node === owner && index == NSOutlineViewDropOnItemIndex) ? rootIndex : rootIndex + 1
            } else if index < 0 {
                return []
            }
            outlineView.setDropItem(nil, dropChildIndex: target)
            return .move
        case .item(let sectionKey, let key):
            // A disk, share or cloud drive dragged onto Favorites becomes one.
            if let group = favoritesGroup, roots.first(where: { $0.key == sectionKey }) !== group,
               draggedFolder(section: sectionKey, key: key) != nil {
                guard let node, section(of: node) === group else { return [] }
                retargetFavoritesDrop(group, over: node, index: index)
                return .link
            }
            // A share under its server is only dragged out, not reordered.
            guard let owner = roots.first(where: { $0.key == sectionKey }),
                  owner.children.contains(where: { $0.key == key }),
                  let node, section(of: node) === owner else { return [] }
            if node !== owner, let row = owner.children.firstIndex(where: { $0 === node }) {
                outlineView.setDropItem(owner, dropChildIndex: max(row + 1, firstEditableIndex(in: owner)))
            } else if index < 0 {
                outlineView.setDropItem(owner, dropChildIndex: owner.children.count)
            } else if index < firstEditableIndex(in: owner) {
                outlineView.setDropItem(owner, dropChildIndex: firstEditableIndex(in: owner))
            }
            return .move
        case nil where (item as? FavoriteNode).flatMap({ tagRows[$0.favorite.id] }) != nil:
            // Files dropped on a tag get that tag, as in Finder.
            guard !droppedFiles(info).isEmpty, let node else { return [] }
            outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        case nil:
            // On a folder row (not between rows): the files go into it.
            if let node, index == NSOutlineViewDropOnItemIndex, let folder = dropFolder(of: node) {
                let operation = fileDropOperation(droppedFiles(info), into: folder, modifiers: NSEvent.modifierFlags)
                if !operation.isEmpty { return operation }
            }
            // Between favorites, folders are added as favorites.
            guard let group = favoritesGroup, !droppedFolders(info).isEmpty,
                  let node, section(of: node) === group else { return [] }
            retargetFavoritesDrop(group, over: node, index: index)
            return .link
        }
    }

    /// A drop that adds favorites lands between them, after Recents.
    private func retargetFavoritesDrop(_ group: FavoriteNode, over node: FavoriteNode, index: Int) {
        if node !== group, let row = group.children.firstIndex(where: { $0 === node }) {
            outlineView.setDropItem(group, dropChildIndex: max(row + 1, firstEditableIndex(in: group)))
        } else if index < 0 {
            outlineView.setDropItem(group, dropChildIndex: group.children.count)
        } else if index < firstEditableIndex(in: group) {
            outlineView.setDropItem(group, dropChildIndex: firstEditableIndex(in: group))
        }
    }

    /// The local folder of a dragged sidebar row (a disk, a mounted share,
    /// a cloud drive), found by its section and key.
    private func draggedFolder(section sectionKey: String, key: String) -> URL? {
        guard let owner = roots.first(where: { $0.key == sectionKey }) else { return nil }
        let nodes = owner.children + owner.children.flatMap(\.children)
        guard let node = nodes.first(where: { $0.key == key }),
              tagRows[node.favorite.id] == nil, workspaceRows[node.favorite.id] == nil,
              !isRecents(node), let url = node.url, url.isFileURL,
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return url
    }

    public func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        switch dragged(info) {
        case .section(let key):
            let keys = roots.map(\.key)
            guard let from = keys.firstIndex(of: key) else { return false }
            order.sections = SidebarOrder.moving(sectionChoices.map(\.key), shown: keys, from: from, to: index)
            reloadFavorites()
            return true
        case .item(let sectionKey, let key):
            guard let owner = roots.first(where: { $0.key == sectionKey }) else { return false }
            if let group = favoritesGroup, owner !== group, let folder = draggedFolder(section: sectionKey, key: key) {
                let offset = firstEditableIndex(in: group)
                apply(FavoritesEditing.add([folder], at: index < 0 ? nil : max(index - offset, 0), in: store.load()))
                return true
            }
            if owner === favoritesGroup, let id = UUID(uuidString: key) {
                apply(FavoritesEditing.move(id, to: max(index - firstEditableIndex(in: owner), 0), in: store.load()))
                return true
            }
            let keys = owner.children.map(\.key)
            guard let from = keys.firstIndex(of: key) else { return false }
            order.setItems(SidebarOrder.moving(keys, from: from, to: index), in: sectionKey)
            reloadFavorites()
            return true
        case nil where (item as? FavoriteNode).flatMap({ tagRows[$0.favorite.id] }) != nil:
            guard let node = item as? FavoriteNode, let tag = tagRows[node.favorite.id] else { return false }
            let files = droppedFiles(info)
            guard !files.isEmpty else { return false }
            do {
                try FileTags.add(tag, to: files)
            } catch {
                NSAlert(error: error).runModal()
            }
            onTagged?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.reloadOwnTags() }
            return true
        case nil:
            if let node = item as? FavoriteNode, index == NSOutlineViewDropOnItemIndex, let folder = dropFolder(of: node) {
                return dropFiles(droppedFiles(info), into: folder, modifiers: NSEvent.modifierFlags)
            }
            let folders = droppedFolders(info)
            guard !folders.isEmpty else { return false }
            let offset = favoritesGroup.map(firstEditableIndex(in:)) ?? 0
            apply(FavoritesEditing.add(folders, at: index < 0 ? nil : max(index - offset, 0), in: store.load()))
            return true
        }
    }

    /// The folder a row stands for, when files can be dropped into it:
    /// favorites, volumes, the Trash and cloud drives. Section titles, tags,
    /// workspaces and servers have no folder of their own.
    private func dropFolder(of node: FavoriteNode) -> URL? {
        guard !roots.contains(where: { $0 === node }), let url = node.url, url.isFileURL,
              tagRows[node.favorite.id] == nil, workspaceRows[node.favorite.id] == nil,
              networkServers[node.favorite.id] == nil, bookmarkRows[node.favorite.id] == nil else { return nil }
        return url
    }

    private func fileDropOperation(_ urls: [URL], into folder: URL, modifiers: NSEvent.ModifierFlags) -> NSDragOperation {
        guard !urls.isEmpty else { return [] }
        return onFileDragOperation?(urls, folder, modifiers) ?? []
    }

    /// Hands files dropped on a folder row to the window; the one way both
    /// a real drop and the test bridge take.
    private func dropFiles(_ urls: [URL], into folder: URL, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard !fileDropOperation(urls, into: folder, modifiers: modifiers).isEmpty else { return false }
        return onFileDrop?(urls, folder, modifiers) ?? false
    }

    #if DEBUG
    /// Drops `urls` on the sidebar row of `folder` as a drag would, adding
    /// the folder to Favorites for the drop when no row shows it yet.
    public func testDropFiles(_ urls: [URL], onFolder folder: URL, modifiers: NSEvent.ModifierFlags) -> Bool {
        func row() -> FavoriteNode? {
            roots.flatMap(\.children).first { $0.url?.standardizedFileURL.path == folder.standardizedFileURL.path }
        }
        var added: [Favorite]?
        if row() == nil {
            let before = store.load()
            added = before
            apply(FavoritesEditing.add([folder], at: nil, in: before))
        }
        guard let node = row(), let target = dropFolder(of: node) else { return false }
        let dropped = dropFiles(urls, into: target, modifiers: modifiers)
        if let added { apply(added) }
        return dropped
    }
    #endif

    private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }

    private func droppedFolders(_ info: NSDraggingInfo) -> [URL] {
        if let tab = info.draggingPasteboard.string(forType: .gubuTab) {
            return folderOfDraggedTab?(tab).map { [$0] } ?? []
        }
        let urls = (info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }
}

// MARK: - Node wrapper

@MainActor
final class FavoriteNode: NSObject {
    let favorite: Favorite
    let children: [FavoriteNode]
    /// Stable key used to save the sidebar order.
    var key = ""
    /// A section title: the top level of the sidebar.
    var isSection = false

    init(_ favorite: Favorite) {
        self.favorite = favorite
        self.children = (favorite.children ?? []).map(FavoriteNode.init)
        super.init()
    }

    var isGroup: Bool { favorite.kind == .group }
    var url: URL? { favorite.url }
}

// MARK: - Outline data source & delegate

extension SidebarViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FavoriteNode else { return roots.count }
        return node.children.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? FavoriteNode else { return roots[index] }
        return node.children[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FavoriteNode)?.children.isEmpty == false
    }

    /// Every section title is a group row: it looks like Finder's and
    /// shows the arrow that collapses the section under the mouse.
    public func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? FavoriteNode)?.isSection ?? false
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? FavoriteNode else { return false }
        return !node.isSection && !node.isGroup
    }

    public func outlineViewItemDidExpand(_ notification: Notification) {
        rememberExpansion(notification, collapsed: false)
    }

    public func outlineViewItemDidCollapse(_ notification: Notification) {
        rememberExpansion(notification, collapsed: true)
    }

    /// Keeps a section closed or open across reloads and launches.
    private func rememberExpansion(_ notification: Notification, collapsed: Bool) {
        guard !isRestoringExpansion,
              let node = notification.userInfo?["NSObject"] as? FavoriteNode,
              node.isSection || node.isGroup || networkServers[node.favorite.id] != nil else { return }
        sectionState.setCollapsed(collapsed, node.key)
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FavoriteNode else { return nil }

        let connected = isConnected(node)
        let ejectable = !node.isSection && !node.isGroup && (node.url.map(Self.isEjectable) == true || connected)
        let isHeader = node.isSection
        let isUnsaved = node.favorite.id == unsavedWorkspaceRowID
        let identifier = NSUserInterfaceItemIdentifier(isHeader ? "group" : (ejectable ? "volume" : (isUnsaved ? "unsaved" : "row")))
        let cell: NSTableCellView
        if let existing = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = existing
        } else {
            cell = isHeader ? SidebarHeaderCell() : NSTableCellView()
            cell.identifier = identifier

            let imageView = NSImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(imageView)
            cell.imageView = imageView

            let textField = NSTextField(labelWithString: "")
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.font = isHeader
                ? .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
                : .systemFont(ofSize: NSFont.systemFontSize)
            textField.lineBreakMode = .byTruncatingTail
            cell.addSubview(textField)
            cell.textField = textField

            var trailing = cell.trailingAnchor
            if ejectable {
                let eject = NSButton(
                    image: NSImage(systemSymbolName: "eject.fill", accessibilityDescription: NSLocalizedString("Eject", comment: "Sidebar eject button"))!,
                    target: self, action: #selector(ejectButtonPressed(_:))
                )
                eject.isBordered = false
                eject.imagePosition = .imageOnly
                eject.contentTintColor = .secondaryLabelColor
                eject.symbolConfiguration = .init(pointSize: 10, weight: .regular)
                eject.translatesAutoresizingMaskIntoConstraints = false
                eject.tag = 7
                cell.addSubview(eject)
                NSLayoutConstraint.activate([
                    eject.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    eject.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    eject.widthAnchor.constraint(equalToConstant: 16)
                ])
                trailing = eject.leadingAnchor
            }
            if isHeader, let header = cell as? SidebarHeaderCell {
                // A + that shows while the pointer is over the title, as the
                // show/hide arrow does; only Network has one (Connect to Server).
                let add = NSButton(
                    image: NSImage(systemSymbolName: "plus", accessibilityDescription: NSLocalizedString("Connect to Server…", comment: "Sidebar + button beside Network"))!,
                    target: self, action: #selector(connectToServerPressed(_:))
                )
                add.isBordered = false
                add.imagePosition = .imageOnly
                add.contentTintColor = .secondaryLabelColor
                add.symbolConfiguration = .init(pointSize: 11, weight: .medium)
                add.translatesAutoresizingMaskIntoConstraints = false
                add.isHidden = true
                cell.addSubview(add)
                NSLayoutConstraint.activate([
                    add.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    add.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    add.widthAnchor.constraint(equalToConstant: 16)
                ])
                header.hoverButton = add
                trailing = add.leadingAnchor
            }
            if isUnsaved {
                let save = NSButton(
                    image: NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: NSLocalizedString("Save as Workspace", comment: "Sidebar button that saves the unsaved tab set"))!,
                    target: self, action: #selector(saveUnsavedPressed(_:))
                )
                save.isBordered = false
                save.imagePosition = .imageOnly
                save.contentTintColor = .secondaryLabelColor
                save.symbolConfiguration = .init(pointSize: 11, weight: .regular)
                save.translatesAutoresizingMaskIntoConstraints = false
                save.toolTip = NSLocalizedString("Save these tabs as a workspace", comment: "Sidebar save button tooltip")
                cell.addSubview(save)
                NSLayoutConstraint.activate([
                    save.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    save.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    save.widthAnchor.constraint(equalToConstant: 18)
                ])
                trailing = save.leadingAnchor
            }

            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 16),
                imageView.heightAnchor.constraint(equalToConstant: 16),
                textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 6),
                textField.trailingAnchor.constraint(equalTo: trailing, constant: -4),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        if let eject = cell.viewWithTag(7) as? NSButton, let url = node.url {
            // The button carries the volume it ejects.
            eject.identifier = NSUserInterfaceItemIdentifier(url.path)
            eject.toolTip = String(format: NSLocalizedString("Eject “%@”", comment: "Sidebar eject tooltip; volume name"), node.favorite.localizedName)
        } else if let eject = cell.viewWithTag(7) as? NSButton, let bookmark = bookmarkRows[node.favorite.id] {
            eject.identifier = NSUserInterfaceItemIdentifier("bookmark:" + bookmark.id.uuidString)
            eject.toolTip = String(format: NSLocalizedString("Disconnect “%@”", comment: "Sidebar eject tooltip for a server; server name"), bookmark.name)
        }

        if let header = cell as? SidebarHeaderCell {
            header.showsHoverButton = node.key == "network"
            header.hoverButton?.toolTip = Self.connectToServerTip()
        }
        cell.textField?.stringValue = node.favorite.localizedName
        cell.textField?.textColor = isHeader ? .secondaryLabelColor : .labelColor
        cell.toolTip = isHeader
            ? NSLocalizedString("Click to show or hide the items of this section. Right-click to choose the sections shown.", comment: "Sidebar section title tooltip")
            : node.url.map { OpenDestination.tip(($0.path as NSString).abbreviatingWithTildeInPath) }
        cell.imageView?.contentTintColor = connectedRows.contains(node.favorite.id) ? Self.connectedTint : nil
        if let bookmark = bookmarkRows[node.favorite.id] {
            // Green while connected, as a light on the server.
            cell.imageView?.contentTintColor = connected ? Self.connectedTint : nil
            let state = connected
                ? NSLocalizedString("connected", comment: "Sidebar server state")
                : NSLocalizedString("not connected", comment: "Sidebar server state")
            cell.toolTip = "\(bookmark.name) — \(state)"
        }
        if isRecents(node) {
            cell.toolTip = NSLocalizedString("The files you used last", comment: "Sidebar Recents tooltip")
        }
        if isUnsaved, let unsaved = unsavedWorkspace {
            cell.textField?.textColor = .secondaryLabelColor
            cell.toolTip = String(format: NSLocalizedString("Not saved: the tabs open before the last workspace (%@). Click to open them again; the save button keeps them.", comment: "Sidebar tooltip of the unsaved tab set; the folders"), unsaved.summary)
        }
        if node.favorite.id == addWorkspaceRowID {
            cell.textField?.textColor = .secondaryLabelColor
            cell.toolTip = NSLocalizedString("Save the tabs of both sides as a workspace, to open them again with one click", comment: "Sidebar tooltip of the row that saves a new workspace")
        }
        if let workspace = workspaceRows[node.favorite.id] {
            cell.toolTip = String(format: NSLocalizedString("Open the tabs of “%@”: %@", comment: "Sidebar workspace tooltip; name, then the folders"), workspace.name, workspace.summary)
        }
        if let tag = tagRows[node.favorite.id] {
            cell.imageView?.image = TagsMenu.swatch(for: tag)
            cell.toolTip = String(format: NSLocalizedString("Show all items tagged “%@”", comment: "Sidebar tag tooltip"), TagsMenu.title(for: tag))
        } else {
            cell.imageView?.image = node.favorite.symbol.flatMap {
                NSImage(systemSymbolName: $0, accessibilityDescription: nil)
            }
        }
        return cell
    }

    @objc private func connectToServerPressed(_ sender: NSButton) {
        NSApp.sendAction(NSSelectorFromString("connectToServer:"), to: nil, from: sender)
    }

    /// "Connect to Server… (⌘K)", with the key of the shortcut layout in use.
    private static func connectToServerTip() -> String {
        let title = NSLocalizedString("Connect to Server…", comment: "Sidebar + button beside Network")
        guard let item = NSApp.mainMenu.flatMap({ findItem(NSSelectorFromString("connectToServer:"), in: $0) }),
              !item.keyEquivalent.isEmpty else { return title }
        return "\(title) (\(ShortcutFormatting.displayString(for: KeyboardShortcut(key: item.keyEquivalent, modifiers: ShortcutModifiers(flags: item.keyEquivalentModifierMask)))))"
    }

    private static func findItem(_ action: Selector, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.action == action { return item }
            if let sub = item.submenu, let found = findItem(action, in: sub) { return found }
        }
        return nil
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? FavoriteNode else { return }
        if let bookmark = bookmarkRows[node.favorite.id] {
            onSelectBookmark?(bookmark)
            outlineView.deselectAll(nil)
            return
        }
        if let server = networkServers[node.favorite.id] {
            onSelectServer?(server)
            // Deselect so clicking the same server again mounts again.
            outlineView.deselectAll(nil)
            return
        }
        if let tag = tagRows[node.favorite.id] {
            onSelectTag?(tag)
            outlineView.deselectAll(nil)
            return
        }
        if let workspace = workspaceRows[node.favorite.id] {
            onOpenWorkspace?(workspace)
            outlineView.deselectAll(nil)
            return
        }
        if node.favorite.id == addWorkspaceRowID {
            outlineView.deselectAll(nil)
            onSaveWorkspace?()
            return
        }
        if node.favorite.id == unsavedWorkspaceRowID, let unsaved = unsavedWorkspace {
            outlineView.deselectAll(nil)
            onOpenWorkspace?(unsaved)
            return
        }
        if isRecents(node) {
            // Deselected, so the next click lists the recent files afresh.
            onSelectRecents?()
            outlineView.deselectAll(nil)
            return
        }
        guard let url = node.url else { return }
        if mouseClickDestination != .here { return }
        onSelect?(url)
    }
}

/// A section title that shows its button (the + beside Network) only while
/// the pointer is over it.
final class SidebarHeaderCell: NSTableCellView {
    weak var hoverButton: NSButton?
    var showsHoverButton = false { didSet { update() } }
    private var isHovered = false { didSet { update() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    private func update() {
        hoverButton?.isHidden = !(showsHoverButton && isHovered)
    }
}
