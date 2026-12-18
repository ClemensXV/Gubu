import Foundation
import GubuCore

// Copying and moving across volume borders, as a grid: every source volume
// against every destination volume, for copy and for move. The volumes are
// small disk images made for the run (APFS, case-sensitive APFS, HFS+, exFAT,
// FAT32) plus the internal disk; `hdiutil` makes and mounts them without
// administrator rights, and they are not shown in the Finder.
//
// Run with `Scripts/volume-test.sh` (or `swift run GubuSelfTest --volumes`).
//
// The rule behind every check: nothing is lost without a word. A file is
// either at the destination, byte for byte, or the transfer said it failed
// and the source still has it.

// MARK: - Volumes

/// One volume of the grid and what its file system can keep.
struct TestVolume {
    let label: String
    let root: URL
    /// "a.txt" and "A.txt" are two files.
    var caseSensitive = false
    var keepsSymlinks = false
    var keepsPermissions = false
    /// Modification dates come back this close to what was set.
    var timeResolution: TimeInterval = 2
    /// Small images, for the test that fills a volume.
    var isImage = true
}

private func runTool(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Makes and mounts the image volumes; `detach` unmounts and removes them.
final class TestVolumes {
    private(set) var volumes: [TestVolume] = []
    private(set) var problems: [String] = []
    private let work: URL
    private var mountPoints: [URL] = []

    static let megabytes = 64

    init() {
        let fm = FileManager.default
        work = fm.temporaryDirectory.appendingPathComponent("gubu-volumes-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)

        let internalRoot = work.appendingPathComponent("internal", isDirectory: true)
        try? fm.createDirectory(at: internalRoot, withIntermediateDirectories: true)
        volumes.append(probe(TestVolume(label: "Internal", root: internalRoot.resolvingSymlinksInPath(), isImage: false)))

        // Owners are honoured where the file system has them; asking for
        // that on FAT or exFAT makes the volume unwritable.
        let formats: [(label: String, fs: String, owners: Bool)] = [
            ("APFS", "APFS", true),
            ("APFS-cs", "Case-sensitive APFS", true),
            ("HFS+", "HFS+J", true),
            ("exFAT", "ExFAT", false),
            ("FAT32", "MS-DOS FAT32", false)
        ]
        for (index, format) in formats.enumerated() {
            let image = work.appendingPathComponent("volume-\(index)")
            let mountPoint = work.appendingPathComponent("mount-\(index)", isDirectory: true)
            let created = runTool("/usr/bin/hdiutil", [
                "create", "-size", "\(Self.megabytes)m", "-fs", format.fs, "-volname", "GUBUT\(index)",
                "-type", "SPARSE", "-quiet", image.path
            ])
            guard created.status == 0 else {
                problems.append("\(format.label): the image could not be made (\(created.output.trimmingCharacters(in: .whitespacesAndNewlines)))")
                continue
            }
            let attached = runTool("/usr/bin/hdiutil", [
                "attach", image.path + ".sparseimage", "-nobrowse"]
                + (format.owners ? ["-owners", "on"] : [])
                + ["-mountpoint", mountPoint.path, "-quiet"])
            guard attached.status == 0 else {
                problems.append("\(format.label): the image could not be mounted (\(attached.output.trimmingCharacters(in: .whitespacesAndNewlines)))")
                continue
            }
            mountPoints.append(mountPoint)
            volumes.append(probe(TestVolume(label: format.label, root: mountPoint)))
        }
    }

    func detach() {
        for mountPoint in mountPoints {
            _ = runTool("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force", "-quiet"])
        }
        mountPoints = []
        try? FileManager.default.removeItem(at: work)
    }

    /// Finds out what the volume keeps by trying it.
    private func probe(_ volume: TestVolume) -> TestVolume {
        var volume = volume
        let fm = FileManager.default
        let dir = volume.root.appendingPathComponent("probe-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let lower = dir.appendingPathComponent("case.txt")
        try? Data("x".utf8).write(to: lower)
        volume.caseSensitive = !fm.fileExists(atPath: dir.appendingPathComponent("CASE.TXT").path)

        let link = dir.appendingPathComponent("link")
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: "case.txt")
        volume.keepsSymlinks = (try? fm.destinationOfSymbolicLink(atPath: link.path)) == "case.txt"

        try? fm.setAttributes([.posixPermissions: 0o741], ofItemAtPath: lower.path)
        volume.keepsPermissions = ((try? fm.attributesOfItem(atPath: lower.path))?[.posixPermissions] as? NSNumber)?.intValue == 0o741

        // An odd second and an uneven fraction, so every coarser grid shows:
        // exFAT keeps 10 ms, HFS+ whole seconds, FAT even seconds.
        let wanted = Date(timeIntervalSince1970: 1_000_000_001.123456)
        try? fm.setAttributes([.modificationDate: wanted], ofItemAtPath: lower.path)
        let got = ((try? fm.attributesOfItem(atPath: lower.path))?[.modificationDate] as? Date) ?? .distantPast
        let off = abs(got.timeIntervalSince(wanted))
        volume.timeResolution = off < 0.0005 ? 0.001 : (off < 0.01 ? 0.01 : (off < 1 ? 1 : 2))
        return volume
    }
}

// MARK: - Snapshots

/// What one file, folder or link looks like, for comparing two trees.
private struct Snapshot: Equatable {
    enum Kind: Equatable { case file, folder, link }
    var kind: Kind
    var data: Data?
    var linkTarget: String?
    var modified: Date?
    var permissions: Int?
    var tags: [String]
    var note: String?
}

private let noteAttribute = "dev.gubu.test.note"

private func setNote(_ text: String, on url: URL) {
    let bytes = Array(text.utf8)
    _ = setxattr(url.path, noteAttribute, bytes, bytes.count, 0, XATTR_NOFOLLOW)
}

private func note(of url: URL) -> String? {
    let size = getxattr(url.path, noteAttribute, nil, 0, 0, XATTR_NOFOLLOW)
    guard size > 0 else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    guard getxattr(url.path, noteAttribute, &bytes, size, 0, XATTR_NOFOLLOW) == size else { return nil }
    return String(decoding: bytes, as: UTF8.self)
}

/// Names are compared in one Unicode form: HFS+ stores "é" as two characters.
private func normalized(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }

/// Everything below `root`, by relative path. The AppleDouble files macOS
/// keeps beside files on FAT volumes ("._name") are its business, not ours.
private func snapshot(of root: URL) -> [String: Snapshot] {
    let fm = FileManager.default
    var result: [String: Snapshot] = [:]
    func visit(_ directory: URL, _ prefix: String) {
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where !name.hasPrefix("._") && name != ".DS_Store" {
            let url = directory.appendingPathComponent(name)
            let relative = normalized(prefix + name)
            guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { continue }
            let type = attributes[.type] as? FileAttributeType
            let modified = attributes[.modificationDate] as? Date
            let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
            let tags = FileTags.tags(of: url).map { "\($0.name)/\($0.color)" }
            if type == .typeSymbolicLink {
                result[relative] = Snapshot(kind: .link, linkTarget: try? fm.destinationOfSymbolicLink(atPath: url.path), tags: [])
            } else if type == .typeDirectory {
                result[relative] = Snapshot(kind: .folder, permissions: permissions, tags: tags, note: note(of: url))
                visit(url, prefix + name + "/")
            } else {
                result[relative] = Snapshot(kind: .file, data: try? Data(contentsOf: url), modified: modified,
                                            permissions: permissions, tags: tags, note: note(of: url))
            }
        }
    }
    visit(root, "")
    return result
}

/// How `actual` falls short of `expected`, given what the two volumes keep.
private func differences(
    expected: [String: Snapshot], actual: [String: Snapshot],
    from source: TestVolume, to destination: TestVolume, checkExtras: Bool = true
) -> [String] {
    var problems: [String] = []
    for (path, want) in expected.sorted(by: { $0.key < $1.key }) {
        guard let got = actual[path] else {
            problems.append("missing: \(path)")
            continue
        }
        if got.kind != want.kind { problems.append("\(path): is a \(got.kind), not a \(want.kind)"); continue }
        if got.data != want.data { problems.append("\(path): content differs (\(got.data?.count ?? -1) bytes instead of \(want.data?.count ?? -1))") }
        if got.linkTarget != want.linkTarget { problems.append("\(path): link points to \(got.linkTarget ?? "nothing")") }
        if got.tags != want.tags { problems.append("\(path): tags \(got.tags) instead of \(want.tags)") }
        if got.note != want.note { problems.append("\(path): extended attribute lost") }
        if want.kind == .file, let wanted = want.modified, let found = got.modified {
            let tolerance = max(source.timeResolution, destination.timeResolution)
            if abs(found.timeIntervalSince(wanted)) > tolerance {
                problems.append("\(path): modified \(found) instead of \(wanted)")
            }
        }
        if source.keepsPermissions, destination.keepsPermissions, want.kind == .file, got.permissions != want.permissions {
            problems.append("\(path): permissions \(String(got.permissions ?? -1, radix: 8)) instead of \(String(want.permissions ?? -1, radix: 8))")
        }
    }
    if checkExtras {
        for path in actual.keys.sorted() where expected[path] == nil {
            problems.append("unexpected: \(path)")
        }
    }
    return problems
}

/// Hidden work files a transfer must not leave behind.
private func leftovers(in root: URL) -> [String] {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(atPath: root.path) else { return [] }
    var found: [String] = []
    for case let path as String in enumerator {
        let name = (path as NSString).lastPathComponent
        if name.contains(".gubu-") { found.append(path) }
    }
    return found
}

// MARK: - Fixtures

private func write(_ url: URL, _ data: Data) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url)
}

private func write(_ url: URL, _ text: String) { write(url, Data(text.utf8)) }

/// Bytes that do not compress or repeat, the same for the same seed.
private func noise(_ count: Int, seed: UInt64) -> Data {
    var state = seed &* 6364136223846793005 &+ 1442695040888963407
    var bytes = [UInt8](repeating: 0, count: count)
    for index in 0..<count {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        bytes[index] = UInt8(truncatingIfNeeded: state >> 33)
    }
    return Data(bytes)
}

/// A folder with one of everything a copy has to carry: text, an empty
/// file, megabytes of data, names beyond ASCII, depth, an empty folder,
/// tags, an extended attribute, an old date and an executable.
private func makeTree(named name: String, in parent: URL, on volume: TestVolume) -> URL {
    let fm = FileManager.default
    let tree = parent.appendingPathComponent(name, isDirectory: true)
    write(tree.appendingPathComponent("plain.txt"), "plain text\n")
    write(tree.appendingPathComponent("empty.bin"), Data())
    write(tree.appendingPathComponent("big.bin"), noise(3 * 1024 * 1024 + 17, seed: 7))
    write(tree.appendingPathComponent("Ünïcödé – naïve café.txt"), "names beyond ASCII")
    write(tree.appendingPathComponent("日本語のファイル.txt"), "more of them")
    write(tree.appendingPathComponent("😀 party.txt"), "and an emoji")
    write(tree.appendingPathComponent("with space and.many.dots.tar.gz"), "dots")
    write(tree.appendingPathComponent("Folder/nested/deeper/deep.txt"), "deep")
    write(tree.appendingPathComponent("Folder/second.txt"), "second")
    try? fm.createDirectory(at: tree.appendingPathComponent("Folder/empty folder"), withIntermediateDirectories: true)

    let tagged = tree.appendingPathComponent("tagged.txt")
    write(tagged, "tagged")
    try? FileTags.setTags([FileTag(name: "Red", color: 6), FileTag(name: "Projekt", color: 0)], on: tagged)
    let noted = tree.appendingPathComponent("noted.txt")
    write(noted, "noted")
    setNote("kept across volumes", on: noted)

    let old = tree.appendingPathComponent("old.txt")
    write(old, "old")
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: old.path)
    let tool = tree.appendingPathComponent("tool.sh")
    write(tool, "#!/bin/sh\necho hi\n")
    if volume.keepsPermissions {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let secret = tree.appendingPathComponent("secret.txt")
        write(secret, "owner only")
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secret.path)
    }
    return tree
}

// MARK: - The grid

@MainActor
private final class GridCell {
    var problems: [String] = []
    var scenarios = 0
    func note(_ scenario: String, _ found: [String]) {
        scenarios += 1
        problems += found.map { "\(scenario): \($0)" }
    }
}

/// Whether a reported failure covers `path` (the item itself or a folder above it).
private func covers(_ failures: [(url: URL, reason: String)], _ url: URL) -> Bool {
    let path = normalized(url.standardizedFileURL.path)
    return failures.contains { failure in
        let failed = normalized(failure.url.standardizedFileURL.path)
        return path == failed || path.hasPrefix(failed + "/")
    }
}

@MainActor
private func runCell(from source: TestVolume, to destination: TestVolume, kind: TransferKind, cell: GridCell) async {
    let fm = FileManager.default
    let tag = UUID().uuidString.prefix(6)
    let src = source.root.appendingPathComponent("src-\(tag)", isDirectory: true)
    let dst = destination.root.appendingPathComponent("dst-\(tag)", isDirectory: true)
    defer {
        try? fm.removeItem(at: src)
        try? fm.removeItem(at: dst)
    }
    /// A fresh pair of folders for one scenario.
    func stage(_ name: String) -> (from: URL, to: URL) {
        let from = src.appendingPathComponent(name, isDirectory: true)
        let to = dst.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: from, withIntermediateDirectories: true)
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        return (from, to)
    }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func failureText(_ outcome: TransferOutcome) -> [String] {
        outcome.failures.map { "reported failure for \($0.url.lastPathComponent): \($0.reason)" }
    }
    let moving = kind == .move

    // 1. A whole tree and loose files, no conflicts: everything arrives as
    // it was; a copy leaves the source alone, a move leaves nothing behind.
    do {
        let (from, to) = stage("tree")
        let tree = makeTree(named: "Tree", in: from, on: source)
        write(from.appendingPathComponent("loose.txt"), "loose")
        write(from.appendingPathComponent("loose big.bin"), noise(1024 * 1024 + 3, seed: 11))
        let before = snapshot(of: from)
        let outcome = await FileTransfer().transfer(
            [tree, from.appendingPathComponent("loose.txt"), from.appendingPathComponent("loose big.bin")],
            to: to, kind: kind, policy: .skip
        )
        var found = failureText(outcome)
        if outcome.transferred.count != 3 { found.append("\(outcome.transferred.count) of 3 items transferred") }
        found += differences(expected: before, actual: snapshot(of: to), from: source, to: destination)
        let after = snapshot(of: from)
        if moving {
            if !after.isEmpty { found.append("a move left \(after.keys.sorted().prefix(4)) in the source") }
        } else {
            found += differences(expected: before, actual: after, from: source, to: source).map { "source changed, \($0)" }
        }
        found += leftovers(in: to).map { "work file left: \($0)" }
        found += leftovers(in: from).map { "work file left in the source: \($0)" }
        cell.note("tree", found)

        // 2. Taking it back: a move is moved back, a copy is removed.
        var undone: [String] = []
        if moving {
            let record = FileOperationRecord(kind: .move, pairs: outcome.pairs.map { .init(source: $0.source, target: $0.target) })
            do {
                _ = try await OperationUndo().perform(record, forward: false)
                undone += differences(expected: before, actual: snapshot(of: from), from: destination, to: source).map { "after undo, \($0)" }
            } catch {
                undone.append("undo failed: \(error.localizedDescription)")
            }
        } else {
            let failures = FileTransfer.undoCopy(outcome, remove: { try FileManager.default.removeItem(at: $0) })
            undone += failures.map { "undo could not remove \($0.url.lastPathComponent): \($0.reason)" }
        }
        let remaining = snapshot(of: to)
        if !remaining.isEmpty { undone.append("after undo the destination still has \(remaining.keys.sorted().prefix(4))") }
        cell.note("undo", undone)
    }

    // 3. Conflicts: Replace, Keep Both and Skip on single files.
    do {
        let (from, to) = stage("conflicts")
        let names = ["replace.txt", "both.txt", "skip.txt", "free.txt"]
        for name in names { write(from.appendingPathComponent(name), "new \(name)") }
        for name in names.dropLast() { write(to.appendingPathComponent(name), "old \(name)") }
        let sources = names.map { from.appendingPathComponent($0) }
        let outcome = await FileTransfer().transfer(
            sources, to: to, kind: kind, policy: .skip,
            policies: [sources[0]: .replace, sources[1]: .keepBoth, sources[2]: .skip]
        )
        var found = failureText(outcome)
        if read(to.appendingPathComponent("replace.txt")) != "new replace.txt" { found.append("Replace did not replace") }
        if read(to.appendingPathComponent("both.txt")) != "old both.txt" { found.append("Keep Both lost the old file") }
        if read(to.appendingPathComponent("both copy.txt")) != "new both.txt" { found.append("Keep Both did not add the new file as \"both copy.txt\"") }
        if read(to.appendingPathComponent("skip.txt")) != "old skip.txt" { found.append("Skip changed the existing file") }
        if read(to.appendingPathComponent("free.txt")) != "new free.txt" { found.append("the file without a conflict did not arrive") }
        if read(from.appendingPathComponent("skip.txt")) != "new skip.txt" { found.append("the skipped file is gone from the source") }
        if outcome.skipped.map(\.lastPathComponent) != ["skip.txt"] { found.append("skipped reported as \(outcome.skipped.map(\.lastPathComponent))") }
        for name in ["replace.txt", "both.txt", "free.txt"] {
            let stillThere = fm.fileExists(atPath: from.appendingPathComponent(name).path)
            if moving, stillThere { found.append("a move left \(name) in the source") }
            if !moving, !stillThere { found.append("a copy removed \(name) from the source") }
        }
        found += leftovers(in: to).map { "work file left: \($0)" }
        cell.note("conflicts", found)
    }

    // 4. Merging a folder into one of the same name.
    do {
        let (from, to) = stage("merge")
        let folder = from.appendingPathComponent("Album", isDirectory: true)
        write(folder.appendingPathComponent("new.txt"), "new")
        write(folder.appendingPathComponent("both.txt"), "from source")
        write(folder.appendingPathComponent("Sub/inner.txt"), "inner")
        write(to.appendingPathComponent("Album/kept.txt"), "kept")
        write(to.appendingPathComponent("Album/both.txt"), "from destination")
        write(to.appendingPathComponent("Album/Sub/there.txt"), "there")
        let outcome = await FileTransfer().transfer(
            [folder], to: to, kind: kind, policy: .merge, mergeFiles: .replace
        )
        var found = failureText(outcome)
        let album = to.appendingPathComponent("Album")
        let expected = ["new.txt": "new", "both.txt": "from source", "kept.txt": "kept", "Sub/inner.txt": "inner", "Sub/there.txt": "there"]
        for (path, text) in expected.sorted(by: { $0.key < $1.key }) where read(album.appendingPathComponent(path)) != text {
            found.append("after the merge \(path) is \(read(album.appendingPathComponent(path)) ?? "missing"), not \(text)")
        }
        if moving, fm.fileExists(atPath: folder.appendingPathComponent("new.txt").path) { found.append("a merging move left files in the source") }
        if !moving, read(folder.appendingPathComponent("both.txt")) != "from source" { found.append("a merging copy changed the source") }
        found += leftovers(in: to).map { "work file left: \($0)" }
        cell.note("merge", found)
    }

    // 5. Links. Where the destination cannot hold them, the transfer has to
    // say so and keep the source.
    if source.keepsSymlinks {
        let (from, to) = stage("links")
        let folder = from.appendingPathComponent("Links", isDirectory: true)
        write(folder.appendingPathComponent("target.txt"), "target")
        try? fm.createDirectory(at: folder.appendingPathComponent("dir"), withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: folder.appendingPathComponent("to file").path, withDestinationPath: "target.txt")
        try? fm.createSymbolicLink(atPath: folder.appendingPathComponent("to folder").path, withDestinationPath: "dir")
        try? fm.createSymbolicLink(atPath: folder.appendingPathComponent("to nowhere").path, withDestinationPath: "/nowhere/at/all")
        let loose = from.appendingPathComponent("loose link")
        try? fm.createSymbolicLink(atPath: loose.path, withDestinationPath: "Links/target.txt")
        let before = snapshot(of: from)
        let outcome = await FileTransfer().transfer([folder, loose], to: to, kind: kind, policy: .skip)
        var found: [String] = []
        let arrived = snapshot(of: to)
        if destination.keepsSymlinks {
            found += failureText(outcome)
            found += differences(expected: before, actual: arrived, from: source, to: destination)
        }
        // Whatever the volume can do: every item is at the destination as
        // it was, or reported and still in the source.
        let remaining = snapshot(of: from)
        for (path, want) in before.sorted(by: { $0.key < $1.key }) {
            let reported = covers(outcome.failures, from.appendingPathComponent(path))
            let there = arrived[path].map { $0.kind == want.kind && $0.data == want.data && $0.linkTarget == want.linkTarget } ?? false
            if !there, !reported { found.append("\(path) did not arrive as it was and no failure was reported") }
            if moving, !there, remaining[path] == nil { found.append("\(path) is neither at the destination nor in the source any more") }
            if !moving, remaining[path] == nil { found.append("a copy removed \(path) from the source") }
        }
        found += leftovers(in: to).map { "work file left: \($0)" }
        cell.note("links", found)
    }

    // 6. Names a file system may refuse: nothing may vanish without a word.
    do {
        let (from, to) = stage("names")
        let names = [
            "question?.txt", "star*.txt", "pipe|.txt", "quote\".txt", "less<more>.txt", "back\\slash.txt",
            "colon:name.txt", "trailing dot.", "trailing space ", "e\u{301}cole.txt", String(repeating: "long ", count: 48) + ".txt"
        ]
        var sources: [URL] = []
        for name in names {
            let url = from.appendingPathComponent(name)
            write(url, "content of \(name)")
            if fm.fileExists(atPath: url.path) { sources.append(url) }
        }
        let before = snapshot(of: from)
        let outcome = await FileTransfer().transfer(sources, to: to, kind: kind, policy: .skip)
        let arrived = snapshot(of: to)
        let remaining = snapshot(of: from)
        var found: [String] = []
        for (path, want) in before.sorted(by: { $0.key < $1.key }) {
            let reported = covers(outcome.failures, from.appendingPathComponent(path))
            let there = arrived[path]?.data == want.data
            if !there, !reported { found.append("\"\(path.prefix(40))\" did not arrive and no failure was reported") }
            if moving, !there, remaining[path]?.data != want.data { found.append("\"\(path.prefix(40))\" is neither at the destination nor in the source any more") }
            if moving, there, remaining[path] != nil { found.append("\"\(path.prefix(40))\" was moved but is still in the source") }
        }
        if arrived.count + outcome.failures.count < before.count { found.append("\(before.count) files went in, \(arrived.count) arrived, \(outcome.failures.count) failures reported") }
        found += leftovers(in: to).map { "work file left: \($0)" }
        cell.note("names", found)
    }

    // 7. Two names that differ only in case, onto a volume where they are
    // one name: the second must not silently write over the first.
    if source.caseSensitive {
        let (from, to) = stage("case")
        let folder = from.appendingPathComponent("Mixed", isDirectory: true)
        write(folder.appendingPathComponent("Report.txt"), "upper")
        write(folder.appendingPathComponent("report.txt"), "lower")
        write(from.appendingPathComponent("Loose.txt"), "upper loose")
        write(from.appendingPathComponent("loose.txt"), "lower loose")
        let sources = [folder, from.appendingPathComponent("Loose.txt"), from.appendingPathComponent("loose.txt")]
        let outcome = await FileTransfer().transfer(sources, to: to, kind: kind, policy: .skip)
        var found: [String] = []
        let arrived = Set(snapshot(of: to).values.compactMap { $0.data.map { String(decoding: $0, as: UTF8.self) } })
        let remaining = Set(snapshot(of: from).values.compactMap { $0.data.map { String(decoding: $0, as: UTF8.self) } })
        let accounted = outcome.failures.count + outcome.skipped.count
        for text in ["upper", "lower", "upper loose", "lower loose"] where !arrived.contains(text) {
            if accounted == 0 { found.append("the file with \"\(text)\" was written over by its twin and nothing was reported") }
            if moving, !remaining.contains(text) { found.append("the file with \"\(text)\" is gone from both sides") }
        }
        if destination.caseSensitive, arrived.count != 4 { found.append("on a case-sensitive destination all four files should arrive, \(arrived.count) did") }
        cell.note("case", found)
    }

    // 8. Cancelling half way: what is at the destination is whole, nothing
    // half-written stays, and a move has not lost anything.
    do {
        let (from, to) = stage("cancel")
        let folder = from.appendingPathComponent("Many", isDirectory: true)
        for index in 0..<24 { write(folder.appendingPathComponent("file \(index).bin"), noise(96 * 1024 + index, seed: UInt64(index))) }
        for index in 0..<8 { write(from.appendingPathComponent("loose \(index).bin"), noise(64 * 1024 + index, seed: UInt64(100 + index))) }
        let before = snapshot(of: from)
        let sources = (0..<8).map { from.appendingPathComponent("loose \($0).bin") } + [folder]
        let counter = Flag()
        let outcome = await FileTransfer().transfer(
            sources, to: to, kind: kind, policy: .skip,
            isCancelled: { counter.tick(limit: 12) }
        )
        var found: [String] = []
        if let partial = outcome.partial {
            // The finished part of a folder waits under a hidden name for
            // the question "keep it?"; here the answer is no.
            FileTransfer.discardPartial(partial)
        }
        let arrived = snapshot(of: to)
        let remaining = snapshot(of: from)
        for (path, got) in arrived.sorted(by: { $0.key < $1.key }) {
            guard let want = before[path] else { found.append("unexpected at the destination: \(path)"); continue }
            if got.kind == .file, got.data != want.data { found.append("\(path) is at the destination but not whole") }
        }
        for (path, want) in before.sorted(by: { $0.key < $1.key }) where want.kind == .file {
            let there = arrived[path]?.data == want.data
            let here = remaining[path]?.data == want.data
            if !there, !here { found.append("\(path) is whole on neither side after the cancel") }
            if !moving, !here { found.append("a cancelled copy changed \(path) in the source") }
        }
        found += leftovers(in: to).map { "work file left: \($0)" }
        found += leftovers(in: from).map { "work file left in the source: \($0)" }
        if !outcome.cancelled, arrived.count != before.count { found.append("not cancelled, yet only \(arrived.count) of \(before.count) arrived") }
        cell.note("cancel", found)
    }

    // 9. Dropping without a key: a move within one volume, a copy to another.
    do {
        let (from, to) = stage("drop")
        let file = from.appendingPathComponent("dropped.txt")
        write(file, "dropped")
        let action = DropRules.action(sources: [file], destination: to, option: false, command: false)
        let sameVolume = source.root == destination.root
        let wanted: DropAction = sameVolume ? .move : .copy
        cell.note("drop", action == wanted ? [] : ["a plain drop would \(action), expected \(wanted)"])
    }

    // 10. A destination too small for the file: the failure is reported,
    // nothing half-written stays and the source is untouched. Run from the
    // internal disk only; the file is larger than a whole image.
    if destination.isImage, !source.isImage {
        let (from, to) = stage("full")
        let large = from.appendingPathComponent("too large.bin")
        write(large, noise((TestVolumes.megabytes + 8) * 1024 * 1024, seed: 99))
        write(from.appendingPathComponent("small.txt"), "fits")
        let size = (try? fm.attributesOfItem(atPath: large.path))?[.size] as? Int
        let outcome = await FileTransfer().transfer([large, from.appendingPathComponent("small.txt")], to: to, kind: kind, policy: .skip)
        var found: [String] = []
        if !covers(outcome.failures, large) { found.append("a file larger than the volume was not reported as failed") }
        if fm.fileExists(atPath: to.appendingPathComponent("too large.bin").path) { found.append("a part of the too-large file stayed at the destination") }
        if ((try? fm.attributesOfItem(atPath: large.path))?[.size] as? Int) != size || size == nil { found.append("the too-large file is not whole in the source any more") }
        if read(to.appendingPathComponent("small.txt")) != "fits" { found.append("the file that fits did not arrive after the failure") }
        found += leftovers(in: to).map { "work file left: \($0)" }
        cell.note("full", found)
    }
}

@MainActor
func runCrossVolumeTests() async {
    print("")
    print("Copying and moving across volumes")
    let volumes = TestVolumes()
    defer { volumes.detach() }
    for problem in volumes.problems { check(false, "test volume: \(problem)") }
    check(volumes.volumes.count >= 2, "at least two volumes are there to copy between")

    for volume in volumes.volumes {
        let traits = [
            volume.caseSensitive ? "case-sensitive" : "case-insensitive",
            volume.keepsSymlinks ? "links" : "no links",
            volume.keepsPermissions ? "permissions" : "no permissions",
            "dates to \(volume.timeResolution < 1 ? "\(Int(volume.timeResolution * 1000)) ms" : "\(Int(volume.timeResolution)) s")"
        ]
        print("  \(volume.label.padding(toLength: 9, withPad: " ", startingAt: 0)) \(traits.joined(separator: ", "))")
    }

    var grid: [String: [String: (problems: Int, scenarios: Int)]] = [:]
    for kind in [TransferKind.copy, .move] {
        let kindName = kind == .copy ? "copy" : "move"
        for source in volumes.volumes {
            for destination in volumes.volumes {
                let cell = GridCell()
                await runCell(from: source, to: destination, kind: kind, cell: cell)
                grid["\(kindName) \(source.label)", default: [:]][destination.label] = (cell.problems.count, cell.scenarios)
                check(cell.problems.isEmpty,
                      "\(kindName) \(source.label) → \(destination.label): \(cell.problems.count) problems: \(cell.problems.prefix(6).joined(separator: " | "))")
            }
        }
    }

    // The grid: rows are sources, columns destinations; a number is how
    // many checks of that pair found something.
    let labels = volumes.volumes.map(\.label)
    for kindName in ["copy", "move"] {
        print("")
        print("  \(kindName.padding(toLength: 10, withPad: " ", startingAt: 0))" + labels.map { $0.padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
        for source in labels {
            let row = labels.map { destination -> String in
                guard let cell = grid["\(kindName) \(source)"]?[destination] else { return "-" }
                return cell.problems == 0 ? "ok" : "\(cell.problems)!"
            }
            print("  \(source.padding(toLength: 10, withPad: " ", startingAt: 0))" + row.map { $0.padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
        }
    }
}

/// What the grid found, kept in the everyday run too (no disk images needed).
@MainActor
func runTransferEdgeTests() async {
    let fm = FileManager.default
    guard let root = try? makeRoot() else { return }
    defer { try? fm.removeItem(at: root) }
    for kind in [TransferKind.copy, .move] {
        let name = kind == .copy ? "copy" : "move"
        let from = root.appendingPathComponent("\(name)-from", isDirectory: true)
        let to = root.appendingPathComponent("\(name)-to", isDirectory: true)
        try? fm.createDirectory(at: from, withIntermediateDirectories: true)
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        // A link to nowhere, and a link that points into a folder moved
        // just before it: both are items of their own and travel as links.
        let broken = from.appendingPathComponent("to nowhere")
        try? fm.createSymbolicLink(atPath: broken.path, withDestinationPath: "/nowhere/at/all")
        let folder = from.appendingPathComponent("Folder", isDirectory: true)
        write(folder.appendingPathComponent("target.txt"), "target")
        let relative = from.appendingPathComponent("into folder")
        try? fm.createSymbolicLink(atPath: relative.path, withDestinationPath: "Folder/target.txt")

        let outcome = await FileTransfer().transfer([folder, relative, broken], to: to, kind: kind, policy: .skip)
        check(outcome.failures.isEmpty, "\(name): links to nowhere are transferred without a failure (\(outcome.failures.map(\.reason)))")
        check((try? fm.destinationOfSymbolicLink(atPath: to.appendingPathComponent("to nowhere").path)) == "/nowhere/at/all",
              "\(name): a link to nowhere arrives as the same link")
        check((try? fm.destinationOfSymbolicLink(atPath: to.appendingPathComponent("into folder").path)) == "Folder/target.txt",
              "\(name): a link into a folder of the same batch arrives as the same link")
        let stillThere = (try? fm.destinationOfSymbolicLink(atPath: broken.path)) != nil
        check(stillThere == (kind == .copy), "\(name): the source link \(kind == .copy ? "stays" : "is gone")")
    }
}
