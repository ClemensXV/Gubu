import Foundation

/// An item named like `source` already exists in `destination`.
public struct TransferConflictQuestion: Sendable, Equatable {
    public let source: URL
    public let destination: URL
    /// Position in this round of questions (from 0) and how many there are.
    /// "Apply to all" is offered only when there is more than one.
    public let index: Int
    public let count: Int
    /// Both are folders, so Merge is offered.
    public let canMerge: Bool
}

/// The user's answer to one conflict.
public struct TransferConflictAnswer: Sendable, Equatable {
    public var policy: TransferConflictPolicy
    /// "Apply to all remaining conflicts". Merge then covers the remaining
    /// folder pairs only; files are still asked about.
    public var applyToAll: Bool

    public init(_ policy: TransferConflictPolicy, applyToAll: Bool = false) {
        self.policy = policy
        self.applyToAll = applyToAll
    }
}

/// What a copy or move asks while it runs. The app shows alerts; tests
/// answer from a script. Every question is asked on the main actor and
/// returns at once.
@MainActor
public protocol TransferQuestions: OperationNoticing {
    /// One conflict. `nil` cancels the whole transfer.
    func resolve(_ conflict: TransferConflictQuestion) -> TransferConflictAnswer?
    /// Merging folders: what to do with one file found in both, asked for
    /// each such file in turn (`index` of `count`) until an answer applies
    /// to all remaining ones. `nil` cancels.
    func mergeFileAnswer(for file: URL, existing: URL, index: Int, count: Int) -> MergeFileAnswer?
    /// After a cancelled move: true puts everything back.
    func undoCancelledMove(_ outcome: TransferOutcome, total: Int) -> Bool
    /// After a cancelled copy: true moves what was copied to the Trash.
    func undoCancelledCopy(_ outcome: TransferOutcome, total: Int, folderName: String) -> Bool
}

/// One copy or move of local items into a folder, from the first question
/// to the undo record: which items take part, the conflict questions, the
/// wait in the transfer queue, a second look for conflicts that appeared
/// while it waited, the transfer itself, and what happens after a cancel.
///
/// The UI creates one per command, calls `prepare()` (questions before
/// anything starts), then `begin()` and `run()`. Progress and the end are
/// reported through the `on…` closures.
@MainActor
public final class CopyMoveOperation {
    /// Everything the transfer itself needs.
    public struct Execution: Sendable {
        public let sources: [URL]
        public let destination: URL
        public let kind: TransferKind
        public let policies: [URL: TransferConflictPolicy]
        public let mergeFiles: MergeFilePolicy
        public let mergeFileChoices: [URL: MergeFilePolicy]
        public let isCancelled: @Sendable () -> Bool
        public let progress: @Sendable (TransferProgress) -> Void
    }

    public typealias Executor = @Sendable (Execution) async -> TransferOutcome

    /// The real transfer. Items without an answer are replaced: only items
    /// that did not exist when asked are without one.
    public static let fileTransfer: Executor = { execution in
        await FileTransfer().transfer(
            execution.sources,
            to: execution.destination,
            kind: execution.kind,
            policy: .replace,
            policies: execution.policies,
            mergeFiles: execution.mergeFiles,
            mergeFileChoices: execution.mergeFileChoices,
            isCancelled: execution.isCancelled,
            progress: execution.progress
        )
    }

    public let sources: [URL]
    public let destination: URL
    public let kind: TransferKind
    public let token = CancellationToken()

    /// Shows that the transfer waits for others (one after another).
    public var onWaiting: (() -> Void)?
    /// Progress, on the main actor.
    public var onProgress: ((TransferProgress) -> Void)?
    /// The transfer itself is over; the questions after a cancel may follow.
    public var onTransferEnded: (() -> Void)?
    /// What was done, for undo.
    public var onRecord: ((FileOperationRecord) -> Void)?

    /// The sources that take part (a move leaves out items already there).
    public private(set) var pending: [URL] = []
    public private(set) var policies: [URL: TransferConflictPolicy] = [:]
    public private(set) var mergeFiles: MergeFilePolicy = .keepNewer
    /// Answers given for single files of a merge; the rest follow `mergeFiles`.
    public private(set) var mergeFileChoices: [URL: MergeFilePolicy] = [:]

    private let questions: TransferQuestions
    private let queue: TransferQueue
    private let activity: ActivityLog
    private let execute: Executor
    private let takeBackCopy: @Sendable (TransferOutcome) -> [(url: URL, reason: String)]
    private var activityID: UUID?

    /// `takeBackCopy` undoes a cancelled copy (to the Trash by default).
    public init(
        sources: [URL],
        destination: URL,
        kind: TransferKind,
        questions: TransferQuestions,
        queue: TransferQueue = .shared,
        activity: ActivityLog = .shared,
        execute: @escaping Executor = CopyMoveOperation.fileTransfer,
        takeBackCopy: @escaping @Sendable (TransferOutcome) -> [(url: URL, reason: String)] = { FileTransfer.undoCopy($0) }
    ) {
        self.sources = sources
        self.destination = destination
        self.kind = kind
        self.questions = questions
        self.queue = queue
        self.activity = activity
        self.execute = execute
        self.takeBackCopy = takeBackCopy
    }

    private var operationKind: FileOperationRecord.Kind { kind == .copy ? .copy : .move }
    private var destinationName: String { destination.lastPathComponent }

    // MARK: - Before it starts

    /// Settles which items take part and asks about conflicts. False when
    /// there is nothing to do or the user cancelled; nothing has happened then.
    public func prepare() -> Bool {
        let destinationPath = destination.standardizedFileURL.path
        let inPlace = Set(
            sources
                .filter { $0.deletingLastPathComponent().standardizedFileURL.path == destinationPath }
                .map(\.path)
        )

        // Moving an item into its own folder is a no-op; copying one there is a
        // duplicate, so those sources never take part in the conflict dialog.
        var policies: [URL: TransferConflictPolicy] = [:]
        var pending = sources
        if kind == .move {
            pending = sources.filter { !inPlace.contains($0.path) }
        } else {
            for source in sources where inPlace.contains(source.path) {
                policies[source] = .keepBoth
            }
        }
        guard !pending.isEmpty else { return false }

        let undecided = pending.filter { policies[$0] == nil }
        let conflicts = FileTransfer.conflicts(for: undecided, in: destination)
        guard let answers = resolveConflicts(conflicts) else { return false }
        for (url, policy) in answers {
            policies[url] = policy
        }
        // Merging folders: ask about each file found on both sides, until an
        // answer is to apply to all remaining ones.
        var mergeFiles: MergeFilePolicy = .keepNewer
        var mergeFileChoices: [URL: MergeFilePolicy] = [:]
        let merged = conflicts.filter { answers[$0] == .merge }
        var shared: [(file: URL, existing: URL)] = []
        for folder in merged {
            let target = destination.appendingPathComponent(folder.lastPathComponent)
            let folderPath = folder.standardizedFileURL.path
            for file in FileTransfer.mergeFileConflicts(source: folder, target: target) {
                let relative = String(file.standardizedFileURL.path.dropFirst(folderPath.count + 1))
                shared.append((file, target.appendingPathComponent(relative)))
            }
        }
        for (index, pair) in shared.enumerated() {
            guard let answer = questions.mergeFileAnswer(for: pair.file, existing: pair.existing, index: index, count: shared.count) else { return false }
            if answer.applyToAll {
                mergeFiles = answer.policy
                break
            }
            mergeFileChoices[pair.file] = answer.policy
        }
        self.pending = pending
        self.policies = policies
        self.mergeFiles = mergeFiles
        self.mergeFileChoices = mergeFileChoices
        return true
    }

    /// Asks about each conflict, one at a time. Returns a per-item map, or
    /// `nil` when the user cancels.
    private func resolveConflicts(_ conflicts: [URL]) -> [URL: TransferConflictPolicy]? {
        guard !conflicts.isEmpty else { return [:] }

        var answers: [URL: TransferConflictPolicy] = [:]
        // "Merge" with "apply to all" covers the remaining folder pairs only.
        var mergeRemainingFolders = false
        for (index, source) in conflicts.enumerated() {
            let canMerge = FileTransfer.canMerge(source, into: destination)
            if mergeRemainingFolders, canMerge {
                answers[source] = .merge
                continue
            }
            let question = TransferConflictQuestion(
                source: source, destination: destination,
                index: index, count: conflicts.count, canMerge: canMerge
            )
            guard let answer = questions.resolve(question) else { return nil }
            let policy = answer.policy

            // "Apply to all" is only offered when there is more than one.
            if answer.applyToAll, conflicts.count > 1 {
                if policy == .merge {
                    // Merge only fits folder pairs. Files and other items
                    // are still asked about, one by one: nothing is
                    // replaced that the user has not seen.
                    mergeRemainingFolders = true
                } else {
                    for remaining in conflicts[index...] where answers[remaining] == nil {
                        answers[remaining] = policy
                    }
                    return answers
                }
            }
            answers[source] = policy
        }
        return answers
    }

    // MARK: - Running

    /// Logs the transfer in Activity and registers it with the queue, so
    /// quitting knows about it. Call after `prepare()` returned true.
    public func begin() {
        let activityTitle = FileOperationRecord(
            kind: operationKind,
            pairs: pending.map {
                .init(source: $0, target: destination.appendingPathComponent($0.lastPathComponent))
            }
        ).title
        activityID = activity.begin(title: activityTitle, detail: initialDetail)
        queue.opened(token)
    }

    private var initialDetail: String {
        pending.count == 1
            ? String(format: NSLocalizedString("to “%@”", comment: "Activity detail; %@ is the new name or destination folder"), destinationName)
            : String(format: NSLocalizedString("%1$ld items to “%2$@”", comment: "Activity detail; count and destination folder"), pending.count, destinationName)
    }

    /// Waits its turn, transfers, settles a cancel, reports the record and
    /// finishes the Activity entry. `beforeClosing` runs last, just before
    /// the transfer leaves the queue (a pending quit may follow that).
    @discardableResult
    public func run(beforeClosing: (TransferOutcome) -> Void = { _ in }) async -> TransferOutcome {
        let token = self.token
        await queue.waitForTurn(token) { onWaiting?() }
        // While this transfer waited, an earlier one may have put items
        // with the same names there. Nobody was asked about those yet:
        // ask now instead of replacing them unseen.
        var policies = self.policies
        if !token.isCancelled {
            let late = FileTransfer.conflicts(for: pending.filter { policies[$0] == nil }, in: destination)
            if let answers = resolveConflicts(late) {
                for (url, policy) in answers { policies[url] = policy }
            } else {
                token.cancel()
            }
        }

        let activity = self.activity
        let activityID = self.activityID ?? UUID()
        let initialDetail = self.initialDetail
        let destinationName = self.destinationName
        let outcome = await execute(Execution(
            sources: pending,
            destination: destination,
            kind: kind,
            policies: policies,
            mergeFiles: mergeFiles,
            mergeFileChoices: mergeFileChoices,
            isCancelled: { token.isCancelled },
            progress: { value in
                Task { @MainActor in
                    self.onProgress?(value)
                    let current = value.currentName.isEmpty
                        ? initialDetail
                        : String(format: NSLocalizedString("“%1$@” → “%2$@”", comment: "Activity detail; item name and destination folder"), value.currentName, destinationName)
                    activity.update(activityID, detail: current, fraction: value.fraction)
                }
            }
        ))
        onTransferEnded?()
        queue.finished(token)
        if !outcome.cancelled, let failure = outcome.failures.first {
            questions.tell(.transferFailed(count: outcome.failures.count, name: failure.url.lastPathComponent, reason: failure.reason))
        }

        let (undone, keptPartial) = await settleCancel(outcome)
        if !outcome.pairs.isEmpty || keptPartial != nil, !undone {
            var pairs = outcome.pairs.map { FileOperationRecord.Pair(source: $0.source, target: $0.target) }
            // Undoing a copy also takes back the unfinished folder; a move
            // left its source in place, so there is nothing to move back.
            if kind == .copy, let kept = keptPartial, let partial = outcome.partial {
                pairs.append(.init(source: partial.source, target: kept))
            }
            // Undo also brings back what this transfer replaced.
            let replaced = outcome.replaced.map { FileOperationRecord.Pair(source: $0.target, target: $0.trashed) }
            onRecord?(FileOperationRecord(kind: operationKind, pairs: pairs, replaced: replaced))
        }

        let status: ActivityStatus = outcome.cancelled
            ? .cancelled
            : (outcome.failures.isEmpty ? .completed : .failed)
        let message = outcome.failures.first.map { "\($0.url.lastPathComponent): \($0.reason)" }
        let finalDetail = outcome.cancelled
            ? String(format: NSLocalizedString("Cancelled after %1$ld of %2$ld items", comment: "Activity detail"), outcome.pairs.count, pending.count)
            : String(format: NSLocalizedString("%1$ld of %2$ld items to “%3$@”", comment: "Activity detail; counts and destination folder"), outcome.pairs.count, pending.count, destinationName)
        activity.update(activityID, detail: finalDetail)
        activity.finish(activityID, status: status, message: message)

        beforeClosing(outcome)
        queue.closed(token)
        return outcome
    }

    /// After a cancel: undo or keep what was done, and keep or drop a
    /// half-done folder. Returns whether it was undone and where a kept
    /// unfinished folder went.
    private func settleCancel(_ outcome: TransferOutcome) async -> (undone: Bool, keptPartial: URL?) {
        // A cancelled move: put it all back, or keep what has moved.
        // The item that was moving when Esc came stays where it was.
        var undone = false
        var keptPartial: URL?
        // Cancelled because the app is quitting: no questions. What is
        // finished stays, the unfinished folder is dropped.
        let quitting = queue.isQuitting
        if kind == .move, outcome.cancelled, outcome.hasFinishedWork, !quitting {
            if questions.undoCancelledMove(outcome, total: pending.count) {
                let failures = await Task.detached { () -> [(url: URL, reason: String)] in
                    if let partial = outcome.partial { FileTransfer.discardPartial(partial) }
                    return FileTransfer.undoMove(outcome)
                }.value
                undone = true
                if let failure = failures.first {
                    questions.tell(.moveBackFailed(name: failure.url.lastPathComponent, reason: failure.reason))
                }
            }
        }
        // A cancelled copy: keep what was copied, or take it back.
        if kind == .copy, outcome.cancelled, outcome.hasFinishedWork, !quitting {
            if questions.undoCancelledCopy(outcome, total: pending.count, folderName: destinationName) {
                let takeBack = takeBackCopy
                let failures = await Task.detached { () -> [(url: URL, reason: String)] in
                    if let partial = outcome.partial { FileTransfer.discardPartial(partial) }
                    return takeBack(outcome)
                }.value
                undone = true
                if let failure = failures.first {
                    questions.tell(.copyTakeBackFailed(name: failure.url.lastPathComponent, reason: failure.reason))
                }
            }
        }
        // Kept: the half-done folder becomes visible as "… (incomplete)".
        if let partial = outcome.partial, quitting {
            await Task.detached { FileTransfer.discardPartial(partial) }.value
        } else if let partial = outcome.partial, !undone {
            let name = String(
                format: NSLocalizedString("%@ (incomplete)", comment: "Name of a folder whose copy was cancelled halfway; %@ is the folder name"),
                partial.target.lastPathComponent
            )
            do {
                keptPartial = try FileTransfer.keepPartial(partial, named: name)
            } catch {
                FileTransfer.discardPartial(partial)
                questions.tell(.unfinishedFolderNotKept(reason: error.localizedDescription))
            }
        }
        return (undone, keptPartial)
    }
}
