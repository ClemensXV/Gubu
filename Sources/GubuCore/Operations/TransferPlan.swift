import Foundation

/// One source item paired with the destination it will be written to.
public struct PlannedTransfer: Sendable {
    public let source: URL
    public let target: URL
    public let isDirectory: Bool
    public let isSymbolicLink: Bool
    /// Size in bytes; zero for directories that could not be read.
    public let size: Int64
    /// True when a file with this name already existed when the plan was made.
    public let hadConflict: Bool

    public init(
        source: URL,
        target: URL,
        isDirectory: Bool,
        isSymbolicLink: Bool,
        size: Int64,
        hadConflict: Bool
    ) {
        self.source = source
        self.target = target
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
        self.size = size
        self.hadConflict = hadConflict
    }
}

/// A resolved batch: every item already knows its final target name.
///
/// Planning happens before any byte is written so the UI can show an accurate
/// total, ask about conflicts and prepare a single "apply to all" answer.
public struct TransferPlan: Sendable {
    public var entries: [PlannedTransfer] = []
    public var skipped: [URL] = []
    public var conflicts: [URL] = []
    public var totalBytes: Int64 = 0
    /// Source folders whose contents were merged item by item. After a move
    /// they are removed once empty.
    public var mergedFolders: [URL] = []
    /// Targets already given to an entry of this plan (lowercased paths), so
    /// two sources with the same name never land on one target.
    var claimedTargets: Set<String> = []

    public init() {}

    public var itemCount: Int { entries.count }
}

/// Builds a `TransferPlan`, applying the conflict policy for the whole batch
/// or per item when the user answered conflicts individually.
public struct TransferPlanner: Sendable {
    public init() {}

    public func plan(
        sources: [URL],
        to destination: URL,
        kind: TransferKind,
        policy: TransferConflictPolicy,
        policies: [URL: TransferConflictPolicy] = [:],
        mergeFiles: MergeFilePolicy = .keepNewer,
        mergeFileChoices: [URL: MergeFilePolicy] = [:]
    ) -> TransferPlan {
        var plan = TransferPlan()
        // Answers given for single files of a merge, by source path.
        let choices = Dictionary(mergeFileChoices.map { ($0.key.standardizedFileURL.path, $0.value) }, uniquingKeysWith: { a, _ in a })
        for source in sources {
            add(source, to: destination, policy: policies[source] ?? policy, mergeFiles: mergeFiles, choices: choices, into: &plan, topLevel: true)
        }
        return plan
    }

    private func add(
        _ source: URL,
        to destination: URL,
        policy effective: TransferConflictPolicy,
        mergeFiles: MergeFilePolicy,
        choices: [String: MergeFilePolicy],
        into plan: inout TransferPlan,
        topLevel: Bool
    ) {
        let manager = FileManager.default
        var target = destination.appendingPathComponent(source.lastPathComponent)
        let exists = manager.fileExists(atPath: target.path)

        if exists {
            if topLevel { plan.conflicts.append(source) }
            var policy = effective
            if policy == .merge {
                if FileTransfer.canMerge(source, into: destination) {
                    // Both are folders: go inside and treat every child on its own.
                    plan.mergedFolders.append(source)
                    let children = (try? manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? []
                    for child in children where child.lastPathComponent != ".DS_Store" {
                        add(child, to: target, policy: .merge, mergeFiles: mergeFiles, choices: choices, into: &plan, topLevel: false)
                    }
                    return
                }
                // A file on one side: the merge's file rule decides.
                switch choices[source.standardizedFileURL.path] ?? mergeFiles {
                case .replace: policy = .replace
                case .keepBoth: policy = .keepBoth
                case .skip: policy = .skip
                case .keepNewer: policy = Self.isNewer(source, than: target) ? .replace : .skip
                }
            }
            switch policy {
            case .skip:
                plan.skipped.append(source)
                return
            case .keepBoth:
                target = FileTransfer.uniqueDestination(for: target, isFolder: NumberedName.isFolder(source), taken: plan.claimedTargets)
            case .replace, .merge:
                break
            }
        }
        // Another item of this batch already goes there (same name from a
        // different folder): this one gets its own name instead of writing
        // over the first.
        if plan.claimedTargets.contains(target.path.lowercased()) {
            target = FileTransfer.uniqueDestination(for: target, isFolder: NumberedName.isFolder(source), taken: plan.claimedTargets)
        }
        plan.claimedTargets.insert(target.path.lowercased())

        let isLink = (try? source.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
        var isDirectory: ObjCBool = false
        manager.fileExists(atPath: source.path, isDirectory: &isDirectory)
        let size = Self.byteSize(of: source, isSymbolicLink: isLink)

        plan.entries.append(
            PlannedTransfer(
                source: source,
                target: target,
                isDirectory: isDirectory.boolValue && !isLink,
                isSymbolicLink: isLink,
                size: size,
                // Only a target that is really there gets replaced; a fresh
                // "name copy" has nothing to move aside.
                hadConflict: manager.fileExists(atPath: target.path)
            )
        )
        plan.totalBytes += size
    }

    private static func isNewer(_ source: URL, than target: URL) -> Bool {
        let key: Set<URLResourceKey> = [.contentModificationDateKey]
        let a = (try? source.resourceValues(forKeys: key))?.contentModificationDate ?? .distantPast
        let b = (try? target.resourceValues(forKeys: key))?.contentModificationDate ?? .distantPast
        return a > b
    }

    private static func byteSize(of url: URL, isSymbolicLink: Bool) -> Int64 {
        guard !isSymbolicLink else { return 0 }
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }

        if !isDirectory.boolValue {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            return Int64(values?.fileSize ?? 0)
        }

        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let enumerator = manager.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        for case let child as URL in enumerator {
            guard let values = try? child.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
