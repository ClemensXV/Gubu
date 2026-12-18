import AppKit
import GubuCore
import UniformTypeIdentifiers

// Dragging items out of a pane and dropping files into one: the list, the
// icon view, a folder row, and file promises from archives and other apps.
// Which action a drop takes is decided by DropRules in the core.

extension NSPasteboard.PasteboardType {
    /// An item dragged out of a server pane; only Gubu's panes take it.
    static let gubuRemoteItem = NSPasteboard.PasteboardType("dev.gubu.remote-item")
}

// MARK: - Between a server and this Mac

/// The server pane a drag started in, for the pane it is dropped on.
@MainActor
enum RemoteDrag {
    static weak var source: BrowserPaneViewController?
}

extension BrowserPaneViewController {
    /// A server item for the drag: its address, understood by Gubu's panes.
    fileprivate func remoteDragItem(for item: FileItem) -> NSPasteboardWriting {
        RemoteDrag.source = self
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(item.url.absoluteString, forType: .gubuRemoteItem)
        return pasteboardItem
    }

    /// The server items a drag carries, with the pane they come from.
    fileprivate func draggedRemoteItems(_ info: NSDraggingInfo) -> (pane: BrowserPaneViewController, items: [FileItem])? {
        guard let source = RemoteDrag.source, source.model.isRemote else { return nil }
        let addresses = Set((info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .gubuRemoteItem) })
        guard !addresses.isEmpty else { return nil }
        let items = source.model.displayItems.filter { addresses.contains($0.url.absoluteString) }
        return items.isEmpty ? nil : (source, items)
    }

    /// ⌘ moves; without it, items are copied between a server and this Mac.
    private var remoteDropIsMove: Bool { NSEvent.modifierFlags.contains(.command) }

    /// Feedback for a drop that crosses between a server and this Mac, or
    /// nil when the drop is an ordinary local one.
    fileprivate func remoteDropOperation(_ info: NSDraggingInfo) -> NSDragOperation? {
        if let dragged = draggedRemoteItems(info) {
            // Server to this Mac; server to server is not supported.
            guard !model.isRemote, !model.isArchive, !model.isSearchResults, dragged.pane !== self else { return [] }
            return remoteDropIsMove ? .move : .copy
        }
        if model.isRemote {
            return draggedURLs(info).isEmpty ? [] : (remoteDropIsMove ? .move : .copy)
        }
        return nil
    }

    /// Performs a drop that crosses between a server and this Mac; false
    /// when the drop is an ordinary local one.
    fileprivate func acceptRemoteDrop(_ info: NSDraggingInfo, folder: URL?) -> Bool? {
        let move = remoteDropIsMove
        if let dragged = draggedRemoteItems(info) {
            guard !model.isRemote, !model.isArchive, !model.isSearchResults, dragged.pane !== self else { return false }
            dragged.pane.download(dragged.items, to: folder ?? model.directory, move: move) { [weak self] in
                self?.model.reload()
            }
            return true
        }
        if model.isRemote {
            let urls = draggedURLs(info)
            guard !urls.isEmpty else { return false }
            uploadSelection(urls, to: folder ?? model.directory, move: move)
            return true
        }
        return nil
    }

    /// A folder row of a server pane under the mouse.
    fileprivate func remoteFolder(atRow row: Int) -> URL? {
        let rows = self.rows
        guard model.isRemote, row >= 0, row < rows.count, case .item(let item) = rows[row], item.isDirectory else { return nil }
        return item.url
    }
}

// MARK: - List

extension BrowserPaneViewController {
    /// While files are dragged from a list, the tab bars widen their +
    /// button into a target for "open as a new tab".
    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        // A press on the selected item's name that turned into a drag must
        // not open the name for renaming in the middle of the drag.
        self.tableView.noteDragBegan()
        NotificationCenter.default.post(name: .gubuFileDragChanged, object: nil, userInfo: ["active": true])
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        NotificationCenter.default.post(name: .gubuFileDragChanged, object: nil, userInfo: ["active": false])
    }

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let rows = self.rows
        guard row < rows.count, case .item(let item) = rows[row] else { return nil }
        if model.isArchive { return archivePromise(for: item) }
        if model.isRemote { return remoteDragItem(for: item) }
        return item.url as NSURL
    }

    public func tableView(
        _ tableView: NSTableView,
        validateDrop info: NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        if let operation = remoteDropOperation(info) {
            let point = tableView.convert(info.draggingLocation, from: nil)
            let row = tableView.row(at: point)
            if !operation.isEmpty, remoteFolder(atRow: row) != nil {
                tableView.setDropRow(row, dropOperation: .on)
            } else {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return operation
        }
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
        if model.isRemote || draggedRemoteItems(info) != nil {
            let folder = model.isRemote ? remoteFolder(atRow: row) : folderTarget(at: info)?.1
            return acceptRemoteDrop(info, folder: folder) ?? false
        }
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
    /// `modifiers` are the keys held, read from the event by default.
    private func dropAction(for urls: [URL], destination: URL, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> DropAction {
        let flags = modifiers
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
        item.isBrowsableDirectory && DropRules.canDrop(dragged, intoFolder: item.url)
    }

    fileprivate func dragOperation(for info: NSDraggingInfo, destination: URL) -> NSDragOperation {
        let urls = draggedURLs(info)
        // Items dragged out of an archive arrive as promises: always a copy.
        if urls.isEmpty { return Self.hasPromises(info) ? .copy : [] }
        return dragOperation(for: urls, destination: destination, modifiers: NSEvent.modifierFlags)
    }

    fileprivate func dragOperation(for urls: [URL], destination: URL, modifiers: NSEvent.ModifierFlags) -> NSDragOperation {
        // Dropping items back into the folder they come from does nothing,
        // unless they are copied or aliased.
        let action = dropAction(for: urls, destination: destination, modifiers: modifiers)
        if action == .move, DropRules.allAlreadyIn(urls, destination) {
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

    fileprivate func performDrop(_ urls: [URL], destination: URL, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        switch dropAction(for: urls, destination: destination, modifiers: modifiers) {
        case .copy:
            transfer(sources: urls, to: destination, kind: .copy)
        case .move:
            let sources = DropRules.notAlreadyIn(urls, destination)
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
}

// MARK: - A folder in the sidebar

extension BrowserPaneViewController {
    /// Drag feedback for files dragged onto a folder outside the panes (a
    /// sidebar row). `modifiers` are the keys held during the drag.
    public func dropOperation(for urls: [URL], into destination: URL, modifiers: NSEvent.ModifierFlags) -> NSDragOperation {
        guard acceptsFileDrops, !urls.isEmpty, destination.isFileURL,
              DropRules.canDrop(urls, intoFolder: destination) else { return [] }
        if Self.isUserTrash(destination) {
            // Into the Trash nothing is copied: it is Move to Trash.
            return DropRules.allAlreadyIn(urls, destination) ? [] : .move
        }
        return dragOperation(for: urls, destination: destination, modifiers: modifiers)
    }

    /// Copies or moves files dropped on a folder outside the panes, by the
    /// same rules and with the same questions, progress and undo as a drop
    /// into a pane; the Trash takes them as Move to Trash does. Progress
    /// shows in this pane.
    @discardableResult
    public func drop(_ urls: [URL], into destination: URL, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard !dropOperation(for: urls, into: destination, modifiers: modifiers).isEmpty else { return false }
        if Self.isUserTrash(destination) {
            trashDropped(DropRules.notAlreadyIn(urls, destination))
        } else {
            performDrop(urls, destination: destination, modifiers: modifiers)
        }
        return true
    }

    /// The Trash of the startup disk, which the sidebar can show.
    static func isUserTrash(_ url: URL) -> Bool {
        guard let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return false }
        return trash.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// Moves dropped files to the Trash after the usual question, so the
    /// drop can be undone like Move to Trash.
    private func trashDropped(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Reading the items touches the disk: not on the main thread.
        Task { [weak self] in
            let items = await Task.detached { urls.compactMap { LocalFileProvider().item(at: $0) } }.value
            guard let self, !items.isEmpty else { return }
            let dialogs = PaneDialogs(
                presentMessage: { [weak self] title, message in self?.presentMessage(title: title, message: message) },
                presentError: { [weak self] error in
                    self?.presentMessage(title: NSLocalizedString("The operation failed", comment: "Alert title"), message: error.localizedDescription)
                }
            )
            let operation = TrashOperation(items: items, questions: dialogs)
            guard operation.prepare() else { return }
            operation.onRecord = { [weak self] in self?.onOperation?($0) }
            await operation.run()
            self.model.reload()
        }
    }
}

// MARK: - Icon view

extension BrowserPaneViewController {
    public func collectionView(
        _ collectionView: NSCollectionView,
        pasteboardWriterForItemAt indexPath: IndexPath
    ) -> NSPasteboardWriting? {
        guard indexPath.section < iconSections.count,
              indexPath.item < iconSections[indexPath.section].items.count else { return nil }
        let item = iconSections[indexPath.section].items[indexPath.item]
        if model.isArchive { return archivePromise(for: item) }
        if model.isRemote { return remoteDragItem(for: item) }
        return item.url as NSURL
    }

    public func collectionView(
        _ collectionView: NSCollectionView,
        validateDrop draggingInfo: NSDraggingInfo,
        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        if let operation = remoteDropOperation(draggingInfo) {
            proposedDropOperation.pointee = .before
            return operation
        }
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
        if let accepted = acceptRemoteDrop(draggingInfo, folder: nil) { return accepted }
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

// MARK: - Promised files from archives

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
