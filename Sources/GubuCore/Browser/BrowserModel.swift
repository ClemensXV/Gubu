import Foundation

/// Observable state of one browser pane.
///
/// The model owns navigation history, the current listing, sorting and the
/// async load lifecycle. Views observe it through `onChange` so the same model
/// can back both the AppKit table and a future SwiftUI surface.
@MainActor
public final class BrowserModel {
    public private(set) var directory: URL
    public private(set) var items: [FileItem] = [] {
        didSet { invalidateDerivedCache() }
    }
    public private(set) var isLoading = false
    /// When the listing on screen, or the one on its way, was asked for.
    public private(set) var loadStartedAt = Date.distantPast
    public private(set) var lastError: Error?

    public private(set) var backStack: [URL] = []
    public private(set) var forwardStack: [URL] = []

    public var settings: ViewSettings {
        didSet {
            guard oldValue != settings else { return }
            if !isApplyingStoredSettings {
                settingsStore?.set(settings, for: directory.path)
            }
            invalidateDerivedCache()
            if oldValue.showHidden != settings.showHidden, !suppressReload {
                reload()
            } else {
                notify()
            }
        }
    }

    /// Case-insensitive filter applied to the current folder. Set to an empty
    /// string to show everything.
    public var searchQuery: String = "" {
        didSet {
            guard oldValue != searchQuery else { return }
            invalidateDerivedCache()
            notify()
        }
    }

    /// Whether `searchQuery` matches upper and lower case exactly.
    public var searchCaseSensitive: Bool = false {
        didSet {
            guard oldValue != searchCaseSensitive else { return }
            invalidateDerivedCache()
            notify()
        }
    }

    /// Called on the main actor whenever visible state changes.
    public var onChange: (() -> Void)?
    /// Called when a load fails, with a user-presentable error.
    public var onError: ((Error) -> Void)?

    private let provider: FileProvider
    private let settingsStore: ViewSettingsStore?

    /// A new model showing the same folder with the same view settings, for
    /// a copied tab. Its history starts fresh.
    public func duplicate() -> BrowserModel {
        BrowserModel(provider: provider, directory: directory, settings: settings, settingsStore: settingsStore)
    }
    private var loadTask: Task<Void, Never>?
    private var watcher: DirectoryWatcher?
    private var generation = 0
    private var isApplyingStoredSettings = false
    private var suppressReload = false
    /// Sorted/filtered and grouped views are expensive for large folders and
    /// are recomputed only when items, sorting or the query changes.
    private var displayCache: [FileItem]?
    private var groupCache: [(title: String, items: [FileItem])]?

    public init(
        provider: FileProvider,
        directory: URL,
        settings: ViewSettings = .default,
        settingsStore: ViewSettingsStore? = nil
    ) {
        self.provider = provider
        self.settingsStore = settingsStore
        self.directory = directory
        var initial = settingsStore?.settings(for: directory.path) ?? settings
        // Hidden files are one switch for the whole app, not per folder.
        if let global = Self.globalShowHidden { initial.showHidden = global }
        self.settings = initial
    }

    /// App-wide "show hidden files" switch; nil until it was first set.
    public static let showHiddenKey = "Gubu.showHidden"
    public static var globalShowHidden: Bool? {
        get { UserDefaults.standard.object(forKey: showHiddenKey) as? Bool }
        set { UserDefaults.standard.set(newValue, forKey: showHiddenKey) }
    }

    // MARK: - Derived state

    /// Items in display order, narrowed by `searchQuery` when it is set.
    public var displayItems: [FileItem] {
        if let displayCache { return displayCache }
        let sorted = FileItemOrdering.sorted(items, by: settings.sort)
        let filtered = FileItemOrdering.filtered(sorted, by: searchQuery, caseSensitive: searchCaseSensitive)
        displayCache = filtered
        return filtered
    }

    /// Items grouped for sectioned presentation.
    public var groupedItems: [(title: String, items: [FileItem])] {
        if let groupCache { return groupCache }
        let grouped = FileItemOrdering.grouped(displayItems, by: settings.group)
        groupCache = grouped
        return grouped
    }

    private func invalidateDerivedCache() {
        displayCache = nil
        groupCache = nil
    }

    /// True when this pane shows a fixed search-result set instead of a folder.
    public var isSearchResults: Bool {
        provider.identifier == SearchResultsProvider.identifierValue
    }

    /// True for an SFTP/FTP-backed pane.
    public var isRemote: Bool {
        provider.identifier.hasPrefix("remote:")
    }

    /// True for a read-only archive browser pane.
    public var isArchive: Bool {
        provider.identifier == ArchiveFileProvider.identifierValue
    }

    /// Provider behind this pane; used by remote-specific actions.
    public var fileProvider: FileProvider { provider }

    /// User-facing name of the current location.
    /// The name of the list of the files used last, which is a results
    /// tab under this name.
    public static var recentsName: String {
        NSLocalizedString("Recents", comment: "Sidebar item: the files used last")
    }

    /// The pane lists the files used last.
    public var isRecents: Bool { isSearchResults && directory.lastPathComponent == Self.recentsName }

    public var displayName: String {
        if isRemote || isArchive { return provider.displayName }
        if isRecents { return Self.recentsName }
        if isSearchResults { return NSLocalizedString("Search Results", comment: "Title of a search results tab") }
        if directory.path.hasSuffix("/com~apple~CloudDocs") { return "iCloud Drive" }
        let name = directory.lastPathComponent
        return name.isEmpty ? "/" : name
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
    public var canGoUp: Bool { directory.path != "/" }

    public var totalSize: Int64 {
        items.reduce(0) { $0 + ($1.size ?? 0) }
    }

    // MARK: - Navigation

    /// Called whenever a model shows a new folder; the app records local
    /// folders in Recent Folders.
    public static var onVisit: ((BrowserModel) -> Void)?

    private func didVisit() {
        guard !isSearchResults, !isRemote, !isArchive, directory.isFileURL else { return }
        Self.onVisit?(self)
    }

    public func navigate(to url: URL, addToHistory: Bool = true) {
        let standardized = url.standardizedFileURL
        guard standardized != directory else {
            reload()
            return
        }
        if addToHistory {
            backStack.append(directory)
            forwardStack.removeAll()
        }
        searchQuery = ""
        directory = standardized
        applyStoredSettings()
        items = []
        load()
        didVisit()
    }

    /// Goes back `steps` folders at once, as when picking from the
    /// history menu; the skipped folders move onto the forward stack.
    public func goBack(steps: Int = 1) {
        guard steps >= 1, steps <= backStack.count else { return }
        for _ in 0..<steps {
            forwardStack.append(directory)
            directory = backStack.removeLast()
        }
        searchQuery = ""
        applyStoredSettings()
        items = []
        load()
        didVisit()
    }

    public func goForward(steps: Int = 1) {
        guard steps >= 1, steps <= forwardStack.count else { return }
        for _ in 0..<steps {
            backStack.append(directory)
            directory = forwardStack.removeLast()
        }
        searchQuery = ""
        applyStoredSettings()
        items = []
        load()
        didVisit()
    }

    public func goUp() {
        guard canGoUp else { return }
        navigate(to: directory.deletingLastPathComponent())
    }

    public func reload() {
        load()
    }

    /// A change on disk seen by the folder watcher. In a busy folder (the
    /// system's temporary folder, say) changes come faster than a large
    /// listing takes; restarting the listing on each one would never let it
    /// finish. A listing under way is let finish, then one more follows.
    private var changeWhileLoading = false

    /// A tab that is not shown: changes on disk only mark it stale, and it
    /// lists its folder again when it is shown. Twenty tabs on a busy folder
    /// would otherwise each read it again on every change.
    public var isInBackground = false {
        didSet {
            guard !isInBackground, staleInBackground else { return }
            staleInBackground = false
            load()
        }
    }
    private var staleInBackground = false

    private func reloadForChange() {
        if isInBackground {
            staleInBackground = true
            return
        }
        if isLoading, loadTask != nil {
            changeWhileLoading = true
            return
        }
        load()
    }

    /// Takes items that no longer exist (moved to the Trash) out of the
    /// listing at once, without waiting for a whole new listing.
    public func removeGone(_ urls: [URL]) {
        let fm = FileManager.default
        let gone = Set(urls.filter { !fm.fileExists(atPath: $0.path) }.map(\.standardizedFileURL))
        guard !gone.isEmpty else { return }
        let before = items.count
        items.removeAll { gone.contains($0.url.standardizedFileURL) }
        if items.count != before { notify() }
    }

    /// Shows a renamed item under its new name at once (also when only the
    /// case changed), without waiting for a whole new listing.
    public func replaceRenamed(_ old: URL, with item: FileItem) {
        guard let index = items.firstIndex(where: { $0.url.standardizedFileURL == old.standardizedFileURL }) else { return }
        items[index] = item
        notify()
    }

    /// Puts an item Gubu just made (New Folder, New File) into the listing
    /// at once, so it can be named without waiting for a whole new listing:
    /// in a large or busy folder that can take seconds.
    public func insertCreated(_ item: FileItem) {
        // Compared by path: a URL with a trailing slash differs from one without.
        guard item.url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              !items.contains(where: { $0.url.standardizedFileURL == item.url.standardizedFileURL }) else { return }
        items.append(item)
        notify()
    }

    // MARK: - Mutation helpers

    public func applySort(_ key: SortKey, ascending: Bool? = nil) {
        var sort = settings.sort
        if sort.key == key {
            sort.ascending = ascending ?? !sort.ascending
        } else {
            sort.key = key
            sort.ascending = ascending ?? true
        }
        settings.sort = sort
    }

    // MARK: - Loading

    private func load() {
        changeWhileLoading = false
        loadTask?.cancel()
        generation += 1
        let currentGeneration = generation
        let target = directory
        let options = ListOptions(showHidden: settings.showHidden)
        let provider = self.provider
        let sort = settings.sort
        let query = searchQuery
        let caseSensitive = searchCaseSensitive

        loadStartedAt = Date()
        isLoading = true
        lastError = nil
        ensureWatcher()
        notify()

        loadTask = Task { [weak self] in
            let result: Result<[FileItem], Error>
            var prepared: [FileItem]?
            do {
                let listed = try await provider.list(target, options: options)
                // Sorted here, off the main thread, so a large folder does
                // not hold up the window while it is put in order.
                prepared = await Self.displayOrder(of: listed, sort: sort, query: query, caseSensitive: caseSensitive)
                result = .success(listed)
            } catch {
                result = .failure(error)
            }

            guard !Task.isCancelled else { return }
            guard let self, self.generation == currentGeneration else { return }

            self.isLoading = false
            switch result {
            case .success(let listed):
                self.items = listed
                // Still what was asked for: sorting or the filter may have
                // changed while the folder was read.
                if let prepared, self.settings.sort == sort,
                   self.searchQuery == query, self.searchCaseSensitive == caseSensitive {
                    self.displayCache = prepared
                }
                self.lastError = nil
            case .failure(let error):
                self.items = []
                self.lastError = error
                self.onError?(error)
            }
            self.notify()
            if self.changeWhileLoading { self.load() }
        }
    }

    /// The listing in display order, worked out away from the main actor.
    private nonisolated static func displayOrder(
        of items: [FileItem],
        sort: SortDescriptor,
        query: String,
        caseSensitive: Bool
    ) async -> [FileItem] {
        let sorted = FileItemOrdering.sorted(items, by: sort)
        return FileItemOrdering.filtered(sorted, by: query, caseSensitive: caseSensitive)
    }

    private func notify() {
        onChange?()
        NotificationCenter.default.post(name: .gubuBrowserModelDidChange, object: self)
    }

    /// Applies the settings remembered for the current folder, if any.
    private func applyStoredSettings() {
        guard var stored = settingsStore?.settings(for: directory.path) else { return }
        // Folders remember sorting and view, but hidden files stay as they are.
        stored.showHidden = settings.showHidden
        suppressReload = true
        isApplyingStoredSettings = true
        settings = stored
        isApplyingStoredSettings = false
        suppressReload = false
    }

    /// Keeps a single FSEvents stream pointed at the current directory.
    private func ensureWatcher() {
        guard directory.isFileURL else {
            watcher?.stop()
            return
        }
        if watcher == nil {
            watcher = DirectoryWatcher { [weak self] in
                Task { @MainActor [weak self] in
                    self?.reloadForChange()
                }
            }
        }
        watcher?.watch(directory)
    }
}

public extension Notification.Name {
    /// Posted on the main actor whenever a `BrowserModel` changes.
    static let gubuBrowserModelDidChange = Notification.Name("GubuBrowserModelDidChange")
}
