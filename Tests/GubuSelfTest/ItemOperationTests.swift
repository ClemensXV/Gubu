import Foundation
import GubuCore

// Trash, rename, new folder, duplicate and extract.

@MainActor
func runItemOperationBuildingBlockTests() async {
    let fm = FileManager.default
    let local = LocalFileProvider()
    do {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("a.txt"), b = root.appendingPathComponent("b.txt")
        try Data("A".utf8).write(to: a); try Data("B".utf8).write(to: b)

        // A local rename never writes over another item; the remote one
        // needs its own check for that.
        do {
            try await local.move(a, to: b)
            check(false, "a local rename onto an existing name fails")
        } catch {
            check((try? String(contentsOf: b, encoding: .utf8)) == "B" && fm.fileExists(atPath: a.path), "a refused rename leaves both items alone")
        }
        // A case-only rename works locally.
        let upper = root.appendingPathComponent("A.txt")
        try await local.move(a, to: upper)
        check(((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).contains("A.txt"), "a local rename can change only the case")
        try await local.move(upper, to: a)

        // Copy and new folder refuse an existing name, too.
        do { try await local.copy(a, to: b); check(false, "a local copy onto an existing name fails") } catch {
            check((try? String(contentsOf: b, encoding: .utf8)) == "B", "a refused copy leaves the existing item")
        }
        let folder = root.appendingPathComponent("F", isDirectory: true)
        try await local.createDirectory(at: folder)
        do { try await local.createDirectory(at: folder); check(false, "a new folder onto an existing name fails") } catch {
            check(fm.fileExists(atPath: folder.path), "a refused new folder leaves the existing one")
        }

        // Duplicate names: "a copy.txt", then "a copy 2.txt"; folders too.
        check(FileTransfer.uniqueDestination(for: a).lastPathComponent == "a copy.txt", "the first duplicate is “a copy”")
        try Data("c".utf8).write(to: root.appendingPathComponent("a copy.txt"))
        check(FileTransfer.uniqueDestination(for: a).lastPathComponent == "a copy 2.txt", "the next duplicate is “a copy 2”")
        check(FileTransfer.uniqueDestination(for: folder).lastPathComponent == "F copy", "a folder's duplicate is “F copy”")
    } catch {
        failures += 1
        print("FAIL item operation building blocks: \(error)")
    }
}

/// Answers trash, delete, rename and new folder from a script.
@MainActor
final class ScriptedItemAnswers: ItemOperationQuestions {
    var trashAnswer = true
    /// The third answer to the Trash question: delete at once.
    var trashChoiceAnswer: TrashChoice?
    var immediateAnswer = true
    var permanentAnswers: [Bool] = []
    var remoteDeleteAnswer = true
    var folderName: String? = "untitled folder"
    var newNameAnswer: String?

    private(set) var asked: [String] = []
    private(set) var errors: [String] = []
    private(set) var notices: [OperationNotice] = []

    func confirmTrash(_ items: [FileItem]) -> Bool { asked.append("trash \(items.map(\.name))"); return trashAnswer }
    func trashChoice(_ items: [FileItem]) -> TrashChoice {
        guard let trashChoiceAnswer else { return confirmTrash(items) ? .trash : .cancel }
        asked.append("trash \(items.map(\.name))")
        return trashChoiceAnswer
    }
    func confirmDeleteImmediately(_ items: [FileItem]) -> Bool { asked.append("immediately \(items.map(\.name))"); return immediateAnswer }
    func confirmPermanentDelete(_ items: [FileItem]) -> Bool {
        asked.append("permanent \(items.map(\.name))")
        return permanentAnswers.isEmpty ? false : permanentAnswers.removeFirst()
    }
    func confirmRemoteDelete(_ items: [FileItem]) -> Bool { asked.append("remote \(items.map(\.name))"); return remoteDeleteAnswer }
    func newFolderName() -> String? { asked.append("folder name"); return folderName }
    func newName(for item: FileItem) -> String? { asked.append("rename \(item.name)"); return newNameAnswer }
    func show(_ error: Error) { errors.append(error.localizedDescription) }
    func tell(_ notice: OperationNotice) { notices.append(notice) }
}

/// A local provider with a stand-in Trash folder, volumes without a Trash,
/// failing items, and a server's habit of renaming over existing items.
final class FakeProvider: FileProvider, @unchecked Sendable {
    let identifier = "fake"
    let displayName = "Fake"
    private let local = LocalFileProvider()
    let trashFolder: URL
    var withoutTrash: Set<String> = []
    var failing: Set<String> = []
    /// Renames like a server: over an existing item, without a word.
    var renamesOver = false

    init(trashFolder: URL) {
        self.trashFolder = trashFolder
        try? FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
    }

    private func checkFailing(_ url: URL) throws {
        if failing.contains(url.lastPathComponent) { throw FileProviderError.permissionDenied(url) }
    }
    func list(_ directory: URL, options: ListOptions) async throws -> [FileItem] { try await local.list(directory, options: options) }
    func metadata(for url: URL) async throws -> FileItem { try await local.metadata(for: url) }
    func createDirectory(at url: URL) async throws { try checkFailing(url); try await local.createDirectory(at: url) }
    func move(_ source: URL, to destination: URL) async throws {
        try checkFailing(source)
        if renamesOver, source.path.lowercased() != destination.path.lowercased(),
           FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try await local.move(source, to: destination)
    }
    func copy(_ source: URL, to destination: URL) async throws { try checkFailing(source); try await local.copy(source, to: destination) }
    func delete(_ url: URL) async throws { try checkFailing(url); try await local.delete(url) }
    func trash(_ url: URL) async throws -> URL {
        try checkFailing(url)
        if withoutTrash.contains(url.lastPathComponent) { throw FileProviderError.noTrash(url) }
        let target = FileTransfer.uniqueDestination(for: trashFolder.appendingPathComponent(url.lastPathComponent))
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
    func isDirectory(_ url: URL) async -> Bool { await local.isDirectory(url) }
}

@MainActor
func runItemOperationTests() async {
    let fm = FileManager.default
    func write(_ url: URL, _ text: String) {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func names(_ folder: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    func fileItem(_ url: URL) -> FileItem {
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)
        return FileItem(url: url, name: url.lastPathComponent, isDirectory: isDir.boolValue, size: 0)
    }

    guard let root = try? makeRoot() else { check(false, "a scratch folder for item operations"); return }
    defer { try? fm.removeItem(at: root) }
    var n = 0
    /// A fresh folder with the given files, and a fake provider next to it.
    func setUp(_ files: [String]) -> (URL, FakeProvider, ScriptedItemAnswers, ActivityLog) {
        n += 1
        let dir = root.appendingPathComponent("case\(n)", isDirectory: true)
        for name in files { write(dir.appendingPathComponent(name), name) }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, FakeProvider(trashFolder: root.appendingPathComponent("trash\(n)")), ScriptedItemAnswers(), ActivityLog())
    }

    // MARK: Trash

    // No: nothing happens.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt"])
        answers.trashAnswer = false
        let op = TrashOperation(items: [fileItem(dir.appendingPathComponent("a.txt"))], questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log)
        check(!op.prepare() && names(dir) == ["a.txt"] && log.entries.isEmpty, "saying no to the Trash question leaves everything")
        check(answers.asked == ["trash [\"a.txt\"]"], "a volume with a Trash asks the Trash question")
    }
    // Yes: trashed, undo record, Activity completed.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt"])
        let op = TrashOperation(items: ["a.txt", "b.txt"].map { fileItem(dir.appendingPathComponent($0)) }, questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        check(op.prepare(), "yes to the Trash question goes ahead")
        await op.run()
        check(names(dir).isEmpty && names(provider.trashFolder) == ["a.txt", "b.txt"], "both items are in the Trash")
        check(records.count == 1 && records[0].kind == .trash && records[0].pairs.map(\.target.lastPathComponent) == ["a.txt", "b.txt"], "trashing leaves an undo record with the Trash places")
        check(log.entries.first?.status == .completed && log.entries.first?.detail == "2 items", "trashing is completed in Activity")
    }
    // Delete Immediately as the answer to the Trash question: deleted,
    // not trashed, nothing to undo.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt"])
        answers.trashChoiceAnswer = .deleteImmediately
        let op = TrashOperation(items: [fileItem(dir.appendingPathComponent("a.txt"))], questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        check(op.prepare(), "Delete Immediately in the Trash question goes ahead")
        await op.run()
        check(answers.asked == ["trash [\"a.txt\"]"], "it is one question, with no second one after it")
        check(names(dir) == ["b.txt"] && names(provider.trashFolder).isEmpty, "the item is deleted, not in the Trash")
        check(records.isEmpty && log.entries.first?.status == .completed && log.entries.first?.title == "Delete “a.txt”", "it leaves no undo record and says Delete in Activity")
    }
    // The command Delete Immediately asks its own question.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt"])
        let items = ["a.txt", "b.txt"].map { fileItem(dir.appendingPathComponent($0)) }
        answers.immediateAnswer = false
        check(!TrashOperation(items: items, immediately: true, questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log).prepare()
              && names(dir) == ["a.txt", "b.txt"] && log.entries.isEmpty, "no to Delete Immediately keeps everything")
        answers.immediateAnswer = true
        let op = TrashOperation(items: items, immediately: true, questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log)
        check(op.prepare(), "yes to Delete Immediately goes ahead")
        await op.run()
        check(answers.asked == ["immediately [\"a.txt\", \"b.txt\"]", "immediately [\"a.txt\", \"b.txt\"]"], "it never asks the Trash question")
        check(names(dir).isEmpty && names(provider.trashFolder).isEmpty && log.entries.first?.title == "Delete 2 items", "both items are deleted for good")
    }
    // A volume without a Trash: one question, for deleting for good, then deleted.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt"])
        provider.withoutTrash = ["a.txt", "b.txt"]
        answers.permanentAnswers = [true]
        let op = TrashOperation(items: ["a.txt", "b.txt"].map { fileItem(dir.appendingPathComponent($0)) }, questions: answers, provider: provider, volumeHasTrash: { _ in false }, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        check(op.prepare(), "yes to deleting for good goes ahead")
        await op.run()
        check(answers.asked == ["permanent [\"a.txt\", \"b.txt\"]"], "without a Trash it asks once, and only about deleting for good")
        check(names(dir).isEmpty && names(provider.trashFolder).isEmpty, "without a Trash the items are deleted")
        check(records.isEmpty && answers.errors.isEmpty, "deleting for good leaves no undo record and no error")
    }
    // ... and no to that: nothing happens.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt"])
        answers.permanentAnswers = [false]
        let op = TrashOperation(items: [fileItem(dir.appendingPathComponent("a.txt"))], questions: answers, provider: provider, volumeHasTrash: { _ in false }, activity: log)
        check(!op.prepare() && names(dir) == ["a.txt"], "no to deleting for good keeps the item")
    }
    // The Trash was expected but one item turns out to have none: asked
    // about that one only, after the others are trashed.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt", "c.txt"])
        provider.withoutTrash = ["b.txt"]
        answers.permanentAnswers = [false]
        let op = TrashOperation(items: ["a.txt", "b.txt", "c.txt"].map { fileItem(dir.appendingPathComponent($0)) }, questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        _ = op.prepare()
        await op.run()
        check(answers.asked == ["trash [\"a.txt\", \"b.txt\", \"c.txt\"]", "permanent [\"b.txt\"]"], "an item that turns out to have no Trash is asked about on its own")
        check(names(dir) == ["b.txt"] && records.first?.pairs.count == 2, "no to that keeps it; the others are trashed and can be undone")
        answers.permanentAnswers = [true]
        let again = TrashOperation(items: [fileItem(dir.appendingPathComponent("b.txt"))], questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log)
        _ = again.prepare()
        await again.run()
        check(names(dir).isEmpty, "yes to that deletes it")
    }
    // A failing item: its error is shown, the rest goes on.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt"])
        provider.failing = ["a.txt"]
        let op = TrashOperation(items: ["a.txt", "b.txt"].map { fileItem(dir.appendingPathComponent($0)) }, questions: answers, provider: provider, volumeHasTrash: { _ in true }, activity: log)
        _ = op.prepare()
        await op.run()
        check(answers.errors.count == 1 && names(dir) == ["a.txt"], "a failing item shows its error and the rest is trashed")
        check(log.entries.first?.status == .failed && log.entries.first?.message?.hasPrefix("a.txt: ") == true, "a partly failed trash ends as failed in Activity")
    }

    // MARK: Deleting on a server

    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt", "c.txt"])
        answers.remoteDeleteAnswer = false
        let no = RemoteDeleteOperation(items: [fileItem(dir.appendingPathComponent("a.txt"))], in: dir, provider: provider, questions: answers, activity: log)
        check(!no.prepare() && names(dir) == ["a.txt", "b.txt", "c.txt"] && log.entries.isEmpty, "no to deleting on a server keeps the item")
        answers.remoteDeleteAnswer = true
        provider.failing = ["b.txt"]
        let op = RemoteDeleteOperation(items: ["a.txt", "b.txt", "c.txt"].map { fileItem(dir.appendingPathComponent($0)) }, in: dir, provider: provider, questions: answers, activity: log)
        check(op.prepare(), "yes to deleting on a server goes ahead")
        await op.run()
        check(names(dir) == ["b.txt"], "deleting on a server goes on past a failing item")
        if case .deleteFailed(let count, let name, _)? = answers.notices.first {
            check(count == 1 && name == "b.txt", "a failed server delete names the item")
        } else {
            check(false, "a failed server delete tells the user")
        }
        check(log.entries.first?.status == .failed, "a partly failed server delete ends as failed")
    }

    // MARK: Rename

    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt"])
        let item = fileItem(dir.appendingPathComponent("a.txt"))
        answers.newNameAnswer = nil
        check(!RenameOperation(item: item, provider: provider, isRemote: false, questions: answers, activity: log).prepare(), "Cancel in the rename dialog does nothing")
        answers.newNameAnswer = "  a.txt \n"
        check(!RenameOperation(item: item, provider: provider, isRemote: false, questions: answers, activity: log).prepare(), "the same name, with spaces around it, does nothing")
        answers.newNameAnswer = "   "
        check(!RenameOperation(item: item, provider: provider, isRemote: false, questions: answers, activity: log).prepare() && log.entries.isEmpty, "an empty name does nothing")

        answers.newNameAnswer = " c.txt "
        let op = RenameOperation(item: item, provider: provider, isRemote: false, questions: answers, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        check(op.prepare(), "a new name goes ahead")
        let renamed = await op.run()
        check(renamed && names(dir) == ["b.txt", "c.txt"], "the name is trimmed and the item renamed")
        check(records.first == FileOperationRecord(kind: .rename, pairs: [.init(source: dir.appendingPathComponent("a.txt"), target: dir.appendingPathComponent("c.txt"))]), "a local rename can be undone")

        // Onto an existing name locally: refused, shown, nothing changed.
        answers.newNameAnswer = "b.txt"
        let taken = RenameOperation(item: fileItem(dir.appendingPathComponent("c.txt")), provider: provider, isRemote: false, questions: answers, activity: log)
        _ = taken.prepare()
        let refused = await taken.run()
        check(!refused && answers.errors.count == 1 && read(dir.appendingPathComponent("b.txt")) == "b.txt", "a local rename onto an existing name is refused and shown")
        check(log.entries.first?.status == .failed, "a refused rename ends as failed in Activity")
    }
    // On a server, which would rename over an existing item: refused first.
    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "b.txt"])
        provider.renamesOver = true
        answers.newNameAnswer = "b.txt"
        let op = RenameOperation(item: fileItem(dir.appendingPathComponent("a.txt")), provider: provider, isRemote: true, questions: answers, activity: log)
        _ = op.prepare()
        let renamed = await op.run()
        check(!renamed && read(dir.appendingPathComponent("b.txt")) == "b.txt" && read(dir.appendingPathComponent("a.txt")) == "a.txt", "a server rename onto an existing name is refused before it can replace it")
        check(answers.errors.first == FileProviderError.alreadyExists(dir.appendingPathComponent("b.txt")).localizedDescription, "the refusal says the name is taken")
        // Case only: allowed (the server sees the same item), no undo record.
        answers.newNameAnswer = "A.txt"
        let caseOnly = RenameOperation(item: fileItem(dir.appendingPathComponent("a.txt")), provider: provider, isRemote: true, questions: answers, activity: log)
        var records: [FileOperationRecord] = []
        caseOnly.onRecord = { records.append($0) }
        _ = caseOnly.prepare()
        let done = await caseOnly.run()
        check(done && names(dir).contains("A.txt") && records.isEmpty, "a case-only server rename goes ahead and is not undoable")
    }

    // MARK: New folder

    do {
        let (dir, provider, answers, log) = setUp([])
        answers.folderName = nil
        check(!NewFolderOperation(in: dir, provider: provider, isRemote: false, questions: answers, activity: log).prepare(), "Cancel in the new folder dialog does nothing")
        answers.folderName = " \n"
        check(!NewFolderOperation(in: dir, provider: provider, isRemote: false, questions: answers, activity: log).prepare() && log.entries.isEmpty, "an empty folder name does nothing")
        answers.folderName = " Projects "
        let op = NewFolderOperation(in: dir, provider: provider, isRemote: false, questions: answers, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        _ = op.prepare()
        let made = await op.run()
        check(made && names(dir) == ["Projects"] && records.first?.kind == .createDirectory, "a new local folder is made under the trimmed name and can be undone")
        let again = NewFolderOperation(in: dir, provider: provider, isRemote: true, questions: answers, activity: log)
        var remoteRecords: [FileOperationRecord] = []
        again.onRecord = { remoteRecords.append($0) }
        _ = again.prepare()
        let second = await again.run()
        check(!second && answers.errors.count == 1 && log.entries.first?.status == .failed, "a folder name that is taken is shown as an error")
        check(remoteRecords.isEmpty, "a folder on a server is never undoable")
    }

    // MARK: Duplicate

    do {
        let (dir, provider, answers, log) = setUp(["a.txt", "a copy.txt", "b.txt"])
        provider.failing = ["b.txt"]
        let op = DuplicateOperation(items: ["a.txt", "b.txt"].map { fileItem(dir.appendingPathComponent($0)) }, questions: answers, provider: provider, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        op.begin()
        check(op.planned.map(\.target.lastPathComponent) == ["a copy 2.txt", "b copy.txt"], "duplicate names are settled before copying")
        await op.run()
        check(names(dir) == ["a copy 2.txt", "a copy.txt", "a.txt", "b.txt"] && read(dir.appendingPathComponent("a copy 2.txt")) == "a.txt", "each item is copied next to itself")
        check(answers.errors.count == 1 && records.first?.pairs.count == 1, "a failing item is shown; what was copied can be undone")
        check(log.entries.first?.status == .failed && log.entries.first?.detail == "2 items in place", "Activity shows a partly failed duplicate")
    }

    // MARK: Extract from an open archive

    do {
        let (dir, _, answers, log) = setUp([])
        let content = dir.appendingPathComponent("content", isDirectory: true)
        write(content.appendingPathComponent("one.txt"), "1")
        write(content.appendingPathComponent("two.txt"), "2")
        let zip = dir.appendingPathComponent("pack.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = content
        process.arguments = ["-q", zip.path, "one.txt", "two.txt"]
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        let reader = try ArchiveReader(url: zip)
        let archive = ArchiveFileProvider(reader: reader, entries: try await reader.entries())
        let entries = try await archive.list(archive.root)
        let out = dir.appendingPathComponent("out", isDirectory: true)
        write(out.appendingPathComponent("one.txt"), "already here")
        let op = ArchiveEntryExtraction(items: entries.sorted { $0.name < $1.name }, from: archive, to: out, questions: answers, activity: log)
        var records: [FileOperationRecord] = []
        op.onRecord = { records.append($0) }
        op.begin()
        await op.run()
        check(names(out) == ["one copy.txt", "one.txt", "two.txt"] && read(out.appendingPathComponent("one.txt")) == "already here", "extracting never replaces an item, it takes a “copy” name")
        check(read(out.appendingPathComponent("one copy.txt")) == "1" && records.first?.pairs.count == 2, "extracted items can be undone")
        check(answers.notices.isEmpty && log.entries.first?.status == .completed && log.entries.first?.title.contains("2") == true, "a clean extraction is completed in Activity")

        // Into something that is not a folder: each item fails, told once.
        let gone = ArchiveEntryExtraction(items: entries, from: archive, to: zip, questions: answers, activity: log)
        gone.begin()
        await gone.run()
        if case .extractFailed(let count, _, _)? = answers.notices.first {
            check(count == 2, "a failed extraction counts the failed items")
        } else {
            check(false, "a failed extraction tells the user")
        }
    } catch {
        failures += 1
        print("FAIL archive extraction operation: \(error)")
    }

    // MARK: Extract a whole archive file

    do {
        let log = ActivityLog()
        let archive = root.appendingPathComponent("photos.zip")
        let ok = WholeArchiveExtraction(archive: archive, activity: log, work: { archive.deletingPathExtension() })
        ok.begin()
        let none = await ok.run()
        check(none == nil && log.entries.first?.status == .completed && log.entries.first?.detail == root.path, "a whole-archive extraction that works is completed")
        let bad = WholeArchiveExtraction(archive: archive, activity: log, work: { throw FileProviderError.notFound(archive) })
        bad.begin()
        let error = await bad.run()
        check(error != nil && log.entries.first?.status == .failed, "a whole-archive extraction that fails returns the error and ends as failed")
    }
}

// MARK: - Drop rules for panes

@MainActor
func runDropRuleTests() {
    let folder = URL(fileURLWithPath: "/tmp/gubu-drop/Folder", isDirectory: true)
    let inside = folder.appendingPathComponent("a.txt")
    let elsewhere = URL(fileURLWithPath: "/tmp/gubu-drop/Other/b.txt")
    check(DropRules.allAlreadyIn([inside], folder), "moving an item into the folder it is in does nothing")
    check(!DropRules.allAlreadyIn([inside, elsewhere], folder), "a drop with one item from elsewhere is a real move")
    check(DropRules.notAlreadyIn([inside, elsewhere], folder) == [elsewhere], "only items from elsewhere move")
    check(DropRules.notAlreadyIn([URL(fileURLWithPath: "/tmp/gubu-drop/Folder/./c.txt")], folder).isEmpty, "a path with ./ still counts as already there")

    let sub = folder.appendingPathComponent("Sub", isDirectory: true)
    check(DropRules.canDrop([elsewhere], intoFolder: folder), "a folder takes items from elsewhere")
    check(!DropRules.canDrop([folder], intoFolder: folder), "a folder cannot be dropped into itself")
    check(!DropRules.canDrop([folder], intoFolder: sub), "a folder cannot be dropped into its own subfolder")
    check(DropRules.canDrop([URL(fileURLWithPath: "/tmp/gubu-drop/Fold")], intoFolder: folder), "a folder whose name only starts the same is no parent")
}
