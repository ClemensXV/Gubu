import Foundation
import GubuCore

/// Answers a copy or move from a script and remembers what was asked.
/// Running out of conflict answers counts as Cancel and is noted.
@MainActor
final class ScriptedTransferAnswers: TransferQuestions {
    var conflictAnswers: [TransferConflictAnswer?] = []
    var mergeAnswer: MergeFilePolicy? = .keepNewer
    /// Answers for the merge files in order; when empty, `mergeAnswer` for all.
    var mergeAnswers: [MergeFileAnswer] = []
    var undoMoveAnswer = false
    var undoCopyAnswer = false
    /// Runs when a conflict question comes, before it is answered.
    var onConflict: ((TransferConflictQuestion) -> Void)?

    private(set) var conflicts: [TransferConflictQuestion] = []
    private(set) var mergeQuestions: [URL] = []
    private(set) var undoMoveQuestions = 0
    private(set) var undoCopyQuestions = 0
    private(set) var notices: [OperationNotice] = []
    private(set) var ranOut = false

    var questionCount: Int { conflicts.count + mergeQuestions.count + undoMoveQuestions + undoCopyQuestions }

    func resolve(_ conflict: TransferConflictQuestion) -> TransferConflictAnswer? {
        conflicts.append(conflict)
        onConflict?(conflict)
        guard !conflictAnswers.isEmpty else { ranOut = true; return nil }
        return conflictAnswers.removeFirst()
    }

    func mergeFileAnswer(for file: URL, existing: URL, index: Int, count: Int) -> MergeFileAnswer? {
        mergeQuestions.append(file)
        if !mergeAnswers.isEmpty { return mergeAnswers.removeFirst() }
        return mergeAnswer.map { MergeFileAnswer($0, applyToAll: true) }
    }

    func undoCancelledMove(_ outcome: TransferOutcome, total: Int) -> Bool {
        undoMoveQuestions += 1
        return undoMoveAnswer
    }

    func undoCancelledCopy(_ outcome: TransferOutcome, total: Int, folderName: String) -> Bool {
        undoCopyQuestions += 1
        return undoCopyAnswer
    }

    func tell(_ notice: OperationNotice) {
        notices.append(notice)
    }
}

/// Thread-safe flag and counter for executor callbacks.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var ticks = 0
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
    /// Counts a call; true once more than `limit` calls were made.
    func tick(limit: Int) -> Bool { lock.lock(); defer { lock.unlock() }; ticks += 1; return ticks > limit }
    var count: Int { lock.lock(); defer { lock.unlock() }; return ticks }
}

/// The real transfer, cancelled as soon as the first item is complete.
func cancellingAfterFirstItem() -> CopyMoveOperation.Executor {
    { execution in
        let firstDone = Flag()
        return await FileTransfer().transfer(
            execution.sources, to: execution.destination, kind: execution.kind,
            policy: .replace, policies: execution.policies, mergeFiles: execution.mergeFiles,
            isCancelled: { execution.isCancelled() || firstDone.isSet },
            progress: { value in
                if value.itemsCompleted >= 1 { firstDone.set() }
                execution.progress(value)
            }
        )
    }
}

/// The real transfer, cancelled after `checks` cancellation checks.
func cancellingAfter(checks: Int, then: (@Sendable () async -> Void)? = nil) -> CopyMoveOperation.Executor {
    { execution in
        let counter = Flag()
        let outcome = await FileTransfer().transfer(
            execution.sources, to: execution.destination, kind: execution.kind,
            policy: .replace, policies: execution.policies, mergeFiles: execution.mergeFiles,
            isCancelled: { execution.isCancelled() || counter.tick(limit: checks) },
            progress: execution.progress
        )
        await then?()
        return outcome
    }
}

@MainActor
func runCopyMoveOperationTests() async {
    let fm = FileManager.default
    func write(_ url: URL, _ text: String) {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func names(_ folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// A fresh scene: src and dst folders, a private queue and log.
    struct Scene {
        let root: URL, src: URL, dst: URL
        let queue: TransferQueue
        let log: ActivityLog
        let answers: ScriptedTransferAnswers
        let cleanUp: () -> Void
    }
    func scene(sequential: Bool = false) -> Scene {
        let root = (try? makeRoot()) ?? fm.temporaryDirectory
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let (queue, cleanQueue) = makeTestQueue(sequential: sequential)
        return Scene(root: root, src: src, dst: dst, queue: queue, log: ActivityLog(), answers: ScriptedTransferAnswers(),
                     cleanUp: { cleanQueue(); try? fm.removeItem(at: root) })
    }
    func operation(
        _ s: Scene, _ sources: [URL], to destination: URL? = nil, kind: TransferKind,
        execute: @escaping CopyMoveOperation.Executor = CopyMoveOperation.fileTransfer
    ) -> CopyMoveOperation {
        CopyMoveOperation(
            sources: sources, destination: destination ?? s.dst, kind: kind, questions: s.answers,
            queue: s.queue, activity: s.log, execute: execute,
            takeBackCopy: { FileTransfer.undoCopy($0, remove: { try FileManager.default.removeItem(at: $0) }) }
        )
    }
    /// prepare, begin, run; returns nil when prepare said no.
    func perform(_ op: CopyMoveOperation, records: inout [FileOperationRecord]) async -> TransferOutcome? {
        guard op.prepare() else { return nil }
        var collected: [FileOperationRecord] = []
        op.onRecord = { collected.append($0) }
        op.begin()
        let outcome = await op.run()
        records += collected
        return outcome
    }

    // A plain copy: no questions, a record, a finished Activity entry, and
    // the queue is empty again; beforeClosing runs while it is still open.
    do {
        let s = scene(); defer { s.cleanUp() }
        let a = s.src.appendingPathComponent("a.txt"); write(a, "A")
        let op = operation(s, [a], kind: .copy)
        check(op.prepare(), "a plain copy has something to do")
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        var progressed = false, ended = false
        op.onProgress = { _ in progressed = true }
        op.onTransferEnded = { ended = true }
        op.begin()
        check(s.queue.openCount == 1 && s.log.entries.first?.status == .running, "a started transfer is open in the queue and running in Activity")
        var openWhileClosing = -1
        let outcome = await op.run { _ in openWhileClosing = s.queue.openCount }
        await settle()
        check(outcome.transferred.count == 1 && read(s.dst.appendingPathComponent("a.txt")) == "A", "a plain copy copies")
        check(s.answers.questionCount == 0, "a plain copy asks nothing")
        check(records.count == 1 && records[0].kind == .copy && records[0].pairs.map(\.target.lastPathComponent) == ["a.txt"], "a plain copy leaves one undo record")
        check(s.log.entries.first?.status == .completed && s.log.entries.first?.title == FileOperationRecord(kind: .copy, pairs: [.init(source: a, target: s.dst.appendingPathComponent("a.txt"))]).title,
              "a plain copy is completed in Activity under its title")
        check(progressed && ended, "the pane hears progress and the end of the transfer")
        check(openWhileClosing == 1 && s.queue.openCount == 0, "the pane's last step runs before the transfer leaves the queue")
    }

    // Each conflict is asked about on its own; answers apply per item.
    do {
        let s = scene(); defer { s.cleanUp() }
        let a = s.src.appendingPathComponent("a.txt"), b = s.src.appendingPathComponent("b.txt"), c = s.src.appendingPathComponent("c.txt")
        write(a, "A"); write(b, "B"); write(c, "C")
        write(s.dst.appendingPathComponent("a.txt"), "old A"); write(s.dst.appendingPathComponent("c.txt"), "old C")
        s.answers.conflictAnswers = [TransferConflictAnswer(.replace), TransferConflictAnswer(.skip)]
        var records: [FileOperationRecord] = []
        let outcome = await perform(operation(s, [a, b, c], kind: .copy), records: &records)
        check(s.answers.conflicts.map(\.source) == [a, c], "only the conflicting items are asked about, in order")
        check(s.answers.conflicts.map(\.index) == [0, 1] && s.answers.conflicts.allSatisfy { $0.count == 2 && !$0.canMerge && $0.destination == s.dst },
              "each question says which of how many it is")
        check(read(s.dst.appendingPathComponent("a.txt")) == "A" && read(s.dst.appendingPathComponent("b.txt")) == "B" && read(s.dst.appendingPathComponent("c.txt")) == "old C",
              "Replace replaces, Skip keeps the existing item, the rest is copied")
        check(outcome?.skipped == [c], "the skipped item is reported")
    }

    // Cancel at a conflict question: nothing happens at all.
    do {
        let s = scene(); defer { s.cleanUp() }
        let a = s.src.appendingPathComponent("a.txt"), b = s.src.appendingPathComponent("b.txt")
        write(a, "A"); write(b, "B"); write(s.dst.appendingPathComponent("b.txt"), "old B")
        s.answers.conflictAnswers = [nil]
        let op = operation(s, [a, b], kind: .move)
        check(!op.prepare(), "Cancel at a conflict question stops the transfer before it starts")
        check(read(a) == "A" && !fm.fileExists(atPath: s.dst.appendingPathComponent("a.txt").path) && read(s.dst.appendingPathComponent("b.txt")) == "old B",
              "after Cancel at a question no item has moved")
        check(s.queue.openCount == 0 && s.log.entries.isEmpty, "a transfer cancelled at a question never shows in Activity or the queue")
    }

    // Apply to all: one question for all conflicts.
    do {
        let s = scene(); defer { s.cleanUp() }
        let files = ["1.txt", "2.txt", "3.txt"].map { s.src.appendingPathComponent($0) }
        for f in files { write(f, "new"); write(s.dst.appendingPathComponent(f.lastPathComponent), "old") }
        s.answers.conflictAnswers = [TransferConflictAnswer(.keepBoth, applyToAll: true)]
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, files, kind: .copy), records: &records)
        check(s.answers.conflicts.count == 1 && !s.answers.ranOut, "Apply to all answers every remaining conflict at once")
        check(names(s.dst) == ["1 copy.txt", "1.txt", "2 copy.txt", "2.txt", "3 copy.txt", "3.txt"], "Keep Both for all keeps every old item")
    }

    // Apply to all from the second question on: the first answer stays.
    do {
        let s = scene(); defer { s.cleanUp() }
        let files = ["1.txt", "2.txt", "3.txt"].map { s.src.appendingPathComponent($0) }
        for f in files { write(f, "new"); write(s.dst.appendingPathComponent(f.lastPathComponent), "old") }
        s.answers.conflictAnswers = [TransferConflictAnswer(.replace), TransferConflictAnswer(.skip, applyToAll: true)]
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, files, kind: .copy), records: &records)
        check(s.answers.conflicts.count == 2, "Apply to all on the second question asks no third")
        check(read(s.dst.appendingPathComponent("1.txt")) == "new" && read(s.dst.appendingPathComponent("2.txt")) == "old" && read(s.dst.appendingPathComponent("3.txt")) == "old",
              "an answer given before Apply to all is kept")
    }

    // Merge with Apply to all covers folders only; a file is still asked
    // about. One question for the files found in both folders.
    do {
        let s = scene(); defer { s.cleanUp() }
        let f1 = s.src.appendingPathComponent("F1", isDirectory: true), file = s.src.appendingPathComponent("note.txt"), f2 = s.src.appendingPathComponent("F2", isDirectory: true)
        write(f1.appendingPathComponent("x.txt"), "new x"); write(f1.appendingPathComponent("only-src.txt"), "s")
        write(f2.appendingPathComponent("y.txt"), "new y")
        write(file, "new note")
        write(s.dst.appendingPathComponent("F1/x.txt"), "old x"); write(s.dst.appendingPathComponent("F2/y.txt"), "old y")
        write(s.dst.appendingPathComponent("note.txt"), "old note")
        s.answers.conflictAnswers = [TransferConflictAnswer(.merge, applyToAll: true), TransferConflictAnswer(.keepBoth)]
        s.answers.mergeAnswer = .skip
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, [f1, file, f2], kind: .copy), records: &records)
        check(s.answers.conflicts.map(\.source) == [f1, file], "Merge for all: the file is still asked about, the second folder is not")
        check(s.answers.conflicts.first?.canMerge == true && s.answers.conflicts.last?.canMerge == false, "Merge is offered for the folder, not for the file")
        check(read(s.dst.appendingPathComponent("note.txt")) == "old note" && read(s.dst.appendingPathComponent("note copy.txt")) == "new note",
              "Merge for all never replaces a file on its own")
        check(s.answers.mergeQuestions.map(\.lastPathComponent) == ["x.txt"],
              "Skip for all remaining files at the first merge file asks nothing more")
        check(read(s.dst.appendingPathComponent("F1/x.txt")) == "old x" && read(s.dst.appendingPathComponent("F2/y.txt")) == "old y" && read(s.dst.appendingPathComponent("F1/only-src.txt")) == "s",
              "Skip in the merge keeps the files in both, and the rest is merged")
    }

    // Each file found in both is asked about on its own.
    do {
        let s = scene(); defer { s.cleanUp() }
        let folder = s.src.appendingPathComponent("F", isDirectory: true)
        for name in ["a.txt", "b.txt", "c.txt", "d.txt"] {
            write(folder.appendingPathComponent(name), "new " + name)
            write(s.dst.appendingPathComponent("F/" + name), "old " + name)
        }
        s.answers.conflictAnswers = [TransferConflictAnswer(.merge)]
        s.answers.mergeAnswers = [MergeFileAnswer(.replace), MergeFileAnswer(.skip), MergeFileAnswer(.keepBoth, applyToAll: true)]
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, [folder], kind: .copy), records: &records)
        let target = s.dst.appendingPathComponent("F")
        check(s.answers.mergeQuestions.count == 3, "merge files are asked one by one until Apply to all")
        let first = s.answers.mergeQuestions.first?.lastPathComponent ?? ""
        let second = s.answers.mergeQuestions.dropFirst().first?.lastPathComponent ?? ""
        check(read(target.appendingPathComponent(first)) == "new " + first, "Replace for one merge file replaces only that file")
        check(read(target.appendingPathComponent(second)) == "old " + second, "Skip for one merge file keeps only that file")
        check(names(target).count == 6, "Keep Both for the remaining files keeps both versions of the last two")
    }

    // A merge without shared files asks nothing more; Cancel at the merge
    // question stops everything.
    do {
        let s = scene(); defer { s.cleanUp() }
        let folder = s.src.appendingPathComponent("F", isDirectory: true)
        write(folder.appendingPathComponent("new.txt"), "n"); write(s.dst.appendingPathComponent("F/old.txt"), "o")
        s.answers.conflictAnswers = [TransferConflictAnswer(.merge)]
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, [folder], kind: .copy), records: &records)
        check(s.answers.mergeQuestions.isEmpty && names(s.dst.appendingPathComponent("F")) == ["new.txt", "old.txt"], "a merge without shared files asks no file question")

        write(folder.appendingPathComponent("old.txt"), "newer")
        s.answers.conflictAnswers = [TransferConflictAnswer(.merge)]
        s.answers.mergeAnswer = nil
        let op = operation(s, [folder], kind: .move)
        check(!op.prepare() && read(folder.appendingPathComponent("old.txt")) == "newer" && read(s.dst.appendingPathComponent("F/old.txt")) == "o",
              "Cancel at the merge question stops the transfer before it starts")
    }

    // Into its own folder: a copy is a duplicate without a question, a move
    // does nothing.
    do {
        let s = scene(); defer { s.cleanUp() }
        let a = s.src.appendingPathComponent("a.txt"), b = s.src.appendingPathComponent("b.txt")
        write(a, "A"); write(b, "B"); write(s.dst.appendingPathComponent("b.txt"), "old B")
        let move = operation(s, [a], to: s.src, kind: .move)
        check(!move.prepare() && s.answers.questionCount == 0, "moving items into their own folder does nothing and asks nothing")
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, [a], to: s.src, kind: .copy), records: &records)
        check(names(s.src) == ["a copy.txt", "a.txt", "b.txt"] && s.answers.questionCount == 0, "copying an item into its own folder makes “a copy” without asking")
        // Mixed: the in-place one is left out of a move, the other is asked about.
        s.answers.conflictAnswers = [TransferConflictAnswer(.skip)]
        let mixed = operation(s, [a, s.dst.appendingPathComponent("b.txt")], to: s.src, kind: .move)
        check(mixed.prepare() && mixed.pending == [s.dst.appendingPathComponent("b.txt")] && s.answers.conflicts.count == 1,
              "a move leaves out the items already there and asks about the rest")
    }

    // Same-named items from different folders in one transfer.
    do {
        let s = scene(); defer { s.cleanUp() }
        let first = s.src.appendingPathComponent("A/report.txt"), second = s.src.appendingPathComponent("B/report.txt")
        write(first, "first"); write(second, "second")
        var records: [FileOperationRecord] = []
        let moved = await perform(operation(s, [first, second], kind: .move), records: &records)
        let landed = Set(names(s.dst).compactMap { read(s.dst.appendingPathComponent($0)) })
        check(landed == ["first", "second"] && moved?.failures.isEmpty == true, "two same-named items moved together both arrive")
        check(s.answers.questionCount == 0, "two same-named items without anything in the way ask nothing")
        check(records.first?.pairs.count == 2 && Set(records.first?.pairs.map(\.target) ?? []).count == 2, "the undo record knows both targets apart")

        // With an item of that name already there: both are asked about,
        // and Keep Both keeps all three.
        write(first, "first again"); write(second, "second again")
        s.answers.conflictAnswers = [TransferConflictAnswer(.keepBoth), TransferConflictAnswer(.keepBoth)]
        _ = await perform(operation(s, [first, second], kind: .copy), records: &records)
        check(s.answers.conflicts.map(\.source) == [first, second], "each same-named item is asked about")
        let all = Set(names(s.dst).compactMap { read(s.dst.appendingPathComponent($0)) })
        check(all == ["first", "second", "first again", "second again"], "Keep Both for two same-named items keeps every version")
    }

    // A waiting transfer asks about names that appeared while it waited.
    do {
        let s = scene(sequential: true); defer { s.cleanUp() }
        let a = s.src.appendingPathComponent("a.txt"), b = s.src.appendingPathComponent("b.txt")
        write(a, "A"); write(b, "B")
        let earlier = CancellationToken()
        await s.queue.waitForTurn(earlier) {}
        let op = operation(s, [a, b], kind: .copy)
        check(op.prepare() && s.answers.questionCount == 0, "nothing in the way when the transfer is set up")
        var waited = false
        op.onWaiting = { waited = true }
        op.begin()
        var finished = false
        Task { await op.run(); finished = true }
        await settle()
        check(waited && !finished, "the transfer waits behind the earlier one")
        write(s.dst.appendingPathComponent("a.txt"), "put there meanwhile")
        s.answers.conflictAnswers = [TransferConflictAnswer(.skip)]
        s.queue.finished(earlier)
        for _ in 0..<200 where !finished { await settle() }
        check(s.answers.conflicts.map(\.source) == [a], "at its turn the transfer asks about the name that appeared")
        check(read(s.dst.appendingPathComponent("a.txt")) == "put there meanwhile" && read(s.dst.appendingPathComponent("b.txt")) == "B",
              "the item that appeared meanwhile is not replaced unasked")
    }

    // Cancel at that late question: nothing is copied, nothing is asked after.
    do {
        let s = scene(sequential: true); defer { s.cleanUp() }
        let a = s.src.appendingPathComponent("a.txt"), b = s.src.appendingPathComponent("b.txt")
        write(a, "A"); write(b, "B")
        let earlier = CancellationToken()
        await s.queue.waitForTurn(earlier) {}
        let op = operation(s, [a, b], kind: .copy)
        _ = op.prepare()
        op.begin()
        var outcome: TransferOutcome?
        Task { outcome = await op.run() }
        await settle()
        write(s.dst.appendingPathComponent("b.txt"), "meanwhile")
        s.answers.conflictAnswers = [nil]
        s.queue.finished(earlier)
        for _ in 0..<200 where outcome == nil { await settle() }
        check(outcome?.cancelled == true && outcome?.pairs.isEmpty == true, "Cancel at the late question cancels the transfer")
        check(!fm.fileExists(atPath: s.dst.appendingPathComponent("a.txt").path) && read(s.dst.appendingPathComponent("b.txt")) == "meanwhile", "after Cancel at the late question nothing was copied")
        check(s.answers.undoCopyQuestions == 0 && s.log.entries.first?.status == .cancelled && s.queue.openCount == 0,
              "a transfer cancelled before it began asks nothing more and ends as cancelled")
    }

    // A move cancelled halfway, then undone: everything is back.
    do {
        let s = scene(); defer { s.cleanUp() }
        let files = ["1.txt", "2.txt", "3.txt"].map { s.src.appendingPathComponent($0) }
        for f in files { write(f, f.lastPathComponent) }
        s.answers.undoMoveAnswer = true
        var records: [FileOperationRecord] = []
        let outcome = await perform(operation(s, files, kind: .move, execute: cancellingAfterFirstItem()), records: &records)
        check(outcome?.cancelled == true && outcome?.pairs.count == 1, "the move is cancelled after its first item")
        check(s.answers.undoMoveQuestions == 1, "a cancelled move asks whether to undo it")
        check(names(s.src) == ["1.txt", "2.txt", "3.txt"] && names(s.dst).isEmpty, "undoing a cancelled move puts everything back")
        check(records.isEmpty && s.log.entries.first?.status == .cancelled, "an undone move leaves no undo record and ends as cancelled")
    }

    // A move cancelled halfway and kept: the moved item can be undone later.
    do {
        let s = scene(); defer { s.cleanUp() }
        let files = ["1.txt", "2.txt"].map { s.src.appendingPathComponent($0) }
        for f in files { write(f, f.lastPathComponent) }
        s.answers.undoMoveAnswer = false
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, files, kind: .move, execute: cancellingAfterFirstItem()), records: &records)
        check(names(s.dst) == ["1.txt"] && names(s.src) == ["2.txt"], "keeping a cancelled move keeps what moved")
        check(records.count == 1 && records[0].kind == .move && records[0].pairs.count == 1, "the kept part of a move can be undone")
        check(s.answers.undoCopyQuestions == 0, "a move never asks the copy question")
    }

    // A copy cancelled halfway, taken back.
    do {
        let s = scene(); defer { s.cleanUp() }
        let files = ["1.txt", "2.txt"].map { s.src.appendingPathComponent($0) }
        for f in files { write(f, f.lastPathComponent) }
        s.answers.undoCopyAnswer = true
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, files, kind: .copy, execute: cancellingAfterFirstItem()), records: &records)
        check(s.answers.undoCopyQuestions == 1 && s.answers.undoMoveQuestions == 0, "a cancelled copy asks whether to take it back")
        check(names(s.dst).isEmpty && names(s.src) == ["1.txt", "2.txt"] && records.isEmpty, "taking back a cancelled copy removes what was copied")
    }

    // A folder copy cancelled inside, kept: "… (incomplete)", and undo
    // knows about it.
    func partialCopyChecks(withFileFirst: Bool) -> Int {
        // How many cancellation checks a full copy of the folder takes.
        let s = scene(); defer { s.cleanUp() }
        let done = s.src.appendingPathComponent("done.txt")
        write(done, "done")
        let folder = s.src.appendingPathComponent("Photos", isDirectory: true)
        for n in 1...3 { write(folder.appendingPathComponent("\(n).txt"), "\(n)") }
        let counter = Flag()
        let plan = TransferPlanner().plan(sources: withFileFirst ? [done, folder] : [folder], to: s.dst, kind: .copy, policy: .replace)
        _ = TransferExecutor().execute(plan, kind: .copy, isCancelled: { counter.tick(limit: .max) })
        return counter.count
    }
    let fullFolderChecks = partialCopyChecks(withFileFirst: false)
    do {
        let s = scene(); defer { s.cleanUp() }
        let folder = s.src.appendingPathComponent("Photos", isDirectory: true)
        for n in 1...3 { write(folder.appendingPathComponent("\(n).txt"), "\(n)") }
        s.answers.undoCopyAnswer = false
        var records: [FileOperationRecord] = []
        let outcome = await perform(operation(s, [folder], kind: .copy, execute: cancellingAfter(checks: fullFolderChecks - 3)), records: &records)
        check(outcome?.partial != nil && s.answers.undoCopyQuestions == 1, "a folder copy cancelled inside asks what to do with the finished part")
        check(names(s.dst) == ["Photos (incomplete)"], "the kept unfinished folder is named “… (incomplete)”")
        check(records.first?.pairs.last?.target.lastPathComponent == "Photos (incomplete)" && records.first?.pairs.last?.source == folder,
              "undo knows about the unfinished folder")
    }

    // Quitting during a transfer: no questions, finished items stay, the
    // unfinished folder is dropped; the queue ends its quitting state.
    do {
        let s = scene(); defer { s.cleanUp() }
        let done = s.src.appendingPathComponent("done.txt")
        let folder = s.src.appendingPathComponent("Photos", isDirectory: true)
        write(done, "done")
        for n in 1...3 { write(folder.appendingPathComponent("\(n).txt"), "\(n)") }
        let queue = s.queue
        // The quit comes while the transfer runs: it finds the token open.
        let execute = cancellingAfter(checks: partialCopyChecks(withFileFirst: true) - 3, then: { await MainActor.run { queue.cancelAllForQuit() } })
        s.answers.undoCopyAnswer = true
        var records: [FileOperationRecord] = []
        var terminated = false
        queue.onAllClosed = { terminated = true }
        let outcome = await perform(operation(s, [done, folder], kind: .copy, execute: execute), records: &records)
        check(outcome?.cancelled == true && outcome?.pairs.count == 1 && outcome?.partial != nil, "the quit cancels the copy inside the folder")
        check(s.answers.questionCount == 0 && s.answers.notices.isEmpty, "a transfer cancelled for a quit asks nothing")
        check(names(s.dst) == ["done.txt"], "on a quit the finished item stays and the unfinished folder is dropped")
        check(records.count == 1 && records[0].pairs.map(\.target.lastPathComponent) == ["done.txt"], "on a quit the finished item can still be undone")
        check(terminated && !queue.isQuitting && queue.openCount == 0, "the quit follows once the transfer has cleaned up")
    }

    // Undo brings back what a copy replaced (through the real Trash).
    do {
        TransferExecutor.trashesReplacedItems = true
        defer { TransferExecutor.trashesReplacedItems = false }
        let s = scene(); defer { s.cleanUp() }
        let a = s.src.appendingPathComponent("a.txt")
        write(a, "new"); write(s.dst.appendingPathComponent("a.txt"), "original")
        s.answers.conflictAnswers = [TransferConflictAnswer(.replace)]
        var records: [FileOperationRecord] = []
        _ = await perform(operation(s, [a], kind: .copy), records: &records)
        check(read(s.dst.appendingPathComponent("a.txt")) == "new", "Replace puts the new file in place")
        check(records.first?.replaced.map(\.source) == [s.dst.appendingPathComponent("a.txt")], "the undo record remembers what was replaced")
        if let record = records.first {
            let undone = try? await OperationUndo().perform(record, forward: false)
            check(read(s.dst.appendingPathComponent("a.txt")) == "original", "undo brings the replaced file back")
            for pair in undone?.pairs ?? [] { try? fm.removeItem(at: pair.target) }
        }
    }

    // A failure is told once the transfer has run; a cancel is not.
    do {
        let s = scene(); defer { s.cleanUp() }
        let missing = s.src.appendingPathComponent("gone.txt"), a = s.src.appendingPathComponent("a.txt")
        write(a, "A")
        var records: [FileOperationRecord] = []
        let outcome = await perform(operation(s, [missing, a], kind: .copy), records: &records)
        check(outcome?.failures.count == 1, "a missing source fails")
        if case .transferFailed(let count, let name, _)? = s.answers.notices.first {
            check(count == 1 && name == "gone.txt", "the failure names the item and the count")
        } else {
            check(false, "a failed transfer tells the user")
        }
        check(s.log.entries.first?.status == .failed && records.first?.pairs.count == 1, "a partly failed transfer ends as failed and keeps what worked for undo")
    }
}
