import AppKit
import GubuCore

/// Configure Favorites: the list ⌃D and the sidebar show, as Total
/// Commander's window for its directory menu. A sheet, so nothing else
/// changes the favorites meanwhile; Done takes the changes, Cancel none.
@MainActor
public final class FavoritesEditorWindowController: NSWindowController {
    /// The changed list, after Done.
    public var onSave: ((FavoritesList) -> Void)?
    public var onDismiss: (() -> Void)?

    private var list: FavoritesList
    private let folder: URL?
    private weak var parentWindow: NSWindow?

    private let outlineView = FavoritesOutlineView()
    private let scrollView = NSScrollView()
    private let pathField = NSTextField()
    private let chooseButton = NSButton(title: NSLocalizedString("Choose…", comment: "Configure favorites button: another folder for the favorite"), target: nil, action: nil)
    private let note = NSTextField(labelWithString: " ")
    private let renameButton = NSButton(title: NSLocalizedString("Change Title", comment: "Configure favorites button"), target: nil, action: nil)
    private let deleteButton = NSButton(title: NSLocalizedString("Delete", comment: "Configure favorites button"), target: nil, action: nil)
    /// Whose folder the path field shows: typing ends after the selection
    /// has moved on.
    private var pathOwner: UUID?

    /// `folder` is where Add Folder… starts.
    public init(list: FavoritesList, folder: URL?) {
        self.list = list
        self.folder = folder
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.title = NSLocalizedString("Configure Favorites", comment: "Window title")
        window.minSize = NSSize(width: 480, height: 340)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        TestWindowPlacement.place(window)
        super.init(window: window)
        configureContent()
        reload(selecting: list.items.first?.id)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present(on parent: NSWindow) {
        parentWindow = parent
        guard let window else { return }
        parent.beginSheet(window)
        window.makeFirstResponder(outlineView)
    }

    // MARK: - Layout

    private func configureContent() {
        guard let content = window?.contentView else { return }
        let column = NSTableColumn(identifier: .init("title"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowHeight = 24
        outlineView.style = .inset
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.registerForDraggedTypes([Self.dragType])
        outlineView.onDelete = { [weak self] in self?.deleteSelected(nil) }
        outlineView.setAccessibilityLabel(NSLocalizedString("Favorites", comment: "Sidebar section"))
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder

        let addButton = NSButton(title: NSLocalizedString("Add Folder…", comment: "Configure favorites button"), target: self, action: #selector(addFolder(_:)))
        addButton.toolTip = NSLocalizedString("Choose a folder to add after the selected one, or in the selected submenu", comment: "Tooltip")
        let submenuButton = NSButton(title: NSLocalizedString("New Submenu", comment: "Configure favorites button"), target: self, action: #selector(addSubmenu(_:)))
        submenuButton.toolTip = NSLocalizedString("A submenu in the menu, and a group in the sidebar. Drag favorites into it", comment: "Tooltip")
        renameButton.target = self
        renameButton.action = #selector(renameSelected(_:))
        renameButton.toolTip = NSLocalizedString("Another title in this list; the folder keeps its name", comment: "Tooltip")
        deleteButton.target = self
        deleteButton.action = #selector(deleteSelected(_:))
        deleteButton.toolTip = NSLocalizedString("Take it out of the favorites (⌫); the folder stays where it is", comment: "Tooltip")
        let buttons = NSStackView(views: [addButton, submenuButton, renameButton, deleteButton])
        buttons.orientation = .vertical
        buttons.spacing = 8
        buttons.setHuggingPriority(.required, for: .horizontal)
        for button in [addButton, submenuButton, renameButton, deleteButton] {
            button.bezelStyle = .rounded
            button.widthAnchor.constraint(equalTo: buttons.widthAnchor).isActive = true
        }

        let pathLabel = NSTextField(labelWithString: NSLocalizedString("Folder:", comment: "Configure favorites label before the path"))
        pathLabel.setContentHuggingPriority(.required, for: .horizontal)
        pathField.delegate = self
        pathField.lineBreakMode = .byTruncatingMiddle
        pathField.setAccessibilityLabel(NSLocalizedString("Folder", comment: "Accessibility label"))
        chooseButton.target = self
        chooseButton.action = #selector(chooseFolder(_:))
        chooseButton.bezelStyle = .rounded
        chooseButton.setContentHuggingPriority(.required, for: .horizontal)
        let pathRow = NSStackView(views: [pathLabel, pathField, chooseButton])
        pathRow.spacing = 8

        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let cancel = NSButton(title: NSLocalizedString("Cancel", comment: "Button"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .rounded
        let done = NSButton(title: NSLocalizedString("Done", comment: "Button"), target: self, action: #selector(done(_:)))
        done.keyEquivalent = "\r"
        done.bezelStyle = .rounded
        let bottom = NSStackView(views: [cancel, done])
        bottom.spacing = 8

        for view in [scrollView, buttons, pathRow, note, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -12),
            scrollView.bottomAnchor.constraint(equalTo: pathRow.topAnchor, constant: -12),
            buttons.topAnchor.constraint(equalTo: scrollView.topAnchor),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            pathRow.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            pathRow.trailingAnchor.constraint(equalTo: buttons.trailingAnchor),
            pathRow.bottomAnchor.constraint(equalTo: note.topAnchor, constant: -4),
            note.leadingAnchor.constraint(equalTo: pathField.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: buttons.trailingAnchor),
            note.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -12),
            bottom.trailingAnchor.constraint(equalTo: buttons.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
    }

    // MARK: - List

    /// Rows of the outline: the ids, as objects that stay the same.
    private var rows: [UUID: NSUUID] = [:]
    private func row(_ id: UUID) -> NSUUID {
        if let row = rows[id] { return row }
        let row = id as NSUUID
        rows[id] = row
        return row
    }
    private func id(_ item: Any?) -> UUID? { (item as? NSUUID).map { $0 as UUID } }

    private var selectedID: UUID? { id(outlineView.item(atRow: outlineView.selectedRow)) }

    private func reload(selecting selected: UUID?) {
        let closed = Set(list.items.filter { $0.kind == .group && rows[$0.id] != nil && !($0.children ?? []).isEmpty
            && outlineView.numberOfChildren(ofItem: row($0.id)) > 0 && !outlineView.isItemExpanded(row($0.id)) }.map(\.id))
        outlineView.reloadData()
        for item in list.items where item.kind == .group && !closed.contains(item.id) { outlineView.expandItem(row(item.id)) }
        if let selected {
            if let parent = list.place(of: selected)?.parent { outlineView.expandItem(row(parent)) }
            let index = outlineView.row(forItem: row(selected))
            if index >= 0 {
                outlineView.selectRowIndexes([index], byExtendingSelection: false)
                outlineView.scrollRowToVisible(index)
            }
        }
        showSelected()
    }

    private func showSelected() {
        let item = selectedID.flatMap(list.item)
        let isFolder = item?.kind == .path
        pathOwner = isFolder ? item?.id : nil
        pathField.stringValue = isFolder ? ((item?.path ?? "") as NSString).abbreviatingWithTildeInPath : ""
        pathField.isEnabled = isFolder
        chooseButton.isEnabled = isFolder
        renameButton.isEnabled = item != nil
        deleteButton.isEnabled = item != nil
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: item?.path ?? "/", isDirectory: &isDirectory) && isDirectory.boolValue
        // A space keeps the line's room, so nothing jumps.
        note.stringValue = isFolder && !exists ? NSLocalizedString("This folder is not there now.", comment: "Configure favorites: the path leads nowhere, or its disk is not connected") : " "
    }

    // MARK: - Actions

    @objc private func addFolder(_ sender: Any?) {
        chooseFolders(startingAt: folder, several: true) { [weak self] in self?.add($0) }
    }

    @objc private func chooseFolder(_ sender: Any?) {
        guard let owner = pathOwner, let path = list.item(owner)?.path else { return }
        chooseFolders(startingAt: URL(fileURLWithPath: path), several: false) { [weak self] urls in
            guard let self, let url = urls.first else { return }
            self.list.setPath(url.path, of: owner)
            self.reload(selecting: owner)
        }
    }

    private func chooseFolders(startingAt start: URL?, several: Bool, _ then: @escaping ([URL]) -> Void) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = several
        panel.directoryURL = start
        panel.beginSheetModal(for: window) { response in
            if response == .OK { then(panel.urls) }
        }
    }

    /// Folders that are favorites already are not added again.
    private func add(_ urls: [URL]) {
        var selected = selectedID
        for url in urls {
            if let known = list.item(for: url) {
                selected = known.id
                continue
            }
            let place = list.placeForNew(submenu: false, selected: selected)
            let path = url.standardizedFileURL.path
            let new = Favorite(name: FileManager.default.displayName(atPath: path), path: path, symbol: "folder")
            list.insert(new, in: place.parent, at: place.index)
            selected = new.id
        }
        reload(selecting: selected)
    }

    @objc private func addSubmenu(_ sender: Any?) {
        let place = list.placeForNew(submenu: true, selected: selectedID)
        let new = Favorite(kind: .group, name: NSLocalizedString("Submenu", comment: "Name of a new submenu in the favorites"), symbol: "list.bullet.indent", children: [])
        list.insert(new, in: nil, at: place.index)
        reload(selecting: new.id)
        renameSelected(nil)
    }

    @objc private func renameSelected(_ sender: Any?) {
        guard outlineView.selectedRow >= 0 else { return }
        outlineView.editColumn(0, row: outlineView.selectedRow, with: nil, select: true)
    }

    @objc private func deleteSelected(_ sender: Any?) {
        guard let selected = selectedID else { return NSSound.beep() }
        let index = outlineView.selectedRow
        list.remove(selected)
        reload(selecting: nil)
        // The one that moved up is next, so several go one after another.
        let next = min(index, outlineView.numberOfRows - 1)
        if next >= 0 { outlineView.selectRowIndexes([next], byExtendingSelection: false) }
        showSelected()
    }

    @objc private func cancel(_ sender: Any?) { dismiss() }

    @objc private func done(_ sender: Any?) {
        // Takes what is still being typed.
        window?.makeFirstResponder(nil)
        onSave?(list)
        dismiss()
    }

    private func dismiss() {
        if let window { parentWindow?.endSheet(window) }
        window?.orderOut(nil)
        onDismiss?()
    }

    // MARK: - Tests

    #if DEBUG
    /// Runs what the buttons do; answers with the list as shown.
    public func testRun(_ command: String, _ value: String) -> String {
        func find(_ title: String) -> UUID? {
            (list.items + list.items.flatMap { $0.children ?? [] }).first { $0.localizedName == title }?.id
        }
        switch command {
        case "select": reload(selecting: find(value))
        case "add": add([URL(fileURLWithPath: value)])
        case "submenu": addSubmenu(nil)
        case "title":
            renameSelected(nil)
            (window?.firstResponder as? NSTextView)?.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
            window?.makeFirstResponder(outlineView)
        case "path":
            window?.makeFirstResponder(pathField)
            pathField.currentEditor()?.selectAll(nil)
            (window?.firstResponder as? NSTextView)?.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
            window?.makeFirstResponder(outlineView)
        case "into": if let id = selectedID, let parent = find(value) { move(id, to: parent, at: 0) }
        case "delete": outlineView.onDelete?()
        case "done": done(nil)
        case "cancel": cancel(nil)
        default: break
        }
        let shown = (0..<outlineView.numberOfRows).compactMap { index -> String? in
            guard let field = (outlineView.view(atColumn: 0, row: index, makeIfNecessary: true) as? NSTableCellView)?.textField else { return nil }
            return String(repeating: "> ", count: outlineView.level(forRow: index)) + field.stringValue
        }
        return "\(window?.isVisible == true ? "open" : "closed") [\(shown.joined(separator: ", "))] path=\(pathField.stringValue) note=\(note.stringValue)"
    }
    #endif

    private func move(_ id: UUID, to parent: UUID?, at index: Int) {
        list.move(id, to: parent, at: index)
        reload(selecting: id)
    }
}

// MARK: - Outline

extension FavoritesEditorWindowController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let dragType = NSPasteboard.PasteboardType("dev.gubu.favorite.edited")

    private func children(of item: Any?) -> [Favorite] {
        guard let id = id(item) else { return list.items }
        return list.item(id)?.children ?? []
    }

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(of: item).count }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { row(children(of: item)[index].id) }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        id(item).flatMap(list.item)?.kind == .group
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let favorite = id(item).flatMap(list.item) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("favorite")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let image = NSImageView()
            let field = NSTextField(labelWithString: "")
            field.isEditable = true
            field.lineBreakMode = .byTruncatingTail
            field.delegate = self
            for view in [image, field] {
                view.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(view)
            }
            cell.imageView = image
            cell.textField = field
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 18),
                field.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }()
        cell.textField?.stringValue = favorite.localizedName
        cell.toolTip = favorite.path.map { ($0 as NSString).abbreviatingWithTildeInPath }
        cell.imageView?.image = NSImage(systemSymbolName: favorite.symbol ?? "folder", accessibilityDescription: nil)
        cell.imageView?.contentTintColor = .gubuAccent
        return cell
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) { showSelected() }

    public func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let id = id(item) else { return nil }
        let writer = NSPasteboardItem()
        writer.setString(id.uuidString, forType: Self.dragType)
        return writer
    }

    private func dragged(_ info: NSDraggingInfo) -> UUID? {
        guard info.draggingSource as? NSOutlineView === outlineView else { return nil }
        return info.draggingPasteboard.string(forType: Self.dragType).flatMap(UUID.init)
    }

    public func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let moving = dragged(info) else { return [] }
        var parent = id(item)
        // On a folder: after it. A submenu goes only between those at the top.
        if let target = parent, target == moving || !list.canMove(moving, to: target), var place = list.place(of: target) {
            if !list.canMove(moving, to: place.parent), let outer = place.parent.flatMap(list.place(of:)) { place = outer }
            parent = place.parent
            outlineView.setDropItem(parent.map(row), dropChildIndex: place.index + 1)
        } else if parent == nil, index < 0 {
            outlineView.setDropItem(nil, dropChildIndex: list.items.count)
        }
        return .move
    }

    public func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let moving = dragged(info) else { return false }
        move(moving, to: id(item), at: index < 0 ? children(of: item).count : index)
        return true
    }
}

// MARK: - Typing

extension FavoritesEditorWindowController: NSTextFieldDelegate {
    public func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === pathField {
            guard let owner = pathOwner, let item = list.item(owner),
                  field.stringValue != ((item.path ?? "") as NSString).abbreviatingWithTildeInPath else { return }
            if !list.setPath(field.stringValue, of: owner) { NSSound.beep() }
            showSelected()
            return
        }
        let index = outlineView.row(for: field)
        guard index >= 0, let id = id(outlineView.item(atRow: index)) else { return }
        list.setTitle(field.stringValue, of: id)
        field.stringValue = list.item(id)?.localizedName ?? ""
    }

    /// Return and Escape belong to the field being typed in, not to Done
    /// and Cancel.
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            window?.makeFirstResponder(outlineView)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            control.abortEditing()
            window?.makeFirstResponder(outlineView)
            let index = outlineView.row(for: control)
            if index >= 0, let id = id(outlineView.item(atRow: index)) {
                control.stringValue = list.item(id)?.localizedName ?? ""
            }
            showSelected()
            return true
        default:
            return false
        }
    }
}

/// ⌫ and ⌦ take the selected favorite out.
private final class FavoritesOutlineView: NSOutlineView {
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            onDelete?()
        } else {
            super.keyDown(with: event)
        }
    }
}
