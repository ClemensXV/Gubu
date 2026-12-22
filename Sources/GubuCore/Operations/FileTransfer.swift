import Foundation

/// Direction of a file transfer.
public enum TransferKind: Sendable {
    case copy
    case move
}

/// What to do when the destination already contains an item with the same name.
public enum TransferConflictPolicy: Sendable {
    case replace
    case skip
    case keepBoth
    /// Folders only: put the contents together, at every depth. Files found
    /// on both sides follow the batch's `MergeFilePolicy`.
    case merge
}

/// What a merge does with a file that exists in both folders.
/// The answer for one file found in both merged folders.
public struct MergeFileAnswer: Sendable, Equatable {
    public let policy: MergeFilePolicy
    /// Use the same answer for the remaining files without asking.
    public let applyToAll: Bool

    public init(_ policy: MergeFilePolicy, applyToAll: Bool = false) {
        self.policy = policy
        self.applyToAll = applyToAll
    }
}

public enum MergeFilePolicy: Sendable {
    /// The more recently modified one stays (Finder's merge).
    case keepNewer
    case replace
    case keepBoth
    case skip
}

/// Result of a batch transfer.
public struct TransferOutcome: Sendable {
    public var transferred: [URL] = []
    /// Source/target pairs for the items that were written, used by undo.
    public var pairs: [(source: URL, target: URL)] = []
    public var skipped: [URL] = []
    /// Items that were replaced, and where they went in the Trash.
    public var replaced: [(target: URL, trashed: URL)] = []
    public var failures: [(url: URL, reason: String)] = []
    /// True when the user cancelled: items already finished stay, nothing
    /// partial is left behind.
    public var cancelled = false
    public var copiedBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    /// A folder that was being copied when the user cancelled: the files
    /// finished so far, still under the hidden temporary name. The UI asks
    /// whether to keep it (`keepPartial`) or throw it away (`discardPartial`).
    public var partial: PartialTransfer?

    public init() {}

    /// True when a cancel left anything finished behind: whole items or
    /// finished files of a folder in progress.
    public var hasFinishedWork: Bool {
        !pairs.isEmpty || partial != nil
    }

    public var isEmpty: Bool {
        transferred.isEmpty && skipped.isEmpty && failures.isEmpty
    }
}

/// A folder copy cut short by a cancel. Only complete files are inside.
public struct PartialTransfer: Sendable {
    public var source: URL
    public var staged: URL
    public var target: URL
    public var filesCopied: Int
    public var filesTotal: Int
}

/// Performs copy and move batches with a single conflict policy.
///
/// Planning and execution live in `TransferPlanner` and `TransferExecutor`;
/// this type is the convenient async wrapper the UI calls.
public struct FileTransfer: Sendable {
    public init() {}

    public func transfer(
        _ sources: [URL],
        to destination: URL,
        kind: TransferKind,
        policy: TransferConflictPolicy,
        policies: [URL: TransferConflictPolicy] = [:],
        mergeFiles: MergeFilePolicy = .keepNewer,
        mergeFileChoices: [URL: MergeFilePolicy] = [:],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }
    ) async -> TransferOutcome {
        let plan = TransferPlanner().plan(
            sources: sources, to: destination, kind: kind,
            policy: policy, policies: policies, mergeFiles: mergeFiles,
            mergeFileChoices: mergeFileChoices
        )
        return await Task.detached(priority: .userInitiated) {
            TransferExecutor().execute(plan, kind: kind, isCancelled: isCancelled, progress: progress)
        }.value
    }

    public func plan(
        _ sources: [URL],
        to destination: URL,
        kind: TransferKind,
        policy: TransferConflictPolicy,
        policies: [URL: TransferConflictPolicy] = [:]
    ) -> TransferPlan {
        TransferPlanner().plan(
            sources: sources,
            to: destination,
            kind: kind,
            policy: policy,
            policies: policies
        )
    }

    /// Returns a non-existing `name copy`, `name copy 2`, … URL next to `url`.
    /// `taken` holds lowercased paths that count as existing too.
    /// `isFolder` is about the item that gets the name; without it, about
    /// the one that has the name now.
    public static func uniqueDestination(for url: URL, isFolder: Bool? = nil, taken: Set<String> = []) -> URL {
        func isFree(_ candidate: URL) -> Bool {
            !FileManager.default.fileExists(atPath: candidate.path) && !taken.contains(candidate.path.lowercased())
        }
        if isFree(url) {
            return url
        }
        let directory = url.deletingLastPathComponent()
        let isFolder = isFolder ?? NumberedName.isFolder(url)
        var index = 1
        while true {
            let suffix = index == 1 ? " copy" : " copy \(index)"
            let name = NumberedName.make(from: url.lastPathComponent, suffix: suffix, isFolder: isFolder)
            let candidate = directory.appendingPathComponent(name)
            if isFree(candidate) {
                return candidate
            }
            index += 1
        }
    }

    /// Puts a (cancelled) move back the way it was: every moved item returns
    /// to where it came from, its folders are made again if a merge removed
    /// them, and items it replaced come back out of the Trash. Returns the
    /// items that could not go back, with the reason.
    public static func undoMove(_ outcome: TransferOutcome) -> [(url: URL, reason: String)] {
        let manager = FileManager.default
        var failures: [(url: URL, reason: String)] = []
        for pair in outcome.pairs.reversed() {
            do {
                if manager.fileExists(atPath: pair.source.path) {
                    throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: pair.source.path])
                }
                try manager.createDirectory(at: pair.source.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: pair.target, to: pair.source)
            } catch {
                failures.append((pair.target, error.localizedDescription))
            }
        }
        for item in outcome.replaced.reversed() where !manager.fileExists(atPath: item.target.path) {
            do {
                try manager.moveItem(at: item.trashed, to: item.target)
            } catch {
                failures.append((item.target, error.localizedDescription))
            }
        }
        return failures
    }

    /// Takes back a (cancelled) copy: every copied item goes to the Trash
    /// (so it can still be fished out), and items the copy replaced come
    /// back out of the Trash. `remove` is the Trash by default; tests pass
    /// a plain delete. Returns the items that could not be taken back.
    public static func undoCopy(
        _ outcome: TransferOutcome,
        remove: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> [(url: URL, reason: String)] {
        let manager = FileManager.default
        var failures: [(url: URL, reason: String)] = []
        for pair in outcome.pairs.reversed() where manager.fileExists(atPath: pair.target.path) {
            do {
                try remove(pair.target)
            } catch {
                failures.append((pair.target, error.localizedDescription))
            }
        }
        for item in outcome.replaced.reversed() where !manager.fileExists(atPath: item.target.path) {
            do {
                try manager.moveItem(at: item.trashed, to: item.target)
            } catch {
                failures.append((item.target, error.localizedDescription))
            }
        }
        return failures
    }

    /// Keeps the finished part of a cancelled folder copy, visible under
    /// `name` (e.g. "Photos (incomplete)") next to the target, never over an
    /// existing item. Returns where it went.
    public static func keepPartial(_ partial: PartialTransfer, named name: String) throws -> URL {
        let wanted = partial.target.deletingLastPathComponent().appendingPathComponent(name)
        let destination = uniqueDestination(for: wanted, isFolder: true)
        try FileManager.default.moveItem(at: partial.staged, to: destination)
        return destination
    }

    /// Throws away the finished part of a cancelled folder copy. The source
    /// is untouched, so nothing is lost.
    public static func discardPartial(_ partial: PartialTransfer) {
        try? FileManager.default.removeItem(at: partial.staged)
    }

    /// Files that exist at the same place in both folders, at any depth:
    /// the ones a merge has to decide about.
    public static func mergeFileConflicts(source: URL, target: URL) -> [URL] {
        let manager = FileManager.default
        var result: [URL] = []
        let children = (try? manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? []
        for child in children where child.lastPathComponent != ".DS_Store" {
            let other = target.appendingPathComponent(child.lastPathComponent)
            var sourceIsDir: ObjCBool = false, targetIsDir: ObjCBool = false
            manager.fileExists(atPath: child.path, isDirectory: &sourceIsDir)
            guard manager.fileExists(atPath: other.path, isDirectory: &targetIsDir) else { continue }
            if sourceIsDir.boolValue, targetIsDir.boolValue {
                result += mergeFileConflicts(source: child, target: other)
            } else {
                result.append(child)
            }
        }
        return result
    }

    /// True when both are folders, so they can be merged.
    public static func canMerge(_ source: URL, into destination: URL) -> Bool {
        var a: ObjCBool = false, b: ObjCBool = false
        let target = destination.appendingPathComponent(source.lastPathComponent)
        return FileManager.default.fileExists(atPath: source.path, isDirectory: &a) && a.boolValue
            && FileManager.default.fileExists(atPath: target.path, isDirectory: &b) && b.boolValue
    }

    /// Returns the subset of `sources` whose name already exists in `destination`.
    public static func conflicts(for sources: [URL], in destination: URL) -> [URL] {
        sources.filter { source in
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent(source.lastPathComponent).path
            )
        }
    }
}
