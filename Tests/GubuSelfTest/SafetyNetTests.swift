import Foundation
import GubuCore

// Safety Net: folder snapshots as APFS clones, putting a folder back,
// telling empty steps apart, and the folders it refuses.

private func write(_ text: String, _ url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data(text.utf8).write(to: url)
}

private func read(_ url: URL) -> String? {
    (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
}

private func inode(_ url: URL) -> ino_t {
    var info = stat()
    return lstat(url.path, &info) == 0 ? info.st_ino : 0
}

/// Everything below `root` as "path: contents" (folders as "path/"), sorted.
private func treeText(_ root: URL) -> [String] {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(atPath: root.path) else { return [] }
    var lines: [String] = []
    while let relative = enumerator.nextObject() as? String {
        let url = root.appendingPathComponent(relative)
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if values?.isSymbolicLink == true {
            lines.append(relative + " -> " + ((try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? "?"))
        } else if values?.isDirectory == true {
            lines.append(relative + "/")
        } else {
            lines.append(relative + ": " + (read(url) ?? "?"))
        }
    }
    return lines.sorted()
}

private func makePhotoFolder(_ root: URL) -> URL {
    let folder = root.appendingPathComponent("Photos", isDirectory: true)
    write("one", folder.appendingPathComponent("IMG_0001.jpg"))
    write("two", folder.appendingPathComponent("IMG_0002.jpg"))
    write("three", folder.appendingPathComponent("IMG_0003.jpg"))
    write("hidden", folder.appendingPathComponent(".hidden"))
    write("nested", folder.appendingPathComponent("2024/Summer/beach.jpg"))
    write("winter", folder.appendingPathComponent("2024/Winter/snow.jpg"))
    write("ref", folder.appendingPathComponent(".git/HEAD"))
    try? FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "IMG_0001.jpg")
    return folder
}

/// Waits up to `seconds` for `flag` to turn true.
private func waitFor(_ flag: ValueBox<Bool>, seconds: Double) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if flag.value { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return flag.value
}

@MainActor
func runSafetyNetTests() async {
    let fm = FileManager.default
    guard let root = try? makeRoot() else {
        check(false, "Safety Net: temporary folder")
        return
    }
    defer { try? fm.removeItem(at: root) }

    // MARK: Which folders

    check(SafetyNet.fileSystemRefusal(type: "apfs", isLocal: true) == nil, "Safety Net: local APFS is accepted")
    check(SafetyNet.fileSystemRefusal(type: "hfs", isLocal: true) == .notAPFS("hfs"), "Safety Net: HFS+ is refused")
    check(SafetyNet.fileSystemRefusal(type: "exfat", isLocal: true) == .notAPFS("exfat"), "Safety Net: exFAT is refused")
    check(SafetyNet.fileSystemRefusal(type: "apfs", isLocal: false) == .notLocal, "Safety Net: a network volume is refused")
    check(SafetyNet.fileSystemRefusal(type: "smbfs", isLocal: false) == .notLocal, "Safety Net: SMB is refused")
    check(SafetyNet.volumeRefusal(for: root) == nil, "Safety Net: the temporary folder (internal APFS disk) is accepted")
    check(SafetyNet.volumeRefusal(for: root.appendingPathComponent("missing")) == .notAFolder, "Safety Net: a missing folder is refused")
    check(SafetyNet.volumeRefusal(for: URL(string: "sftp://example.com/home")!) == .notAFolder, "Safety Net: a server URL is refused")
    let home = NSHomeDirectory()
    check(SafetyNet.volumeRefusal(for: URL(fileURLWithPath: home + "/Library/CloudStorage/Dropbox/Photos")) != nil, "Safety Net: a cloud folder is refused")
    for refusal in [SafetyNet.Refusal.notLocal, .cloud, .notAPFS("hfs"), .tooManyItems(20_000), .noSnapshotPlace, .notAFolder] {
        check(!(refusal.errorDescription ?? "").isEmpty, "Safety Net: refusal \(refusal) explains itself")
    }

    // The item limit counts subfolders and their files.
    let counted = root.appendingPathComponent("Counted", isDirectory: true)
    for index in 0..<10 { write("x", counted.appendingPathComponent("sub/file\(index).txt")) }
    for index in 0..<19 { write("x", counted.appendingPathComponent("top\(index).txt")) }
    check(SafetyNet.itemCount(of: counted, upTo: 1_000) == 30, "Safety Net: 30 items counted, subfolder included (\(SafetyNet.itemCount(of: counted, upTo: 1_000)))")
    check(SafetyNet.itemCount(of: counted, upTo: 5) == 6, "Safety Net: counting stops after the limit")
    check(SafetyNet.refusal(for: counted, limit: 29) == .tooManyItems(29), "Safety Net: a folder over the limit is refused")
    check(SafetyNet.refusal(for: counted, limit: 30) == nil, "Safety Net: a folder at the limit is accepted")
    check(SafetyNet.itemLimit == 20_000, "Safety Net: the limit is 20 000 items")

    // A volume formatted as HFS+, made for the run.
    let image = root.appendingPathComponent("hfs.sparseimage")
    let mount = root.appendingPathComponent("hfs-mount", isDirectory: true)
    func tool(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
    if tool(["create", "-size", "8m", "-fs", "HFS+", "-volname", "GUBUSN", "-type", "SPARSE", "-quiet", image.deletingPathExtension().path]) == 0,
       tool(["attach", "-nobrowse", "-noverify", "-noautoopen", "-mountpoint", mount.path, "-quiet", image.path]) == 0 {
        let inside = mount.appendingPathComponent("Folder", isDirectory: true)
        try? fm.createDirectory(at: inside, withIntermediateDirectories: true)
        check(SafetyNet.volumeRefusal(for: inside) == .notAPFS("hfs"), "Safety Net: a folder on an HFS+ volume is refused (\(String(describing: SafetyNet.volumeRefusal(for: inside))))")
        _ = tool(["detach", mount.path, "-force", "-quiet"])
    } else {
        print("note: Safety Net HFS+ volume test skipped, hdiutil could not make the image")
    }

    // MARK: Snapshot and restore

    let folder = makePhotoFolder(root)
    let original = treeText(folder)
    let summerInode = inode(folder.appendingPathComponent("2024"))
    let started = Date()
    guard let before = try? SafetyNetSnapshot.take(of: folder) else {
        check(false, "Safety Net: a snapshot is taken")
        return
    }
    print("Safety Net: snapshot of \(original.count) items in \(String(format: "%.3f", Date().timeIntervalSince(started))) s")
    check(treeText(before.tree) == original, "Safety Net: the snapshot holds the whole tree")
    check(!before.container.path.hasPrefix(folder.path + "/"), "Safety Net: the snapshot is not inside the folder")
    let volumes = [folder, before.tree].map { (try? $0.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject }
    check(volumes[0] != nil && volumes[0] == volumes[1], "Safety Net: the snapshot is on the folder's volume")
    check(!SafetyNet.differs(folder, from: before.tree), "Safety Net: nothing changed right after the snapshot")

    // Only Git's own folder changes (as `git status` does): an empty step.
    write("ref2", folder.appendingPathComponent(".git/index"))
    check(!SafetyNet.differs(folder, from: before.tree), "Safety Net: a change inside .git alone is an empty step")

    // A batch of changes, as a script sorting photos would make.
    write("one, edited", folder.appendingPathComponent("IMG_0001.jpg"))
    try? fm.moveItem(at: folder.appendingPathComponent("IMG_0002.jpg"), to: folder.appendingPathComponent("2024/Summer/IMG_0002.jpg"))
    try? fm.moveItem(at: folder.appendingPathComponent("IMG_0003.jpg"), to: folder.appendingPathComponent("renamed.jpg"))
    try? fm.removeItem(at: folder.appendingPathComponent("2024/Winter"))
    try? fm.removeItem(at: folder.appendingPathComponent(".hidden"))
    write("new", folder.appendingPathComponent("new/added.txt"))
    try? fm.removeItem(at: folder.appendingPathComponent("link"))
    try? fm.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "renamed.jpg")
    check(SafetyNet.differs(folder, from: before.tree), "Safety Net: the changes are seen")
    let changed = treeText(folder)

    // Undo: the state now is kept for Redo first.
    guard let after = try? SafetyNetSnapshot.take(of: folder) else {
        check(false, "Safety Net: a snapshot for Redo is taken")
        return
    }
    do {
        try SafetyNet.restore(folder, from: before.tree)
    } catch {
        check(false, "Safety Net: restore throws \(error)")
    }
    check(treeText(folder).filter { !$0.hasPrefix(".git/") } == original.filter { !$0.hasPrefix(".git/") }, "Safety Net: Undo puts every file back (\(treeText(folder)))")
    check(read(folder.appendingPathComponent(".git/index")) == nil, "Safety Net: Undo puts .git back too")
    check(!SafetyNet.differs(folder, from: before.tree), "Safety Net: after Undo the folder equals the snapshot")
    check(inode(folder.appendingPathComponent("2024")) == summerInode, "Safety Net: a folder in both stays the same folder")

    // Redo.
    do {
        try SafetyNet.restore(folder, from: after.tree)
    } catch {
        check(false, "Safety Net: redo throws \(error)")
    }
    check(treeText(folder) == changed, "Safety Net: Redo brings the changes back")
    check(read(folder.appendingPathComponent("IMG_0001.jpg")) == "one, edited", "Safety Net: Redo brings the edit back")

    // An edit that keeps the size still counts.
    let same = try? SafetyNetSnapshot.take(of: folder)
    write("one, EDITED", folder.appendingPathComponent("IMG_0001.jpg"))
    if let same {
        check(SafetyNet.differs(folder, from: same.tree), "Safety Net: an edit of the same size is seen")
        try? SafetyNet.restore(folder, from: same.tree)
        check(read(folder.appendingPathComponent("IMG_0001.jpg")) == "one, edited", "Safety Net: an edit of the same size is undone")
        same.delete()
    }

    // The whole folder deleted, then undone.
    try? fm.removeItem(at: folder)
    check(SafetyNet.differs(folder, from: before.tree), "Safety Net: a deleted folder is a change")
    try? SafetyNet.restore(folder, from: before.tree)
    check(treeText(folder).filter { !$0.hasPrefix(".git/") } == original.filter { !$0.hasPrefix(".git/") }, "Safety Net: a deleted folder comes back")

    // Snapshots are deleted, also those a crash left behind.
    after.delete()
    check(!fm.fileExists(atPath: after.container.path), "Safety Net: a deleted snapshot is gone")
    SafetyNetSnapshot.deleteLeftovers()
    check(!fm.fileExists(atPath: before.container.path), "Safety Net: leftovers are deleted at start")

    // MARK: Watching for changes

    let quiet = ValueBox(false)
    let quietWatcher = SafetyNetChangeWatcher(folder: folder, since: SafetyNet.currentEventID) { quiet.value = true }
    write("git only", folder.appendingPathComponent(".git/index"))
    let quietSeen = await waitFor(quiet, seconds: 1.5)
    check(!quietSeen, "Safety Net: no change reported for a quiet folder (or .git only)")
    quietWatcher.stop()

    let seen = ValueBox(false)
    let watcher = SafetyNetChangeWatcher(folder: folder, since: SafetyNet.currentEventID) { seen.value = true }
    write("deep", folder.appendingPathComponent("2024/Summer/deep.txt"))
    let changeSeen = await waitFor(seen, seconds: 5)
    check(changeSeen, "Safety Net: a change in a subfolder is reported")
    watcher.stop()

    // MARK: History steps free their snapshots when forgotten

    let history = OperationHistory()
    history.limit = 2
    let discarded = ValueBox(0)
    func step(_ title: String, owner: AnyObject? = nil) -> HistoryStep {
        let step = HistoryStep(title: title, owner: owner.map(ObjectIdentifier.init), undo: {}, redo: {})
        step.onDiscard = { discarded.value += 1 }
        return step
    }
    history.record(step("a"))
    history.record(step("b"))
    history.record(step("c"))
    check(discarded.value == 1 && history.undoTitles == ["b", "c"], "Safety Net: a step pushed out by the limit is discarded")
    history.undo()
    history.record(step("d"))
    check(discarded.value == 2, "Safety Net: a step cleared from Redo is discarded")
    let owner = NSObject()
    history.record(step("e", owner: owner))
    check(history.undoOwner == ObjectIdentifier(owner), "Safety Net: the next step's owner is known")
    history.removeSteps(of: ObjectIdentifier(owner))
    check(discarded.value == 4 && history.undoTitles == ["d"], "Safety Net: removed steps are discarded (\(discarded.value), \(history.undoTitles))")
}
