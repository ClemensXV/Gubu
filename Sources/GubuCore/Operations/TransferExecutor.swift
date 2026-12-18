import Foundation

/// Executes a `TransferPlan`: copies data, reports progress and honours
/// cancellation.
///
/// Correctness rules:
/// - every destination is written under a hidden temporary name in the target
///   folder and renamed into place only when complete, so a cancelled or
///   failed transfer never leaves a partial file (or a partial tree) visible;
/// - a replaced item is moved aside first and restored if the swap fails, so
///   "replace" cannot lose both versions;
/// - a move stays a single `rename(2)` when source and destination share a
///   volume and falls back to copy-then-delete across volumes;
/// - metadata (permissions, times, ACLs, extended attributes) is copied with
///   `copyfile(3)`, not just the bytes.
public struct TransferExecutor: Sendable {
    public enum MoveStrategy: Sendable {
        /// `rename(2)`, falling back to copy-and-delete on `EXDEV`.
        case automatic
        /// Always copy then delete; used to exercise the cross-volume path.
        case copyAndDelete
    }

    private let moveStrategy: MoveStrategy
    private let chunkSize = 1 << 20

    public init(moveStrategy: MoveStrategy = .automatic) {
        self.moveStrategy = moveStrategy
    }

    public func execute(
        _ plan: TransferPlan,
        kind: TransferKind,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }
    ) -> TransferOutcome {
        let session = Session(plan: plan, isCancelled: isCancelled, onProgress: progress)
        session.report(force: true)

        for entry in plan.entries {
            if isCancelled() {
                session.outcome.cancelled = true
                break
            }
            session.currentName = entry.source.lastPathComponent
            do {
                try perform(entry, kind: kind, session: session)
                session.outcome.transferred.append(entry.target)
                session.outcome.pairs.append((entry.source, entry.target))
            } catch TransferError.cancelled {
                session.outcome.cancelled = true
                break
            } catch {
                session.outcome.failures.append((entry.source, error.localizedDescription))
            }
            session.itemsCompleted += 1
            session.report(force: true)
        }

        // After a merging move, the source folders are empty shells: remove
        // them, deepest first. Anything left inside (skipped files) keeps
        // its folder.
        if kind == .move, !session.outcome.cancelled {
            for folder in plan.mergedFolders.sorted(by: { $0.path.count > $1.path.count }) {
                let manager = FileManager.default
                let left = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
                if left.allSatisfy({ $0 == ".DS_Store" }) {
                    try? manager.removeItem(at: folder)
                }
            }
        }
        session.outcome.skipped = plan.skipped
        session.outcome.cancelled = session.outcome.cancelled || isCancelled()
        session.report(force: true, finished: true)
        return session.outcome
    }

    // MARK: - One entry

    private func perform(_ entry: PlannedTransfer, kind: TransferKind, session: Session) throws {
        // The item itself, not what a link points to: a link to nowhere is
        // still there to be copied or moved.
        guard Self.itemExists(entry.source) else {
            throw TransferError.sourceMissing(entry.source)
        }

        switch kind {
        case .copy:
            try stageCopy(of: entry, session: session)
        case .move:
            try move(entry, session: session)
        }
    }

    private func move(_ entry: PlannedTransfer, session: Session) throws {
        if moveStrategy == .automatic, try renameIntoPlace(entry, session: session) {
            return
        }
        try stageCopy(of: entry, session: session)
        try FileManager.default.removeItem(at: entry.source)
    }

    /// Fast path: one atomic `rename(2)`. Returns false only when the volumes
    /// differ (or the filesystem cannot rename), which means copy-and-delete.
    private func renameIntoPlace(_ entry: PlannedTransfer, session: Session) throws -> Bool {
        let manager = FileManager.default

        if !entry.hadConflict {
            // Nothing was there when the plan was made, so nothing may be
            // replaced now: plain rename(2) would write over a file silently.
            let code = Self.renameExclusive(entry.source.path, entry.target.path)
            if code == 0 {
                return true
            }
            if code == EEXIST {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: entry.target.path])
            }
            if code == EXDEV || code == ENOTSUP || code == EPERM {
                return false
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }

        let backup = stagingURL(for: entry.target)
        try manager.moveItem(at: entry.target, to: backup)
        guard rename(entry.source.path, entry.target.path) == 0 else {
            let code = errno
            // Put the replaced item back. If that fails it stays under its
            // hidden name: never delete it, it is the only copy.
            try? manager.moveItem(at: backup, to: entry.target)
            if code == EXDEV || code == ENOTSUP || code == EPERM {
                return false
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        retire(backup, replacing: entry.target, session: session)
        return true
    }

    /// `rename(2)` that fails with `EEXIST` instead of replacing the target.
    /// Returns 0 or the error number.
    private static func renameExclusive(_ source: String, _ target: String) -> Int32 {
        if renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 { return 0 }
        let code = errno
        // A filesystem without exclusive rename: check, then rename plainly.
        guard code == ENOTSUP else { return code }
        var info = stat()
        if lstat(target, &info) == 0 { return EEXIST }
        return rename(source, target) == 0 ? 0 : errno
    }

    private func stageCopy(of entry: PlannedTransfer, session: Session) throws {
        let manager = FileManager.default
        let staged = stagingURL(for: entry.target)
        try? manager.removeItem(at: staged)
        session.filesInEntry = 0

        do {
            try copyTree(entry.source, staged, session: session)
            try commit(staged, to: entry.target, replacing: entry.hadConflict, session: session)
        } catch TransferError.cancelled {
            // A folder cut short keeps its finished files, so the user can
            // choose to keep them. A single file has nothing finished.
            var isFolder: ObjCBool = false
            if session.filesInEntry > 0,
               manager.fileExists(atPath: staged.path, isDirectory: &isFolder), isFolder.boolValue {
                session.outcome.partial = PartialTransfer(
                    source: entry.source,
                    staged: staged,
                    target: entry.target,
                    filesCopied: session.filesInEntry,
                    filesTotal: Self.fileCount(in: entry.source)
                )
            } else {
                try? manager.removeItem(at: staged)
            }
            throw TransferError.cancelled
        } catch {
            try? manager.removeItem(at: staged)
            throw error
        }
    }

    /// Moves a finished temporary item into its final name, keeping the old
    /// item until the new one is in place.
    private func commit(_ staged: URL, to target: URL, replacing: Bool, session: Session) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: target.path) {
            try manager.moveItem(at: staged, to: target)
            return
        }
        // Something appeared there after the plan was made: the user never
        // agreed to replace it.
        guard replacing else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
        }

        let backup = stagingURL(for: target)
        try manager.moveItem(at: target, to: backup)
        do {
            try manager.moveItem(at: staged, to: target)
            retire(backup, replacing: target, session: session)
        } catch {
            try? manager.moveItem(at: backup, to: target)
            throw error
        }
    }

    /// A replaced item goes to the Trash, not away for good, so undo can bring
    /// it back. Where a volume has no Trash it is deleted, as before.
    /// Set to false (self-tests) to delete replaced items instead.
    nonisolated(unsafe) public static var trashesReplacedItems = true

    private func retire(_ backup: URL, replacing target: URL, session: Session) {
        let manager = FileManager.default
        guard Self.trashesReplacedItems else {
            try? manager.removeItem(at: backup)
            return
        }
        // Give it its real name back first, so the Trash shows "report.pdf"
        // and not the hidden temporary name.
        let holder = target.deletingLastPathComponent()
            .appendingPathComponent(".gubu-replaced-\(UUID().uuidString.prefix(8))")
        let named = holder.appendingPathComponent(target.lastPathComponent)
        var item = backup
        if (try? manager.createDirectory(at: holder, withIntermediateDirectories: false)) != nil,
           (try? manager.moveItem(at: backup, to: named)) != nil {
            item = named
        }
        var trashed: NSURL?
        if (try? manager.trashItem(at: item, resultingItemURL: &trashed)) != nil,
           let trashed = trashed as URL? {
            session.outcome.replaced.append((target, trashed))
        } else {
            try? manager.removeItem(at: item)
        }
        try? manager.removeItem(at: holder)
    }

    // MARK: - Tree copy

    private func copyTree(_ source: URL, _ destination: URL, session: Session) throws {
        if session.isCancelled() { throw TransferError.cancelled }

        // The copy is written into a fresh place, so a name that is taken
        // there belongs to a sibling: "Report.txt" beside "report.txt" on a
        // volume that tells the two apart, copied to one that does not.
        // Writing on would put one file over the other without a word.
        if Self.itemExists(destination) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
        }

        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]
        let values = try source.resourceValues(forKeys: keys)

        if values.isSymbolicLink == true {
            let linkTarget = try manager.destinationOfSymbolicLink(atPath: source.path)
            try manager.createSymbolicLink(atPath: destination.path, withDestinationPath: linkTarget)
            return
        }

        if values.isDirectory == true {
            try manager.createDirectory(at: destination, withIntermediateDirectories: true)
            let children = try manager.contentsOfDirectory(
                at: source,
                includingPropertiesForKeys: Array(keys),
                options: []
            )
            for child in children {
                try copyTree(
                    child,
                    destination.appendingPathComponent(child.lastPathComponent),
                    session: session
                )
            }
            Self.copyMetadata(from: source, to: destination)
            return
        }

        if values.isRegularFile == true {
            do {
                try copyFile(source, destination, session: session)
            } catch {
                // Never leave a half-written file inside a kept folder.
                try? manager.removeItem(at: destination)
                throw error
            }
            Self.copyMetadata(from: source, to: destination)
            session.filesInEntry += 1
        } else {
            // FIFOs, sockets and devices: let copyfile decide what is possible.
            guard copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private func copyFile(_ source: URL, _ destination: URL, session: Session) throws {
        let manager = FileManager.default
        manager.createFile(atPath: destination.path, contents: nil)

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        while true {
            if session.isCancelled() { throw TransferError.cancelled }
            let data = try input.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            try output.write(contentsOf: data)
            session.addBytes(Int64(data.count))
            session.report()
        }
    }

    /// Copies permissions, timestamps, ACLs and extended attributes.
    private static func copyMetadata(from source: URL, to destination: URL) {
        _ = copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_METADATA))
    }

    // MARK: - Helpers

    /// Whether there is an item at `url`; a link counts as itself, wherever
    /// it points.
    static func itemExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Files (not folders) inside a folder, at any depth.
    static func fileCount(in folder: URL) -> Int {
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
        var count = 0
        while let url = enumerator?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true { count += 1 }
        }
        return count
    }

    /// Hidden sibling name used while an item is being written.
    private func stagingURL(for target: URL) -> URL {
        let directory = target.deletingLastPathComponent()
        return directory.appendingPathComponent(
            ".\(target.lastPathComponent).gubu-\(UUID().uuidString.prefix(8)).tmp"
        )
    }

    // MARK: - Session

    /// Mutable state for one `execute` call. The executor is synchronous and
    /// single-threaded, so no locking is needed here.
    private final class Session {
        let plan: TransferPlan
        let isCancelled: @Sendable () -> Bool
        let onProgress: @Sendable (TransferProgress) -> Void

        var outcome = TransferOutcome()
        var itemsCompleted = 0
        var bytesCompleted: Int64 = 0
        var currentName = ""
        /// Files finished inside the entry being copied right now.
        var filesInEntry = 0
        private var lastReport = Date.distantPast
        private var lastReportedBytes: Int64 = 0

        init(
            plan: TransferPlan,
            isCancelled: @escaping @Sendable () -> Bool,
            onProgress: @escaping @Sendable (TransferProgress) -> Void
        ) {
            self.plan = plan
            self.isCancelled = isCancelled
            self.onProgress = onProgress
            outcome.totalBytes = plan.totalBytes
        }

        func addBytes(_ count: Int64) {
            bytesCompleted += count
            outcome.copiedBytes = bytesCompleted
        }

        func report(force: Bool = false, finished: Bool = false) {
            let now = Date()
            if !force {
                let movedBytes = bytesCompleted - lastReportedBytes
                let due = movedBytes >= 4 << 20 || now.timeIntervalSince(lastReport) >= 0.05
                if !due { return }
            }
            lastReport = now
            lastReportedBytes = bytesCompleted
            onProgress(
                TransferProgress(
                    itemsCompleted: itemsCompleted,
                    itemCount: plan.itemCount,
                    bytesCompleted: bytesCompleted,
                    totalBytes: plan.totalBytes,
                    currentName: currentName,
                    finished: finished
                )
            )
        }
    }
}
