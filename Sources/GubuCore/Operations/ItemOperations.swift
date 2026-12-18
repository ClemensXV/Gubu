import Foundation

/// What trash, delete, rename, new folder and duplicate ask. The app shows
/// alerts; tests answer from a script.
@MainActor
public protocol ItemOperationQuestions: OperationNoticing {
    /// Move these items to the Trash?
    func confirmTrash(_ items: [FileItem]) -> Bool
    /// Move these items to the Trash, delete them at once, or neither?
    /// Without an answer of its own this is `confirmTrash`.
    func trashChoice(_ items: [FileItem]) -> TrashChoice
    /// Their volume has no Trash: delete them for good?
    func confirmPermanentDelete(_ items: [FileItem]) -> Bool
    /// Delete these items at once, past the Trash? Asked for the command
    /// Delete Immediately. Without an answer of its own this is
    /// `confirmPermanentDelete`.
    func confirmDeleteImmediately(_ items: [FileItem]) -> Bool
    /// Delete these server items for good?
    func confirmRemoteDelete(_ items: [FileItem]) -> Bool
    /// The name for a new folder; `nil` cancels.
    func newFolderName() -> String?
    /// The new name for `item`; `nil` cancels.
    func newName(for item: FileItem) -> String?
    /// One item's operation failed.
    func show(_ error: Error)
}

/// The answers to "Move to the Trash?".
public enum TrashChoice: Sendable, Equatable {
    case trash
    /// Past the Trash: final, and not undone.
    case deleteImmediately
    case cancel
}

public extension ItemOperationQuestions {
    func trashChoice(_ items: [FileItem]) -> TrashChoice {
        confirmTrash(items) ? .trash : .cancel
    }

    func confirmDeleteImmediately(_ items: [FileItem]) -> Bool {
        confirmPermanentDelete(items)
    }
}

// MARK: - Trash

/// Moves local items to the Trash after a yes. On a volume without a Trash
/// it asks for deleting them for good instead, once. With `immediately`,
/// or when the answer to the Trash question is Delete Immediately, the
/// items are deleted for good: nothing to undo.
@MainActor
public final class TrashOperation {
    public let items: [FileItem]
    /// What was trashed, for undo.
    public var onRecord: ((FileOperationRecord) -> Void)?

    private let questions: ItemOperationQuestions
    private let provider: FileProvider
    private let volumeHasTrash: (URL) -> Bool
    private let activity: ActivityLog
    private var expectsNoTrash = false
    private var deletesForGood: Bool
    private var activityID: UUID?

    public init(
        items: [FileItem],
        immediately: Bool = false,
        questions: ItemOperationQuestions,
        provider: FileProvider = LocalFileProvider(),
        volumeHasTrash: @escaping (URL) -> Bool = { LocalFileProvider.volumeHasTrash(for: $0) },
        activity: ActivityLog = .shared
    ) {
        self.items = items
        self.deletesForGood = immediately
        self.questions = questions
        self.provider = provider
        self.volumeHasTrash = volumeHasTrash
        self.activity = activity
    }

    /// Asks for the yes. False when the user said no; nothing happened then.
    public func prepare() -> Bool {
        guard !items.isEmpty else { return false }
        // A volume without a Trash (many network shares): say that deleting
        // is final there and ask for that, instead of failing item by item.
        expectsNoTrash = items.allSatisfy { !volumeHasTrash($0.url) }
        if deletesForGood {
            guard questions.confirmDeleteImmediately(items) else { return false }
        } else if expectsNoTrash {
            guard questions.confirmPermanentDelete(items) else { return false }
        } else {
            switch questions.trashChoice(items) {
            case .trash: break
            case .deleteImmediately: deletesForGood = true
            case .cancel: return false
            }
        }
        let title: String
        if deletesForGood {
            title = items.count == 1
                ? String(format: NSLocalizedString("Delete “%@”", comment: "Activity title; file name"), items[0].name)
                : String(format: NSLocalizedString("Delete %ld items", comment: "Activity title; item count"), items.count)
        } else {
            title = FileOperationRecord(
                kind: .trash,
                pairs: items.map { .init(source: $0.url, target: $0.url) }
            ).title
        }
        let detail = items.count == 1
            ? items[0].url.deletingLastPathComponent().path
            : String(format: NSLocalizedString("%ld items", comment: "Item count"), items.count)
        activityID = activity.begin(title: title, detail: detail)
        return true
    }

    public func run() async {
        var pairs: [FileOperationRecord.Pair] = []
        var failures: [String] = []
        var withoutTrash: [FileItem] = []
        for item in items where deletesForGood {
            do {
                try await provider.delete(item.url)
            } catch {
                failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                questions.show(error)
            }
        }
        for item in items where !deletesForGood {
            do {
                let trashed = try await provider.trash(item.url)
                pairs.append(.init(source: item.url, target: trashed))
            } catch FileProviderError.noTrash {
                withoutTrash.append(item)
            } catch {
                failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                questions.show(error)
            }
        }
        // No Trash there: delete for good, but only with a yes to that.
        if !withoutTrash.isEmpty, expectsNoTrash || questions.confirmPermanentDelete(withoutTrash) {
            for item in withoutTrash {
                do {
                    try await provider.delete(item.url)
                } catch {
                    failures.append("\(item.url.lastPathComponent): \(error.localizedDescription)")
                    questions.show(error)
                }
            }
        }
        if !pairs.isEmpty {
            onRecord?(FileOperationRecord(kind: .trash, pairs: pairs))
        }
        if let activityID {
            activity.finish(activityID, status: failures.isEmpty ? .completed : .failed, message: failures.first)
        }
    }
}

// MARK: - Deleting on a server

/// Deletes server items for good after a yes; servers have no Trash.
@MainActor
public final class RemoteDeleteOperation {
    public let items: [FileItem]
    private let directory: URL
    private let provider: FileProvider
    private let questions: ItemOperationQuestions
    private let activity: ActivityLog
    private var activityID: UUID?

    /// `directory` is the folder shown, for Activity.
    public init(items: [FileItem], in directory: URL, provider: FileProvider, questions: ItemOperationQuestions, activity: ActivityLog = .shared) {
        self.items = items
        self.directory = directory
        self.provider = provider
        self.questions = questions
        self.activity = activity
    }

    public func prepare() -> Bool {
        guard !items.isEmpty, questions.confirmRemoteDelete(items) else { return false }
        let title = items.count == 1
            ? String(format: NSLocalizedString("Delete “%@”", comment: "Activity title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Delete %ld remote items", comment: "Activity title"), items.count)
        activityID = activity.begin(title: title, detail: directory.absoluteString)
        return true
    }

    public func run() async {
        var failures: [(name: String, reason: String)] = []
        for item in items {
            do {
                try await provider.delete(item.url)
            } catch {
                failures.append((item.name, error.localizedDescription))
            }
        }
        if let activityID {
            activity.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first.map { "\($0.name): \($0.reason)" }
            )
        }
        if let first = failures.first {
            questions.tell(.deleteFailed(count: failures.count, name: first.name, reason: first.reason))
        }
    }
}

// MARK: - Rename

/// Renames one item, locally or on a server. A server would rename over an
/// existing item without a word, so the name is checked first there.
@MainActor
public final class RenameOperation {
    public let item: FileItem
    /// What was renamed, for undo (local items only).
    public var onRecord: ((FileOperationRecord) -> Void)?
    public private(set) var destination: URL?

    private let provider: FileProvider
    private let isRemote: Bool
    private let questions: ItemOperationQuestions
    private let activity: ActivityLog
    private var record: FileOperationRecord?
    private var newName = ""
    private var activityID: UUID?

    public init(item: FileItem, provider: FileProvider, isRemote: Bool, questions: ItemOperationQuestions, activity: ActivityLog = .shared) {
        self.item = item
        self.provider = provider
        self.isRemote = isRemote
        self.questions = questions
        self.activity = activity
    }

    /// Asks for the new name. False when cancelled or nothing changes.
    public func prepare() -> Bool {
        guard let answer = questions.newName(for: item) else { return false }
        return prepare(newName: answer)
    }

    /// Uses a name typed in place instead of asking. False when nothing changes.
    public func prepare(newName answer: String) -> Bool {
        let newName = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != item.name else { return false }
        let destination = item.url.deletingLastPathComponent().appendingPathComponent(newName)
        let record = FileOperationRecord(kind: .rename, pairs: [.init(source: item.url, target: destination)])
        self.destination = destination
        self.record = record
        self.newName = newName
        activityID = activity.begin(title: record.title, detail: String(format: NSLocalizedString("to “%@”", comment: "Activity detail; %@ is the new name or destination folder"), newName))
        return true
    }

    /// True when the item was renamed; a failure has been shown then.
    public func run() async -> Bool {
        guard let destination, let record, let activityID else { return false }
        let caseOnly = newName.lowercased() == item.name.lowercased()
        do {
            // Servers rename over an existing item without a word; a
            // local rename refuses on its own.
            if isRemote, !caseOnly, (try? await provider.metadata(for: destination)) != nil {
                throw FileProviderError.alreadyExists(destination)
            }
            try await provider.move(item.url, to: destination)
            if !isRemote {
                onRecord?(record)
            }
            activity.finish(activityID, status: .completed)
            return true
        } catch {
            activity.finish(activityID, status: .failed, message: error.localizedDescription)
            questions.show(error)
            return false
        }
    }
}

// MARK: - New folder

/// Makes a new folder, locally or on a server, under a name the user gives.
@MainActor
public final class NewFolderOperation {
    /// The new folder, for undo (local folders only).
    public var onRecord: ((FileOperationRecord) -> Void)?
    public private(set) var destination: URL?

    private let directory: URL
    private let provider: FileProvider
    private let isRemote: Bool
    private let questions: ItemOperationQuestions
    private let activity: ActivityLog
    private var activityID: UUID?

    public init(in directory: URL, provider: FileProvider, isRemote: Bool, questions: ItemOperationQuestions, activity: ActivityLog = .shared) {
        self.directory = directory
        self.provider = provider
        self.isRemote = isRemote
        self.questions = questions
        self.activity = activity
    }

    /// Asks for the name. False when cancelled or empty.
    public func prepare() -> Bool {
        guard let answer = questions.newFolderName() else { return false }
        let name = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        let destination = directory.appendingPathComponent(name, isDirectory: true)
        self.destination = destination
        activityID = activity.begin(title: NSLocalizedString("New Folder", comment: "Activity title"), detail: destination.absoluteString)
        return true
    }

    /// True when the folder was made; a failure has been shown then.
    public func run() async -> Bool {
        guard let destination, let activityID else { return false }
        do {
            try await provider.createDirectory(at: destination)
            if !isRemote {
                onRecord?(FileOperationRecord(kind: .createDirectory, pairs: [.init(source: destination, target: destination)]))
            }
            activity.finish(activityID, status: .completed)
            return true
        } catch {
            activity.finish(activityID, status: .failed, message: error.localizedDescription)
            questions.show(error)
            return false
        }
    }
}

// MARK: - New file

/// An empty text file, named "New File.txt" ("New File 2.txt", … when
/// taken), for the user to name in place.
public enum NewFile {
    public static let baseName = NSLocalizedString("New File", comment: "Name of a new empty file, without extension")
    public static let pathExtension = "txt"

    /// The first free name in `directory`.
    public static func destination(in directory: URL) -> URL {
        freeName(baseName, extension: pathExtension, in: directory)
    }

    /// "base.ext", else "base 2.ext", "base 3.ext", … whichever is free.
    public static func freeName(_ baseName: String, extension ext: String, in directory: URL) -> URL {
        var index = 1
        while true {
            let base = index == 1 ? baseName : "\(baseName) \(index)"
            var url = directory.appendingPathComponent(base, isDirectory: ext.isEmpty)
            if !ext.isEmpty { url = url.appendingPathExtension(ext) }
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            index += 1
        }
    }

    /// Makes the empty file at a free name (see destination(in:)).
    public static func write(at url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: nil),
              FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    /// Makes a new empty file in `directory` and returns it.
    public static func create(in directory: URL) throws -> URL {
        let url = destination(in: directory)
        try write(at: url)
        return url
    }
}

/// A folder named "New Folder" ("New Folder 2", …), for the user to name
/// in place.
public enum NewFolder {
    public static let baseName = NSLocalizedString("New Folder", comment: "Name of a new folder")

    /// Makes a new empty folder in `directory` and returns it.
    public static func create(in directory: URL) throws -> URL {
        let url = NewFile.freeName(baseName, extension: "", in: directory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}

// MARK: - Duplicate

/// Copies each item next to itself as "name copy", "name copy 2", …
@MainActor
public final class DuplicateOperation {
    public let items: [FileItem]
    /// What was copied, for undo.
    public var onRecord: ((FileOperationRecord) -> Void)?
    /// Each item and the name its copy gets, settled before anything is copied.
    public private(set) var planned: [(source: URL, target: URL)] = []

    private let provider: FileProvider
    private let questions: ItemOperationQuestions
    private let activity: ActivityLog
    private var activityID: UUID?

    public init(items: [FileItem], questions: ItemOperationQuestions, provider: FileProvider = LocalFileProvider(), activity: ActivityLog = .shared) {
        self.items = items
        self.questions = questions
        self.provider = provider
        self.activity = activity
    }

    /// Settles the names and logs it in Activity.
    public func begin() {
        planned = items.map { ($0.url, FileTransfer.uniqueDestination(for: $0.url)) }
        let record = FileOperationRecord(
            kind: .copy,
            pairs: planned.map { .init(source: $0.source, target: $0.target) }
        )
        activityID = activity.begin(
            title: record.title,
            detail: planned.count == 1
                ? NSLocalizedString("1 item in place", comment: "Activity detail for Duplicate")
                : String(format: NSLocalizedString("%ld items in place", comment: "Activity detail for Duplicate"), planned.count)
        )
    }

    public func run() async {
        var copied: [FileOperationRecord.Pair] = []
        var failures: [String] = []
        for (source, destination) in planned {
            do {
                try await provider.copy(source, to: destination)
                copied.append(.init(source: source, target: destination))
            } catch {
                failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
                questions.show(error)
            }
        }
        if !copied.isEmpty {
            onRecord?(FileOperationRecord(kind: .copy, pairs: copied))
        }
        if let activityID {
            activity.finish(activityID, status: failures.isEmpty ? .completed : .failed, message: failures.first)
        }
    }
}
