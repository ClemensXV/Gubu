import AppKit
import GubuCore
import UniformTypeIdentifiers

// Dragging items out of a pane and dropping files into one: the list, the
// icon view, a folder row, and file promises from archives and other apps.
// Which action a drop takes is decided by DropRules in the core.

// MARK: - List

extension BrowserPaneViewController {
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
        item.isBrowsableDirectory && DropRules.canDrop(dragged, intoFolder: item.url)
    }

    fileprivate func dragOperation(for info: NSDraggingInfo, destination: URL) -> NSDragOperation {
        let urls = draggedURLs(info)
        // Items dragged out of an archive arrive as promises: always a copy.
        if urls.isEmpty { return Self.hasPromises(info) ? .copy : [] }
        // Dropping items back into the folder they come from does nothing,
        // unless they are copied or aliased.
        let action = dropAction(for: urls, destination: destination)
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

    fileprivate func performDrop(_ urls: [URL], destination: URL) {
        switch dropAction(for: urls, destination: destination) {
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
