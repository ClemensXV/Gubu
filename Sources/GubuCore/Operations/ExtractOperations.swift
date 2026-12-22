import Foundation

/// Copies items out of an open archive into a local folder. An item never
/// replaces anything there: it gets a "copy" name instead.
@MainActor
public final class ArchiveEntryExtraction {
    public let items: [FileItem]
    public let destination: URL
    /// What was extracted, for undo.
    public var onRecord: ((FileOperationRecord) -> Void)?

    private let provider: ArchiveFileProvider
    private let questions: OperationNoticing
    private let activity: ActivityLog
    private var activityID: UUID?

    public init(items: [FileItem], from provider: ArchiveFileProvider, to destination: URL, questions: OperationNoticing, activity: ActivityLog = .shared) {
        self.items = items
        self.provider = provider
        self.destination = destination
        self.questions = questions
        self.activity = activity
    }

    public func begin() {
        let title = items.count == 1
            ? String(format: NSLocalizedString("Extract “%@”", comment: "Activity title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Extract %ld items", comment: "Activity title"), items.count)
        activityID = activity.begin(title: title, detail: destination.path)
    }

    public func run() async {
        var pairs: [FileOperationRecord.Pair] = []
        var failures: [(name: String, reason: String)] = []
        for item in items {
            let target = FileTransfer.uniqueDestination(
                for: destination.appendingPathComponent(item.name), isFolder: item.isDirectory
            )
            do {
                try await provider.extract(provider.relativePath(for: item.url), to: target)
                pairs.append(.init(source: item.url, target: target))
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
            questions.tell(.extractFailed(count: failures.count, name: first.name, reason: first.reason))
        }
    }
}

/// Unpacks a whole archive file (Extract Here, Extract To…) off the main
/// thread and logs it in Activity. `work` does the unpacking and returns
/// where it went.
@MainActor
public final class WholeArchiveExtraction {
    public let archive: URL
    private let work: @Sendable () throws -> URL
    private let activity: ActivityLog
    private var activityID: UUID?

    public init(archive: URL, activity: ActivityLog = .shared, work: @escaping @Sendable () throws -> URL) {
        self.archive = archive
        self.activity = activity
        self.work = work
    }

    public func begin() {
        activityID = activity.begin(
            title: String(format: NSLocalizedString("Extract “%@”", comment: "Activity title; %@ is the item name"), archive.lastPathComponent),
            detail: archive.deletingLastPathComponent().path
        )
    }

    /// The error, or nil when it was unpacked.
    public func run() async -> Error? {
        let work = self.work
        let outcome: Result<URL, Error> = await Task.detached {
            do { return .success(try work()) } catch { return .failure(error) }
        }.value
        switch outcome {
        case .success:
            if let activityID { activity.finish(activityID, status: .completed, message: nil) }
            return nil
        case .failure(let error):
            if let activityID { activity.finish(activityID, status: .failed, message: error.localizedDescription) }
            return error
        }
    }
}
