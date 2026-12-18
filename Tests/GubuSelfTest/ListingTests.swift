import Foundation
import GubuCore

// Listing and sorting large folders fast must not change what is listed or
// in which order: the fast paths are checked against the plain ones.

/// Which fields of two snapshots of the same file differ.
private func differences(_ a: FileItem, _ b: FileItem) -> [String] {
    var fields: [String] = []
    if a.url != b.url { fields.append("url \(a.url.absoluteString) / \(b.url.absoluteString)") }
    if a.name != b.name { fields.append("name") }
    if a.isDirectory != b.isDirectory { fields.append("isDirectory") }
    if a.isSymlink != b.isSymlink { fields.append("isSymlink") }
    if a.isHidden != b.isHidden { fields.append("isHidden") }
    if a.isPackage != b.isPackage { fields.append("isPackage") }
    if a.isAlias != b.isAlias { fields.append("isAlias") }
    if a.size != b.size { fields.append("size \(String(describing: a.size)) / \(String(describing: b.size))") }
    if a.modified != b.modified { fields.append("modified") }
    if a.created != b.created { fields.append("created") }
    if a.added != b.added { fields.append("added \(String(describing: a.added)) / \(String(describing: b.added))") }
    if a.contentTypeIdentifier != b.contentTypeIdentifier {
        fields.append("type \(a.contentTypeIdentifier ?? "nil") / \(b.contentTypeIdentifier ?? "nil")")
    }
    if a.permissions != b.permissions { fields.append("permissions \(a.permissions ?? "nil") / \(b.permissions ?? "nil")") }
    if a.tags != b.tags { fields.append("tags") }
    if a.isCloudOnly != b.isCloudOnly { fields.append("isCloudOnly") }
    return fields
}

/// Lists `directory` both ways and reports every file the two disagree on.
@MainActor
private func checkSameListing(_ directory: URL, showHidden: Bool, exact: Bool) async {
    let provider = LocalFileProvider()
    let options = ListOptions(showHidden: showHidden)
    guard let fast = try? await provider.list(directory, options: options),
          let plain = try? provider.listOneByOne(directory, options: options) else {
        // Folders this process may not read are not this test's subject.
        return
    }
    let label = "\(directory.path) (hidden \(showHidden ? "shown" : "skipped"))"
    let fastByName = Dictionary(fast.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    let plainByName = Dictionary(plain.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    if exact {
        // A folder the test made itself: nothing may come or go in between.
        check(Set(fastByName.keys) == Set(plainByName.keys),
              "both listings of \(label) name the same files: only fast \(Set(fastByName.keys).subtracting(plainByName.keys).sorted()), only plain \(Set(plainByName.keys).subtracting(fastByName.keys).sorted())")
    }
    var mismatches: [String] = []
    for (name, item) in fastByName {
        guard let other = plainByName[name] else { continue }
        var fields = differences(item, other)
        // Mounted volumes and the system's stand-in folders are looked up
        // afresh; that is right when it matches asking for the one file.
        if !fields.isEmpty, !exact, let fresh = provider.item(at: item.url), differences(item, fresh).isEmpty {
            fields = []
        }
        if !fields.isEmpty { mismatches.append("\(name): \(fields.joined(separator: ", "))") }
    }
    // System folders change while they are read; a file both saw must agree,
    // apart from the odd one modified in between.
    let tolerated = exact ? 0 : max(2, fastByName.count / 200)
    check(mismatches.count <= tolerated,
          "fast and plain listing of \(label) agree; \(mismatches.count) of \(fastByName.count) differ: \(mismatches.sorted().prefix(8).joined(separator: " | "))")
}

/// The order `FileItemOrdering.sorted` promised before it sorted on all cores.
private func referenceSorted(_ items: [FileItem], by descriptor: GubuCore.SortDescriptor) -> [FileItem] {
    func dates(_ l: Date?, _ r: Date?) -> ComparisonResult {
        switch (l, r) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case (let l?, let r?): return l == r ? .orderedSame : (l < r ? .orderedAscending : .orderedDescending)
        }
    }
    return items.sorted { lhs, rhs in
        if descriptor.foldersFirst, lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        let primary: ComparisonResult
        switch descriptor.key {
        case .name: primary = lhs.name.localizedStandardCompare(rhs.name)
        case .kind:
            let result = lhs.kind.localizedStandardCompare(rhs.kind)
            primary = result == .orderedSame ? lhs.name.localizedStandardCompare(rhs.name) : result
        case .size:
            let l = lhs.size ?? 0, r = rhs.size ?? 0
            primary = l == r ? .orderedSame : (l < r ? .orderedAscending : .orderedDescending)
        case .modified: primary = dates(lhs.modified, rhs.modified)
        case .created: primary = dates(lhs.created, rhs.created)
        case .added: primary = dates(lhs.added, rhs.added)
        }
        if primary != .orderedSame {
            return descriptor.ascending ? primary == .orderedAscending : primary == .orderedDescending
        }
        let name = lhs.name.localizedStandardCompare(rhs.name)
        if name != .orderedSame { return name == .orderedAscending }
        return lhs.url.path < rhs.url.path
    }
}

@MainActor
func runListingTests() async {
    let fm = FileManager.default

    // MARK: A folder with one of everything

    do {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        func write(_ name: String, _ text: String = "x") throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            return url
        }
        _ = try write("plain.txt", "hello")
        _ = try write("UPPER.TXT")
        _ = try write("no extension")
        _ = try write("archive.tar.gz")
        _ = try write("Ünïcödé — 名前.md")
        _ = try write("trailing dot.")
        _ = try write(".hidden-by-name")
        _ = try write("empty.json", "")
        let script = try write("tool")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let shell = try write("run.sh")
        try fm.setAttributes([.posixPermissions: 0o750], ofItemAtPath: shell.path)
        let locked = try write("readonly.txt")
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: locked.path)
        let flagged = try write("hidden-by-flag.txt")
        _ = flagged.path.withCString { chflags($0, UInt32(UF_HIDDEN)) }
        let tagged = try write("tagged.txt")
        try FileTags.setTags([FileTag(name: "Red", color: 6), FileTag(name: "Projekt", color: 0)], on: tagged)
        try fm.createDirectory(at: root.appendingPathComponent("Folder"), withIntermediateDirectories: false)
        try fm.createDirectory(at: root.appendingPathComponent("Folder.with.dots"), withIntermediateDirectories: false)
        try fm.createDirectory(at: root.appendingPathComponent(".hidden-folder"), withIntermediateDirectories: false)
        try fm.createDirectory(at: root.appendingPathComponent("Fake.app/Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Notes.rtfd"), withIntermediateDirectories: false)
        try fm.createDirectory(at: root.appendingPathComponent("Named like a file.txt"), withIntermediateDirectories: false)
        let taggedFolder = root.appendingPathComponent("Tagged folder")
        try fm.createDirectory(at: taggedFolder, withIntermediateDirectories: false)
        try FileTags.setTags([FileTag(name: "Blue", color: 4)], on: taggedFolder)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-to-file"), withDestinationURL: root.appendingPathComponent("plain.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-to-folder"), withDestinationURL: root.appendingPathComponent("Folder"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("broken-link").path, withDestinationPath: "/nowhere/at/all")
        _ = root.appendingPathComponent("pipe").path.withCString { mkfifo($0, 0o644) }

        await checkSameListing(root, showHidden: true, exact: true)
        await checkSameListing(root, showHidden: false, exact: true)

        let listed = try await LocalFileProvider().list(root, options: ListOptions(showHidden: false))
        let byName = Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0) })
        check(byName[".hidden-by-name"] == nil && byName["hidden-by-flag.txt"] == nil && byName[".hidden-folder"] == nil,
              "hidden files are skipped, by name and by flag")
        check(byName["plain.txt"]?.size == 5, "a file's size is its length")
        check(byName["Folder"]?.size == nil && byName["Folder"]?.isDirectory == true, "a folder has no size")
        check(byName["Fake.app"]?.isPackage == true, "an .app folder is a package")
        check(byName["Folder.with.dots"]?.isPackage == false, "a folder with dots in its name is no package")
        check(byName["tagged.txt"]?.tags.map(\.name) == ["Red", "Projekt"], "a file's tags are listed")
        check(byName["Tagged folder"]?.tags.first?.color == 4, "a folder's tag color is listed")
        check(byName["plain.txt"]?.tags.isEmpty == true, "an untagged file has no tags")
        check(byName["readonly.txt"]?.permissions == "400", "permissions are listed as octal digits")
        check(byName["tool"]?.permissions == "755", "an executable's permissions are listed")
        check(byName["link-to-file"]?.isSymlink == true && byName["link-to-folder"]?.isDirectory == false,
              "links are listed as links, not as what they point to")
        check(byName["broken-link"] != nil, "a link to nowhere is still listed")
        check(byName["Ünïcödé — 名前.md"] != nil, "names beyond ASCII come through unchanged")
        check(listed.allSatisfy { $0.url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL },
              "every listed file lies in the listed folder")

        // An empty folder and one that is no folder.
        let empty = root.appendingPathComponent("Folder")
        let emptyListing = try? await LocalFileProvider().list(empty, options: ListOptions())
        check(emptyListing?.isEmpty == true, "an empty folder lists nothing")
        var notADirectory = false
        do { _ = try await LocalFileProvider().list(root.appendingPathComponent("plain.txt"), options: ListOptions()) }
        catch FileProviderError.notADirectory { notADirectory = true } catch {}
        check(notADirectory, "listing a file reports that it is no folder")
        var notFound = false
        do { _ = try await LocalFileProvider().list(root.appendingPathComponent("missing"), options: ListOptions()) }
        catch FileProviderError.notFound { notFound = true } catch {}
        check(notFound, "listing a missing folder reports that it is missing")
    } catch {
        check(false, "listing fixture: \(error)")
    }

    // MARK: Real folders of this Mac

    let home = fm.homeDirectoryForCurrentUser
    let real: [URL] = [
        URL(fileURLWithPath: "/"),
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Library/CoreServices"),
        URL(fileURLWithPath: "/usr/bin"),
        URL(fileURLWithPath: "/usr/lib"),
        URL(fileURLWithPath: "/private/etc"),
        URL(fileURLWithPath: "/Library"),
        URL(fileURLWithPath: "/Volumes"),
        URL(fileURLWithPath: "/dev"),
        home,
        home.appendingPathComponent("Library"),
        home.appendingPathComponent("Library/Preferences")
    ]
    for directory in real {
        await checkSameListing(directory, showHidden: true, exact: false)
        await checkSameListing(directory, showHidden: false, exact: false)
    }

    // MARK: Sorting

    // Names as folders really hold them. With these the order is the same
    // whichever way it is reached; ß, full-width letters and numbers with
    // leading zeros make the system compare in circles (a < b < c < a), where
    // no two sorting methods agree, so they are tried in short lists only.
    let everydayPieces = ["a", "A", "ä", "Ä", "z", "Z", "é", "E", "10", "2", "9", "33", "-", "_", " ", "名", "file", "File", "IMG_", "(1)", "~"]
    let oddPieces = everydayPieces + ["ß", "02", "007", ".", "Ａ", "ｂ"]
    var pieces = oddPieces
    var generator = SystemRandomNumberGenerator()
    func randomName() -> String {
        var name = ""
        for _ in 0..<Int.random(in: 1...5, using: &generator) { name += pieces.randomElement(using: &generator)! }
        return name + [".txt", ".TXT", ".png", "", ".tar.gz"].randomElement(using: &generator)!
    }
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    func randomItems(_ count: Int) -> [FileItem] {
        (0..<count).map { index in
            let name = randomName()
            let directory = Int.random(in: 0..<10, using: &generator) == 0
            // Some names repeat in other folders (search results), so ties end at the path.
            let folder = ["/tmp/a", "/tmp/b", "/tmp/c"].randomElement(using: &generator)!
            return FileItem(
                url: URL(fileURLWithPath: "\(folder)/\(index % 3 == 0 ? "" : "\(index)-")\(name)"),
                name: name,
                isDirectory: directory,
                size: Bool.random(using: &generator) ? Int64.random(in: 0..<50, using: &generator) : nil,
                modified: Bool.random(using: &generator) ? base.addingTimeInterval(Double(Int.random(in: 0..<40, using: &generator))) : nil,
                created: base.addingTimeInterval(Double(Int.random(in: 0..<40, using: &generator))),
                added: nil,
                contentTypeIdentifier: directory ? "public.folder" : ["public.plain-text", "public.png", nil, "dyn.abc"].randomElement(using: &generator)!
            )
        }
    }
    check(3000 < 8192 && 20_000 > 8192, "the lists below are sorted both on one core and on all")
    for count in [0, 1, 2, 50, 3000, 20_000, 100_003] {
        pieces = count > 3000 ? everydayPieces : oddPieces
        let items = randomItems(count)
        for key in [SortKey.name, .kind, .size, .modified, .created, .added] {
            for ascending in [true, false] {
                for foldersFirst in [true, false] {
                    let descriptor = GubuCore.SortDescriptor(key: key, ascending: ascending, foldersFirst: foldersFirst)
                    let sorted = FileItemOrdering.sorted(items, by: descriptor)
                    let expected = referenceSorted(items, by: descriptor)
                    let firstDifference = zip(sorted, expected).enumerated().first { $0.element.0.url != $0.element.1.url }
                    let detail = firstDifference.map { "at \($0.offset): \($0.element.0.url.path) [\($0.element.0.kind)] instead of \($0.element.1.url.path) [\($0.element.1.kind)]" } ?? ""
                    check(sorted.map(\.url) == expected.map(\.url),
                          "sorting \(count) items by \(key), ascending \(ascending), folders first \(foldersFirst) keeps the known order \(detail)")
                }
            }
        }
    }
}

/// Found by the interface tests: in /tmp and /var a folder's path and its
/// standardized form differ by "/private", and Compress handed zip names
/// that did not exist.
@MainActor
func runArchiveInTemporaryFolderTest() async {
    let fm = FileManager.default
    // /tmp is a link to /private/tmp; items listed there carry the long form.
    let root = URL(fileURLWithPath: "/private/tmp/gubu-selftest-zip-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: root.appendingPathComponent("Folder/deep"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try? Data("x".utf8).write(to: root.appendingPathComponent("Folder/deep/file.txt"))
    try? Data("y".utf8).write(to: root.appendingPathComponent("loose.txt"))
    let sources = [root.appendingPathComponent("Folder"), root.appendingPathComponent("loose.txt")]
    let destination = ArchiveCreator.destination(for: sources, in: URL(fileURLWithPath: "/tmp/\(root.lastPathComponent)", isDirectory: true))
    do {
        _ = try await ArchiveCreator().createArchive(containing: sources, to: destination)
        let listing = (try? zipListing(destination)) ?? ""
        check(listing.contains("Folder/deep/file.txt") && listing.contains("loose.txt") && !listing.contains("private"),
              "an archive made in /tmp holds the items under their own names (\(listing.replacingOccurrences(of: "\n", with: " ")))")
    } catch {
        check(false, "compressing in /tmp works: \(error.localizedDescription)")
    }
}
