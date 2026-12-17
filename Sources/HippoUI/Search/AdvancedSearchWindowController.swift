import AppKit
import HippoCore
import UniformTypeIdentifiers

/// Advanced search: criteria on top, results and a content preview below.
///
/// Results can be sent to a regular Hippo tab with “Show in Tab”, where the
/// normal list, Quick Look and context commands keep working.
@MainActor
public final class AdvancedSearchWindowController: NSWindowController {
    /// Called with all current results when the user asks for a tab.
    public var onShowInTab: (([FileItem]) -> Void)?
    /// Called when a folder result is opened; the caller usually opens a tab.
    public var onOpenFolder: ((URL) -> Void)?

    private let scopeLabel = NSTextField(labelWithString: "")
    private let nameField = NSSearchField()
    private let contentField = NSTextField()
    private let extensionField = NSTextField()
    private let typePopup = NSPopUpButton()
    private let recursiveButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Search subfolders", comment: "Advanced search checkbox"),
        target: nil,
        action: nil
    )
    private let spotlightButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Include Spotlight", comment: "Advanced search checkbox"),
        target: nil,
        action: nil
    )
    private static let spotlightKey = "Hippo.searchUsesSpotlight"
    private let caseButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Match case", comment: "Advanced search checkbox"),
        target: nil,
        action: nil
    )
    private static let caseKey = "Hippo.searchMatchesCase"
    private let hiddenButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Include hidden", comment: "Advanced search checkbox"),
        target: nil,
        action: nil
    )
    private let previewButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Preview", comment: "Advanced search checkbox showing the preview pane"),
        target: nil,
        action: nil
    )
    private let searchButton = NSButton(title: NSLocalizedString("Search", comment: "Advanced search button"), target: nil, action: nil)
    private let stopButton = NSButton(title: NSLocalizedString("Stop", comment: "Advanced search button stopping the search"), target: nil, action: nil)
    private let clearButton = NSButton(title: NSLocalizedString("Clear", comment: "Advanced search button clearing results"), target: nil, action: nil)
    private let showInTabButton = NSButton(title: NSLocalizedString("Show in Tab", comment: "Advanced search button"), target: nil, action: nil)
    private let quickLookButton = NSButton(title: NSLocalizedString("Quick Look", comment: "Button opening Quick Look"), target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    private let tableView = NSTableView()
    private let resultsScroll = NSScrollView()
    private let previewBox = NSView()
    private let previewTitle = NSTextField(labelWithString: "")
    private let previewText = NSTextView()

    private var scope: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    private var results: [FileItem] = []
    private var searchTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var cancellation: CancellationToken?
    private var isSearching = false

    public init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("Search", comment: "Advanced search window title")
        window.minSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        TestWindowPlacement.place(window)

        super.init(window: window)
        window.delegate = self
        configureContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static let recursiveKey = "Hippo.searchRecursive"
    private static let hiddenKey = "Hippo.searchIncludesHidden"
    private static let typeKey = "Hippo.searchItemType"

    /// Shows the window and prepares a search in `scope`. Without
    /// `recursive`, the options from the last search are kept.
    public func present(scope: URL, recursive: Bool? = nil, focusContent: Bool = false) {
        cancelSearch()
        self.scope = scope.standardizedFileURL
        scopeLabel.stringValue = self.scope.path
        scopeLabel.toolTip = self.scope.path
        let defaults = UserDefaults.standard
        let keepSubfolders = recursive
            ?? (defaults.object(forKey: Self.recursiveKey) as? Bool ?? true)
        recursiveButton.state = keepSubfolders ? .on : .off
        hiddenButton.state = defaults.bool(forKey: Self.hiddenKey) ? .on : .off
        caseButton.state = defaults.bool(forKey: Self.caseKey) ? .on : .off
        if let raw = defaults.string(forKey: Self.typeKey),
           let index = SearchCriteria.ItemType.allCases.firstIndex(where: { $0.rawValue == raw }) {
            typePopup.selectItem(at: index)
        }
        results = []
        tableView.reloadData()
        clearPreview()
        statusLabel.stringValue = NSLocalizedString("Ready", comment: "Advanced search status")
        setSearching(false)
        showWindow(nil)
        if TestWindowPlacement.isActive {
            window?.orderFront(nil)
        } else {
            window?.makeKeyAndOrderFront(nil)
        }
        window?.makeFirstResponder(focusContent ? contentField : nameField)
    }

    @objc private func spotlightToggled(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: Self.spotlightKey)
    }

    // MARK: - Layout

    private func configureContent() {
        guard let content = window?.contentView else { return }

        scopeLabel.lineBreakMode = .byTruncatingMiddle
        scopeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        scopeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let chooseButton = NSButton(
            title: NSLocalizedString("Choose…", comment: "Button choosing the search folder"),
            target: self,
            action: #selector(chooseScope(_:))
        )
        chooseButton.bezelStyle = .inline
        chooseButton.controlSize = .small
        chooseButton.toolTip = NSLocalizedString("Choose the folder to search in", comment: "Tooltip")

        let scopeRow = NSStackView(views: [scopeLabel, chooseButton])
        scopeRow.orientation = .horizontal
        scopeRow.spacing = 8

        nameField.placeholderString = NSLocalizedString("Name contains (optional)", comment: "Advanced search placeholder")
        nameField.toolTip = NSLocalizedString("Find items whose name contains this text", comment: "Tooltip")
        nameField.target = self
        nameField.action = #selector(startSearchAction(_:))
        nameField.sendsSearchStringImmediately = false
        nameField.widthAnchor.constraint(equalToConstant: 420).isActive = true

        contentField.placeholderString = NSLocalizedString("Text inside files (optional)", comment: "Advanced search placeholder")
        contentField.toolTip = NSLocalizedString("Find files that contain this text", comment: "Tooltip")
        contentField.widthAnchor.constraint(equalToConstant: 420).isActive = true
        spotlightButton.state = UserDefaults.standard.bool(forKey: Self.spotlightKey) ? .on : .off
        spotlightButton.target = self
        spotlightButton.action = #selector(spotlightToggled(_:))
        spotlightButton.toolTip = NSLocalizedString("Also ask Spotlight for the text, so PDFs, Word, Pages and other indexed documents are found too. Only works where Spotlight indexes, usually not on network or SFTP drives.", comment: "Tooltip")
        let contentRow = NSStackView(views: [contentField, spotlightButton])
        contentRow.orientation = .horizontal
        contentRow.spacing = 8

        extensionField.placeholderString = NSLocalizedString("pdf, txt", comment: "Advanced search placeholder for file extensions")
        extensionField.toolTip = NSLocalizedString("Limit results to these file extensions, separated by commas or spaces", comment: "Tooltip")
        extensionField.widthAnchor.constraint(equalToConstant: 110).isActive = true

        typePopup.addItems(withTitles: SearchCriteria.ItemType.allCases.map(Self.localizedTitle))
        typePopup.selectItem(at: 0)
        typePopup.controlSize = .small
        typePopup.toolTip = NSLocalizedString("Search for files, folders or both", comment: "Tooltip")

        recursiveButton.state = .on
        recursiveButton.toolTip = NSLocalizedString("Also search all folders inside the chosen folder", comment: "Tooltip")
        hiddenButton.state = .off
        hiddenButton.toolTip = NSLocalizedString("Also find hidden files and folders", comment: "Tooltip")
        caseButton.toolTip = NSLocalizedString("Name and text must match upper and lower case exactly", comment: "Tooltip")

        let optionsRow = NSStackView(views: [
            extensionField,
            NSTextField(labelWithString: NSLocalizedString("Type:", comment: "Advanced search label")),
            typePopup,
            recursiveButton,
            hiddenButton,
            caseButton
        ])
        optionsRow.orientation = .horizontal
        optionsRow.spacing = 8

        let grid = NSGridView(views: [])
        grid.addRow(with: [label(NSLocalizedString("Search in:", comment: "Advanced search label")), scopeRow])
        grid.addRow(with: [label(NSLocalizedString("Name contains:", comment: "Advanced search label")), nameField])
        grid.addRow(with: [label(NSLocalizedString("Text in contents:", comment: "Advanced search label")), contentRow])
        grid.addRow(with: [label(NSLocalizedString("Extensions:", comment: "Advanced search label")), optionsRow])
        grid.columnSpacing = 10
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.translatesAutoresizingMaskIntoConstraints = false

        searchButton.target = self
        searchButton.action = #selector(startSearchAction(_:))
        searchButton.bezelStyle = .rounded
        searchButton.keyEquivalent = "\r"
        searchButton.toolTip = NSLocalizedString("Start the search", comment: "Tooltip")
        stopButton.target = self
        stopButton.action = #selector(stopSearch(_:))
        stopButton.bezelStyle = .rounded
        stopButton.isHidden = true
        stopButton.toolTip = NSLocalizedString("Stop the running search", comment: "Tooltip")
        clearButton.target = self
        clearButton.action = #selector(clearResults(_:))
        clearButton.bezelStyle = .rounded
        clearButton.toolTip = NSLocalizedString("Remove all results", comment: "Tooltip")
        previewButton.state = .off
        previewButton.target = self
        previewButton.action = #selector(togglePreview(_:))
        previewButton.toolTip = NSLocalizedString("Show a preview of the selected file", comment: "Tooltip")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [
            searchButton,
            stopButton,
            clearButton,
            spacer,
            previewButton
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        // Results header.
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false

        quickLookButton.target = self
        quickLookButton.action = #selector(quickLookSelection(_:))
        quickLookButton.bezelStyle = .inline
        quickLookButton.controlSize = .small
        quickLookButton.isEnabled = false
        quickLookButton.toolTip = NSLocalizedString("Preview the selected items with Quick Look", comment: "Tooltip")

        showInTabButton.target = self
        showInTabButton.action = #selector(showInTab(_:))
        showInTabButton.bezelStyle = .inline
        showInTabButton.controlSize = .small
        showInTabButton.isEnabled = false
        showInTabButton.toolTip = NSLocalizedString("Show all results in a new tab", comment: "Tooltip")

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let resultsHeader = NSStackView(views: [
            statusLabel,
            progressIndicator,
            headerSpacer,
            quickLookButton,
            showInTabButton
        ])
        resultsHeader.orientation = .horizontal
        resultsHeader.spacing = 8
        resultsHeader.translatesAutoresizingMaskIntoConstraints = false

        configureTable()
        resultsScroll.documentView = tableView
        resultsScroll.hasVerticalScroller = true
        resultsScroll.hasHorizontalScroller = true
        resultsScroll.autohidesScrollers = true
        resultsScroll.translatesAutoresizingMaskIntoConstraints = false

        configurePreview()
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewBox.isHidden = true
        previewBox.widthAnchor.constraint(equalToConstant: 320).isActive = true

        let resultsArea = NSStackView(views: [resultsScroll, previewBox])
        resultsArea.orientation = .horizontal
        resultsArea.spacing = 10
        resultsArea.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(grid)
        content.addSubview(buttons)
        content.addSubview(separator)
        content.addSubview(resultsHeader)
        content.addSubview(resultsArea)

        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),

            buttons.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),

            separator.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 10),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),

            resultsHeader.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            resultsHeader.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            resultsHeader.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),

            resultsArea.topAnchor.constraint(equalTo: resultsHeader.bottomAnchor, constant: 6),
            resultsArea.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            resultsArea.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            resultsArea.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = .secondaryLabelColor
        field.alignment = .right
        return field
    }

    private func configureTable() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 22
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.style = .inset
        tableView.target = self
        tableView.doubleAction = #selector(openResult(_:))

        addColumn("Name", title: NSLocalizedString("Name", comment: "Search results column"), width: 200)
        addColumn("Path", title: NSLocalizedString("Path", comment: "Search results column"), width: 380)
        addColumn("Size", title: NSLocalizedString("Size", comment: "Search results column"), width: 80, alignment: .right)
        addColumn("Kind", title: NSLocalizedString("Kind", comment: "Search results column"), width: 120)
        addColumn("Modified", title: NSLocalizedString("Modified", comment: "Search results column"), width: 140)

        let menu = NSMenu()
        menu.addItem(withTitle: NSLocalizedString("Open", comment: "Search results menu item"), action: #selector(openResult(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Quick Look", comment: "Button opening Quick Look"), action: #selector(quickLookSelection(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Get Info", comment: "Search results menu item"), action: #selector(getInfoSelection(_:)), keyEquivalent: "")
        menu.addItem(withTitle: NSLocalizedString("Show in Tab", comment: "Advanced search button"), action: #selector(showInTab(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Reveal in Finder", comment: "Search results menu item"), action: #selector(revealSelection(_:)), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        tableView.menu = menu
    }

    private func addColumn(
        _ identifier: String,
        title: String,
        width: CGFloat,
        alignment: NSTextAlignment = .left
    ) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.title = title
        column.width = width
        column.minWidth = 60
        column.headerCell.alignment = alignment
        tableView.addTableColumn(column)
    }

    private func configurePreview() {
        previewTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        previewTitle.textColor = .secondaryLabelColor
        previewTitle.lineBreakMode = .byTruncatingMiddle
        previewTitle.translatesAutoresizingMaskIntoConstraints = false

        let previewQuickLook = NSButton(
            title: NSLocalizedString("Quick Look", comment: "Button opening Quick Look"),
            target: self,
            action: #selector(quickLookSelection(_:))
        )
        previewQuickLook.toolTip = NSLocalizedString("Preview the selected items with Quick Look", comment: "Tooltip")
        previewQuickLook.bezelStyle = .inline
        previewQuickLook.controlSize = .small
        previewQuickLook.setContentCompressionResistancePriority(.required, for: .horizontal)

        previewText.isEditable = false
        previewText.isSelectable = true
        previewText.drawsBackground = false
        previewText.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        previewText.textContainerInset = NSSize(width: 6, height: 6)
        previewText.isVerticallyResizable = true
        previewText.isHorizontallyResizable = false
        previewText.autoresizingMask = [.width]
        previewText.textContainer?.widthTracksTextView = true

        let previewScroll = NSScrollView()
        previewScroll.documentView = previewText
        previewScroll.hasVerticalScroller = true
        previewScroll.hasHorizontalScroller = false
        previewScroll.autohidesScrollers = true
        previewScroll.drawsBackground = false
        previewScroll.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView(views: [previewTitle, previewQuickLook])
        header.orientation = .horizontal
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        previewBox.addSubview(header)
        previewBox.addSubview(previewScroll)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: previewBox.topAnchor),
            header.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor),

            previewScroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            previewScroll.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor),
            previewScroll.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor),
            previewScroll.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor)
        ])
    }

    // MARK: - Search lifecycle

    @objc private func chooseScope(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = scope
        panel.prompt = NSLocalizedString("Search Here", comment: "Open panel button choosing the search folder")
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.scope = url.standardizedFileURL
            self?.scopeLabel.stringValue = url.path
            self?.scopeLabel.toolTip = url.path
        }
    }

    @objc private func startSearchAction(_ sender: Any?) {
        startSearch()
    }

    private func startSearch() {
        cancelSearch()
        results = []
        tableView.reloadData()
        clearPreview()
        showInTabButton.isEnabled = false
        quickLookButton.isEnabled = false

        let type = SearchCriteria.ItemType.allCases[max(0, typePopup.indexOfSelectedItem)]
        // Kept for the next search.
        let defaults = UserDefaults.standard
        defaults.set(recursiveButton.state == .on, forKey: Self.recursiveKey)
        defaults.set(hiddenButton.state == .on, forKey: Self.hiddenKey)
        defaults.set(caseButton.state == .on, forKey: Self.caseKey)
        defaults.set(type.rawValue, forKey: Self.typeKey)
        let criteria = SearchCriteria(
            root: scope,
            nameContains: nameField.stringValue,
            contentContains: contentField.stringValue,
            recursive: recursiveButton.state == .on,
            includeHidden: hiddenButton.state == .on,
            itemType: type,
            extensions: extensionField.stringValue
                .split(whereSeparator: { $0 == "," || $0 == " " })
                .map(String.init),
            useSpotlight: spotlightButton.state == .on && scope.isFileURL,
            caseSensitive: caseButton.state == .on
        )

        let token = CancellationToken()
        cancellation = token
        setSearching(true)
        statusLabel.stringValue = NSLocalizedString("Searching…", comment: "Advanced search status")

        searchTask = Task { [weak self] in
            for await event in SearchEngine().search(criteria, cancellation: token) {
                guard let self else { return }
                switch event {
                case .batch(let batch):
                    guard !batch.isEmpty else { continue }
                    self.appendResults(batch)
                case .progress(let progress):
                    self.statusLabel.stringValue = Self.progressText(progress)
                case .finished(let summary):
                    self.finishSearch(summary)
                }
            }
        }
    }

    private func appendResults(_ batch: [FileItem]) {
        let selectedURLs = Set(tableView.selectedRowIndexes.compactMap { row in
            row < results.count ? results[row].url : nil
        })
        results.append(contentsOf: batch)
        tableView.reloadData()

        // Keep a preview open while more batches arrive.
        if !selectedURLs.isEmpty {
            let rows = IndexSet(results.enumerated().compactMap { index, item in
                selectedURLs.contains(item.url) ? index : nil
            })
            tableView.selectRowIndexes(rows, byExtendingSelection: false)
        }
    }

    private func finishSearch(_ summary: SearchSummary) {
        setSearching(false)
        cancellation = nil
        searchTask = nil

        var text = summary.matched == 1
            ? NSLocalizedString("1 result", comment: "Advanced search status, singular")
            : String(
                format: NSLocalizedString("%@ results", comment: "Advanced search status; formatted result count"),
                Self.number(summary.matched)
            )
        text += String(
            format: NSLocalizedString(" · scanned %@", comment: "Advanced search status suffix; formatted item count"),
            Self.number(summary.scanned)
        )
        if summary.truncated {
            text += NSLocalizedString(" · limit reached", comment: "Advanced search status suffix")
        }
        if summary.cancelled {
            text += NSLocalizedString(" · stopped", comment: "Advanced search status suffix")
        }
        statusLabel.stringValue = text

        showInTabButton.isEnabled = !results.isEmpty
        if tableView.selectedRowIndexes.isEmpty, !results.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        quickLookButton.isEnabled = !tableView.selectedRowIndexes.isEmpty
    }

    @objc private func stopSearch(_ sender: Any?) {
        cancellation?.cancel()
        statusLabel.stringValue = NSLocalizedString("Stopping…", comment: "Advanced search status")
    }

    private func cancelSearch() {
        cancellation?.cancel()
        cancellation = nil
        searchTask?.cancel()
        searchTask = nil
        setSearching(false)
    }

    @objc private func clearResults(_ sender: Any?) {
        cancelSearch()
        results = []
        tableView.reloadData()
        clearPreview()
        statusLabel.stringValue = NSLocalizedString("Ready", comment: "Advanced search status")
        showInTabButton.isEnabled = false
        quickLookButton.isEnabled = false
    }

    private func setSearching(_ searching: Bool) {
        isSearching = searching
        searchButton.isEnabled = !searching
        stopButton.isHidden = !searching
        stopButton.isEnabled = searching
        if searching {
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
        }
    }

    private static func progressText(_ progress: SearchProgress) -> String {
        if progress.finished { return NSLocalizedString("Finishing…", comment: "Advanced search status") }
        let base = String(
            format: NSLocalizedString(
                "Scanning… %1$@ items · %2$@ found",
                comment: "Advanced search progress; formatted scanned and matched counts"
            ),
            number(progress.scanned),
            number(progress.matched)
        )
        return progress.currentName.isEmpty ? base : "\(base) · \(progress.currentName)"
    }

    private static func localizedTitle(_ type: SearchCriteria.ItemType) -> String {
        switch type {
        case .all: return NSLocalizedString("Everything", comment: "Advanced search type popup item")
        case .files: return NSLocalizedString("Files only", comment: "Advanced search type popup item")
        case .folders: return NSLocalizedString("Folders only", comment: "Advanced search type popup item")
        }
    }

    private static func number(_ value: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    // MARK: - Results actions

    private var selectedResults: [FileItem] {
        tableView.selectedRowIndexes.compactMap { row in
            row < results.count ? results[row] : nil
        }
    }

    private var selectedResult: FileItem? { selectedResults.first }

    @objc private func openResult(_ sender: Any?) {
        guard let item = selectedResult else { return }
        if item.isBrowsableDirectory {
            onOpenFolder?(item.url)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    @objc private func quickLookSelection(_ sender: Any?) {
        let urls = selectedResults.map(\.url)
        guard !urls.isEmpty else { return }
        QuickLookController.shared.present(urls)
    }

    @objc private func getInfoSelection(_ sender: Any?) {
        let urls = selectedResults.map(\.url)
        guard !urls.isEmpty else { return }
        NotificationCenter.default.post(
            name: .hippoGetInfo,
            object: self,
            userInfo: ["urls": urls]
        )
    }

    @objc private func showInTab(_ sender: Any?) {
        guard !results.isEmpty else { return }
        onShowInTab?(results)
    }

    @objc private func revealSelection(_ sender: Any?) {
        let urls = selectedResults.map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc private func togglePreview(_ sender: NSButton) {
        previewBox.isHidden = sender.state == .off
        if sender.state == .on {
            updatePreview()
        }
    }

    // MARK: - Preview

    private struct Preview {
        var text: String
        var note: String
    }

    private func clearPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewTitle.stringValue = NSLocalizedString("No selection", comment: "Search preview title")
        previewTitle.toolTip = nil
        previewText.string = ""
    }

    private func updatePreview() {
        previewTask?.cancel()
        quickLookButton.isEnabled = !selectedResults.isEmpty

        guard let item = selectedResult, previewButton.state == .on else {
            clearPreview()
            return
        }

        previewTitle.stringValue = item.name
        previewTitle.toolTip = item.url.path

        if item.isDirectory {
            previewText.string = String(
                format: NSLocalizedString("Folder\n\n%@", comment: "Search preview for a folder; folder path"),
                item.url.path
            )
            return
        }

        previewText.string = NSLocalizedString("Loading…", comment: "Search preview")
        let url = item.url
        previewTask = Task { [weak self] in
            let preview = await Task.detached(priority: .userInitiated) {
                Self.loadPreview(url)
            }.value
            guard let self, !Task.isCancelled, self.selectedResult?.url == url else { return }
            self.previewText.string = preview.text
            self.previewTitle.stringValue = "\(item.name) — \(preview.note)"
        }
    }

    nonisolated private static func loadPreview(_ url: URL) -> Preview {
        let limit = 256 << 10
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return Preview(
                text: NSLocalizedString("Could not read this file.", comment: "Search preview"),
                note: NSLocalizedString("unreadable", comment: "Search preview note")
            )
        }
        defer { try? handle.close() }

        let data = (try? handle.read(upToCount: limit + 1)) ?? Data()
        if data.isEmpty { return Preview(text: "", note: NSLocalizedString("0 bytes", comment: "Search preview note for an empty file")) }
        let truncated = data.count > limit
        let slice = truncated ? data.prefix(limit) : data

        if slice.prefix(4096).contains(0) {
            return Preview(
                text: NSLocalizedString("Binary file.\n\nUse Quick Look to preview it.", comment: "Search preview"),
                note: NSLocalizedString("binary", comment: "Search preview note")
            )
        }

        let text = String(data: slice, encoding: .utf8)
            ?? String(data: slice, encoding: .isoLatin1)
            ?? ""
        var note = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        if truncated { note += NSLocalizedString(" preview", comment: "Search preview note suffix after the file size") }
        return Preview(text: text, note: note)
    }
}

// MARK: - Table

extension AdvancedSearchWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        results.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < results.count, let column = tableColumn else { return nil }
        let item = results[row]

        let text: String
        let color: NSColor
        let alignment: NSTextAlignment
        switch column.identifier.rawValue {
        case "Name":
            (text, color, alignment) = (item.name, .labelColor, .left)
        case "Path":
            (text, color, alignment) = (item.url.path, .secondaryLabelColor, .left)
        case "Size":
            (text, color, alignment) = (
                item.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: item.size ?? 0, countStyle: .file),
                .secondaryLabelColor,
                .right
            )
        case "Kind":
            (text, color, alignment) = (item.kind, .secondaryLabelColor, .left)
        case "Modified":
            (text, color, alignment) = (
                item.modified.map { Self.dateFormatter.string(from: $0) } ?? "—",
                .secondaryLabelColor,
                .left
            )
        default:
            (text, color, alignment) = ("", .labelColor, .left)
        }

        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = item.url.path
        return field
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updatePreview()
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}

// MARK: - Window

extension AdvancedSearchWindowController: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        cancelSearch()
        previewTask?.cancel()
    }
}
