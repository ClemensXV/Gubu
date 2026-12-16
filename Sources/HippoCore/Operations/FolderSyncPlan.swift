import Foundation

/// What one sync of two compared folders will do, worked out before anything
/// is touched so it can be shown and confirmed first.
public struct FolderSyncPlan: Sendable {
    public enum Mode: String, CaseIterable, Sendable {
        /// Copies new files and replaces older ones on the right; nothing is removed.
        case updateRight
        /// The same towards the left.
        case updateLeft
        /// Both directions: new files go across, the newer version wins.
        case bothWays
        /// Makes the right an exact copy of the left; extra files there go to the Trash.
        case mirrorRight
        /// Makes the left an exact copy of the right.
        case mirrorLeft

        public var title: String {
            switch self {
            case .updateRight: return NSLocalizedString("Update Right", comment: "Folder sync mode")
            case .updateLeft: return NSLocalizedString("Update Left", comment: "Folder sync mode")
            case .bothWays: return NSLocalizedString("Sync Both Ways", comment: "Folder sync mode")
            case .mirrorRight: return NSLocalizedString("Mirror to Right", comment: "Folder sync mode")
            case .mirrorLeft: return NSLocalizedString("Mirror to Left", comment: "Folder sync mode")
            }
        }

        public var explanation: String {
            switch self {
            case .updateRight:
                return NSLocalizedString("Copies new files to the right and replaces older versions there. Nothing is removed.", comment: "Folder sync mode explanation")
            case .updateLeft:
                return NSLocalizedString("Copies new files to the left and replaces older versions there. Nothing is removed.", comment: "Folder sync mode explanation")
            case .bothWays:
                return NSLocalizedString("Copies new files in both directions; where a file differs, the newer version wins. Nothing is removed.", comment: "Folder sync mode explanation")
            case .mirrorRight:
                return NSLocalizedString("Makes the right folder an exact copy of the left. Files only on the right are moved to the Trash.", comment: "Folder sync mode explanation")
            case .mirrorLeft:
                return NSLocalizedString("Makes the left folder an exact copy of the right. Files only on the left are moved to the Trash.", comment: "Folder sync mode explanation")
            }
        }
    }

    public enum Action: Sendable, Equatable {
        case copy(FolderSync.Direction)
        case replace(FolderSync.Direction)
        case trash(onLeft: Bool)
    }

    public struct Step: Sendable {
        public let entry: FolderDiffEntry
        public let action: Action
    }

    public let mode: Mode
    public let steps: [Step]
    /// Differences left alone: a file on one side and a folder on the other,
    /// or (when updating) a target that is newer than the source.
    public let skipped: [FolderDiffEntry]

    public var copyCount: Int { steps.filter { if case .copy = $0.action { return true }; return false }.count }
    public var replaceCount: Int { steps.filter { if case .replace = $0.action { return true }; return false }.count }
    public var trashCount: Int { steps.filter { if case .trash = $0.action { return true }; return false }.count }

    public init(result: FolderComparisonResult, mode: Mode) {
        self.mode = mode
        var steps: [Step] = []
        var skipped: [FolderDiffEntry] = []
        var trashedFolders: [String] = []

        func isInside(_ path: String, _ folders: [String]) -> Bool {
            folders.contains { path.hasPrefix($0 + "/") }
        }

        for entry in result.entries {
            switch entry.status {
            case .leftOnly:
                switch mode {
                case .updateRight, .bothWays, .mirrorRight:
                    steps.append(Step(entry: entry, action: .copy(.leftToRight)))
                case .mirrorLeft:
                    // Only the outermost extra folder needs to go to the Trash.
                    if !isInside(entry.relativePath, trashedFolders) {
                        steps.append(Step(entry: entry, action: .trash(onLeft: true)))
                        if entry.left?.isDirectory == true { trashedFolders.append(entry.relativePath) }
                    }
                case .updateLeft:
                    break
                }
            case .rightOnly:
                switch mode {
                case .updateLeft, .bothWays, .mirrorLeft:
                    steps.append(Step(entry: entry, action: .copy(.rightToLeft)))
                case .mirrorRight:
                    if !isInside(entry.relativePath, trashedFolders) {
                        steps.append(Step(entry: entry, action: .trash(onLeft: false)))
                        if entry.right?.isDirectory == true { trashedFolders.append(entry.relativePath) }
                    }
                case .updateRight:
                    break
                }
            case .different:
                guard let left = entry.left, let right = entry.right, left.isDirectory == right.isDirectory else {
                    skipped.append(entry)
                    continue
                }
                let leftIsNewer = (left.modified ?? .distantPast) > (right.modified ?? .distantPast)
                let rightIsNewer = (right.modified ?? .distantPast) > (left.modified ?? .distantPast)
                switch mode {
                case .mirrorRight:
                    steps.append(Step(entry: entry, action: .replace(.leftToRight)))
                case .mirrorLeft:
                    steps.append(Step(entry: entry, action: .replace(.rightToLeft)))
                case .updateRight:
                    if leftIsNewer { steps.append(Step(entry: entry, action: .replace(.leftToRight))) } else { skipped.append(entry) }
                case .updateLeft:
                    if rightIsNewer { steps.append(Step(entry: entry, action: .replace(.rightToLeft))) } else { skipped.append(entry) }
                case .bothWays:
                    if leftIsNewer {
                        steps.append(Step(entry: entry, action: .replace(.leftToRight)))
                    } else if rightIsNewer {
                        steps.append(Step(entry: entry, action: .replace(.rightToLeft)))
                    } else {
                        skipped.append(entry)
                    }
                }
            }
        }
        self.steps = steps
        self.skipped = skipped
    }
}

extension FolderSync {
    /// Carries out a plan. Replaced files and removed extras go to the Trash,
    /// so nothing is lost for good.
    public func run(_ plan: FolderSyncPlan, leftRoot: URL, rightRoot: URL) -> FolderSyncResult {
        var result = FolderSyncResult()
        let manager = FileManager.default
        for step in plan.steps {
            switch step.action {
            case .copy(let direction), .replace(let direction):
                if case .replace = step.action {
                    let target = (direction == .leftToRight ? rightRoot : leftRoot)
                        .appendingPathComponent(step.entry.relativePath)
                    do {
                        try manager.trashItem(at: target, resultingItemURL: nil)
                    } catch {
                        result.failures.append((step.entry.relativePath, error.localizedDescription))
                        continue
                    }
                }
                let copied = copy([step.entry], direction: direction, leftRoot: leftRoot, rightRoot: rightRoot)
                result.copied += copied.copied
                result.failures += copied.failures
            case .trash(let onLeft):
                let target = (onLeft ? leftRoot : rightRoot).appendingPathComponent(step.entry.relativePath)
                do {
                    try manager.trashItem(at: target, resultingItemURL: nil)
                    result.trashed += 1
                } catch {
                    result.failures.append((step.entry.relativePath, error.localizedDescription))
                }
            }
        }
        return result
    }
}
