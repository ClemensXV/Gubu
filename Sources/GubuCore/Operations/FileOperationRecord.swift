import Foundation

/// What a finished file operation did, in a form that can be undone later.
///
/// Every record stores source/target pairs so the inverse operation never has
/// to guess names: a move knows both ends, a copy knows what it created, and a
/// trashed item knows where it went.
public struct FileOperationRecord: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case copy
        case move
        case rename
        case trash
        case createDirectory
    }

    public struct Pair: Sendable, Equatable {
        public let source: URL
        public let target: URL

        public init(source: URL, target: URL) {
            self.source = source
            self.target = target
        }
    }

    public let kind: Kind
    public let pairs: [Pair]

    public init(kind: Kind, pairs: [Pair]) {
        self.kind = kind
        self.pairs = pairs
    }

    /// Menu wording, e.g. `Copy “photo.jpg”` or `Move 3 items`.
    public var title: String {
        switch kind {
        case .copy:
            return Self.title(
                pairs: pairs,
                empty: NSLocalizedString("Copy", comment: "Undo menu operation name"),
                single: NSLocalizedString("Copy “%@”", comment: "Undo menu operation name; argument is a file name"),
                multiple: NSLocalizedString("Copy %ld items", comment: "Undo menu operation name; argument is an item count")
            )
        case .move:
            return Self.title(
                pairs: pairs,
                empty: NSLocalizedString("Move", comment: "Undo menu operation name"),
                single: NSLocalizedString("Move “%@”", comment: "Undo menu operation name; argument is a file name"),
                multiple: NSLocalizedString("Move %ld items", comment: "Undo menu operation name; argument is an item count")
            )
        case .rename:
            return Self.title(
                pairs: pairs,
                empty: NSLocalizedString("Rename", comment: "Undo menu operation name"),
                single: NSLocalizedString("Rename “%@”", comment: "Undo menu operation name; argument is a file name"),
                multiple: NSLocalizedString("Rename %ld items", comment: "Undo menu operation name; argument is an item count")
            )
        case .trash:
            return Self.title(
                pairs: pairs,
                empty: NSLocalizedString("Move to Trash", comment: "Undo menu operation name"),
                single: NSLocalizedString("Move to Trash “%@”", comment: "Undo menu operation name; argument is a file name"),
                multiple: NSLocalizedString("Move to Trash %ld items", comment: "Undo menu operation name; argument is an item count")
            )
        case .createDirectory:
            return NSLocalizedString("New Folder", comment: "Undo menu operation name")
        }
    }

    private static func title(pairs: [Pair], empty: String, single: String, multiple: String) -> String {
        guard let first = pairs.first else { return empty }
        if pairs.count == 1 {
            return String(format: single, first.source.lastPathComponent)
        }
        return String(format: multiple, pairs.count)
    }
}
