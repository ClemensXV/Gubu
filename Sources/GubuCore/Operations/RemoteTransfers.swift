import Foundation

/// Uploads local files and folders into a folder on a server. An item never
/// replaces one there: it gets a "copy" name instead. Folders are walked
/// and made on the server one level at a time.
@MainActor
public final class RemoteUpload {
    public let sources: [URL]
    public let destination: URL
    /// The sources that arrived on the server, for a move.
    public private(set) var succeeded: [URL] = []

    private let provider: FileProvider
    private let transfer: RemoteFileTransferring
    private let questions: OperationNoticing
    private let activity: ActivityLog
    private var activityID: UUID?

    /// `provider` lists and makes folders on the server, `transfer` moves
    /// the bytes (usually the same object).
    public init(
        sources: [URL],
        to destination: URL,
        provider: FileProvider,
        transfer: RemoteFileTransferring,
        questions: OperationNoticing,
        activity: ActivityLog = .shared
    ) {
        self.sources = sources
        self.destination = destination
        self.provider = provider
        self.transfer = transfer
        self.questions = questions
        self.activity = activity
    }

    public func begin() {
        let title = sources.count == 1
            ? String(format: NSLocalizedString("Upload “%@”", comment: "Activity title; %@ is the item name"), sources[0].lastPathComponent)
            : String(format: NSLocalizedString("Upload %ld items", comment: "Activity title"), sources.count)
        activityID = activity.begin(title: title, detail: destination.absoluteString)
    }

    public func run() async {
        var failures: [(name: String, reason: String)] = []
        for source in sources {
            do {
                let target = try await uniqueRemoteDestination(named: source.lastPathComponent, in: destination)
                try await uploadLocalItem(source, to: target)
                succeeded.append(source)
            } catch {
                failures.append((source.lastPathComponent, error.localizedDescription))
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
            questions.tell(.uploadFailed(count: failures.count, name: first.name, reason: first.reason))
        }
    }

    private func uploadLocalItem(_ source: URL, to target: URL) async throws {
        let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        if isDirectory {
            do {
                try await provider.createDirectory(at: target)
            } catch {
                // Merging into an existing folder is fine; keep walking it.
            }
            let children = try FileManager.default.contentsOfDirectory(
                at: source,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )
            for child in children {
                try await uploadLocalItem(child, to: target.appendingPathComponent(child.lastPathComponent))
            }
        } else {
            try await transfer.upload(source, to: target)
        }
    }

    /// `name`, or `name copy`, `name copy 2`, … whichever the server does
    /// not have yet.
    private func uniqueRemoteDestination(named name: String, in directory: URL) async throws -> URL {
        var candidate = directory.appendingPathComponent(name)
        var index = 1
        while (try? await provider.metadata(for: candidate)) != nil {
            let suffix = index == 1 ? " copy" : " copy \(index)"
            let nsName = name as NSString
            let base = nsName.deletingPathExtension
            let ext = nsName.pathExtension
            let newName = ext.isEmpty ? base + suffix : base + suffix + "." + ext
            candidate = directory.appendingPathComponent(newName)
            index += 1
        }
        return candidate
    }
}

/// Downloads server items into a local folder. An item never replaces one
/// there: it gets a "copy" name instead. Folders are walked on the server.
@MainActor
public final class RemoteDownload {
    public let items: [FileItem]
    public let destination: URL
    /// The server items that arrived here, for a move.
    public private(set) var succeeded: [URL] = []
    /// What was downloaded, for undo.
    public var onRecord: ((FileOperationRecord) -> Void)?

    private let provider: FileProvider
    private let transfer: RemoteFileTransferring
    private let questions: OperationNoticing
    private let activity: ActivityLog
    private var activityID: UUID?

    public init(
        items: [FileItem],
        to destination: URL,
        provider: FileProvider,
        transfer: RemoteFileTransferring,
        questions: OperationNoticing,
        activity: ActivityLog = .shared
    ) {
        self.items = items
        self.destination = destination
        self.provider = provider
        self.transfer = transfer
        self.questions = questions
        self.activity = activity
    }

    public func begin() {
        let title = items.count == 1
            ? String(format: NSLocalizedString("Download “%@”", comment: "Activity title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Download %ld items", comment: "Activity title"), items.count)
        activityID = activity.begin(title: title, detail: destination.path)
    }

    public func run() async {
        var pairs: [FileOperationRecord.Pair] = []
        var failures: [(name: String, reason: String)] = []

        for item in items {
            let target = FileTransfer.uniqueDestination(
                for: destination.appendingPathComponent(item.name)
            )
            do {
                try await downloadRemoteItem(item, to: target)
                pairs.append(.init(source: item.url, target: target))
                succeeded.append(item.url)
            } catch {
                failures.append((item.name, error.localizedDescription))
            }
        }

        if !pairs.isEmpty {
            onRecord?(FileOperationRecord(kind: .copy, pairs: pairs))
        }
        if let activityID {
            activity.finish(
                activityID,
                status: failures.isEmpty ? .completed : .failed,
                message: failures.first.map { "\($0.name): \($0.reason)" }
            )
        }
        if let first = failures.first {
            questions.tell(.downloadFailed(count: failures.count, name: first.name, reason: first.reason))
        }
    }

    private func downloadRemoteItem(_ item: FileItem, to target: URL) async throws {
        if item.isDirectory {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            let children = try await provider.list(item.url, options: ListOptions(showHidden: true))
            for child in children {
                try await downloadRemoteItem(child, to: target.appendingPathComponent(child.name))
            }
        } else {
            try await transfer.download(item.url, to: target)
        }
    }
}
