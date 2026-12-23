import CoreGraphics
import ModelIO
import Foundation
import UniformTypeIdentifiers
import GubuCore

// A dependency-free test runner. XCTest and swift-testing both require a full
// Xcode installation, which is not present on every development machine, so
// the core checks live here and run with `swift run GubuSelfTest`.

// Tests replace files all the time; those stay out of the real Trash.
TransferExecutor.trashesReplacedItems = false
var failures = 0
var checks = 0

@MainActor
func check(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: StaticString = #fileID,
    line: UInt = #line
) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL [\(file):\(line)] \(message)")
    }
}

/// Small lock-free holder for values written from a progress callback.
final class ValueBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

func item(_ name: String, directory: Bool = false, size: Int64 = 0) -> FileItem {
    FileItem(
        url: URL(fileURLWithPath: "/tmp/\(name)"),
        name: name,
        isDirectory: directory,
        size: size
    )
}

func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("gubu-selftest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

func zipListing(_ url: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    process.arguments = ["-Z1", url.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return String(decoding: data, as: UTF8.self)
}

// MARK: - Ordering

let unordered = [item("b.txt"), item("Folder", directory: true), item("a.txt")]
let foldersFirst = FileItemOrdering.sorted(
    unordered,
    by: SortDescriptor(key: .name, ascending: true, foldersFirst: true)
)
check(foldersFirst.map(\.name) == ["Folder", "a.txt", "b.txt"], "folders sort first by name")

let bySize = FileItemOrdering.sorted(
    [item("small", size: 1), item("big", size: 100), item("mid", size: 50)],
    by: SortDescriptor(key: .size, ascending: false, foldersFirst: false)
)
check(bySize.map(\.name) == ["big", "mid", "small"], "size sorts descending")

let groups = FileItemOrdering.grouped(
    [item("A", directory: true), item("B"), item("C", directory: true)],
    by: .kind
)
check(groups.map(\.title) == ["Document", "Folder"], "group titles are stable")
check(groups.first(where: { $0.title == "Folder" })?.items.count == 2, "folders group contains both folders")

// MARK: - Favorites

let encoded = try JSONEncoder().encode(Favorite.defaults)
let decoded = try JSONDecoder().decode([Favorite].self, from: encoded)
check(decoded == Favorite.defaults, "favorites survive a JSON round trip")
check(FavoriteRow.flatten(Favorite.defaults).contains { $0.depth == 1 }, "flatten keeps depth")

// Favorites hotlist (Go ▸ Favorites…): folders only, each with its own key.
do {
    let tree = [
        Favorite(kind: .group, name: "Mine", children: [
            Favorite(name: "Projects", path: "/p"),
            Favorite(name: "Pictures", path: "/q"),
            Favorite(kind: .group, name: "Inner", children: [Favorite(name: "Öffentlich", path: "/o")]),
            Favorite(name: "pp", path: "/r"),
            Favorite(name: "--", path: "/s")
        ]),
        Favorite(kind: .smart, name: "Locations", children: [Favorite(name: "Disk", path: "/")])
    ]
    let entries = FavoritesHotlist.entries(from: tree)
    check(entries.map(\.path) == ["/p", "/q", "", "/r", "/s"] && entries[2].name == "Inner", "the hotlist lists the stored folders in order, no locations")
    check(entries[2].submenu?.map(\.path) == ["/o"], "a group among them is a submenu")
    check(entries.map(\.key) == ["p", "p", "i", "p", "1"] && entries[2].submenu?.first?.key == "o", "each has the first letter of its name, a submenu too, else a digit")
    check([nil, 0, 1, 3, 2].map { FavoritesHotlist.next(in: [0, 1, 3], after: $0) } == [0, 1, 3, 0, 0] && FavoritesHotlist.next(in: [], after: 1) == nil, "a letter goes from one to the next and around")
    check(FavoritesHotlist.next(in: [0, 1], after: 0, isFresh: true) == 0, "in a menu just opened on such an item, the first press stays on it")
    let defaultKeys = FavoritesHotlist.entries(from: Favorite.defaults).compactMap(\.key)
    check(defaultKeys.count == 5, "the default favorites each have a letter")

    // The welcome window's empty start: only for favorites nobody changed.
    let start = Favorite.defaults
    check(FavoritesEditing.startsEmpty(start) == false, "the favorites Gubu starts with are not empty")
    let emptied = FavoritesEditing.setStartsEmpty(true, in: start)
    check(FavoritesEditing.startsEmpty(emptied) == true && FavoritesHotlist.entries(from: emptied).isEmpty, "they can be emptied")
    check(FavoritesEditing.setStartsEmpty(false, in: emptied) == start, "and brought back")
    let own = FavoritesEditing.add([URL(fileURLWithPath: "/usr/share")], at: nil, in: emptied)
    check(FavoritesEditing.startsEmpty(own) == nil && FavoritesEditing.setStartsEmpty(true, in: own) == own, "favorites of the user's own stay")
    check(FavoritesEditing.contains(URL(fileURLWithPath: "/usr/share/"), in: own) && !FavoritesEditing.contains(URL(fileURLWithPath: "/usr"), in: own), "a folder is found among them")
}

// Network section: each server once, its shares under it.
do {
    let medien = RemoteBookmark(name: "SMB", proto: .smb, host: "hirni-nas.local", port: 445, username: "clemens", path: "Medien")
    let sftp = RemoteBookmark(name: "SFTP", proto: .sftp, host: "127.0.0.1", port: 2222, username: "clemens", path: "/")
    let found = [
        NetworkServer(name: "hirni-nas", url: URL(string: "smb://hirni-nas._smb._tcp.local")!),
        NetworkServer(name: "Other Mac", url: URL(string: "smb://Other%20Mac._smb._tcp.local")!)
    ]
    let mounted = [
        MountedShare(host: "hirni-nas.local", share: "Medien", path: "/Volumes/Medien", name: "Medien"),
        MountedShare(host: "hirni-nas.local.", share: "Software", path: "/Volumes/Software", name: "Software"),
        MountedShare(host: "hirni-nas._smb._tcp.local.", share: "Musik", path: "/Volumes/Musik", name: "Musik")
    ]
    let rows = NetworkSidebar.rows(saved: [medien, sftp], discovered: found, mounted: mounted)
    check(rows.count == 3, "network: the NAS, the SFTP server and the other Mac, each once")
    if rows.count == 3, case .server(let nas) = rows[0], case .saved(let saved) = rows[1], case .server(let mac) = rows[2] {
        check(nas.name == "hirni-nas" && nas.bookmark == nil, "network: a saved share keeps its server in the list")
        check(nas.url.absoluteString == "smb://hirni-nas._smb._tcp.local", "network: the found server's address offers its shares")
        check(nas.shares == [
            .saved(medien, mountPath: "/Volumes/Medien"),
            .mounted(mounted[2]),
            .mounted(mounted[1])
        ], "network: the saved share first, mounted, then the other mounted shares by name")
        check(saved == sftp, "network: an SFTP server is a row of its own")
        check(mac.shares.isEmpty, "network: a found server without shares")
    }
    if case .server(let nas)? = NetworkSidebar.withoutMountedShares(rows).first {
        check(nas.shares == [.saved(medien, mountPath: "/Volumes/Medien")], "network: with shares under Locations, only the saved ones stay")
    } else {
        check(false, "network: with shares under Locations, only the saved ones stay")
    }
    let offline = NetworkSidebar.rows(saved: [medien], discovered: [], mounted: [])
    if case .server(let nas)? = offline.first {
        check(nas.name == "hirni-nas" && nas.url.absoluteString == "smb://clemens@hirni-nas.local", "network: a saved share's server shows while not found")
        check(nas.shares == [.saved(medien, mountPath: nil)], "network: a saved share not mounted")
    } else {
        check(false, "network: a saved share's server shows while not found")
    }
    check(MountedShare.smbShare(remountURL: URL(string: "smb://clemens@hirni-nas.local/Medien"))! == ("hirni-nas.local", "Medien"), "network: an SMB volume's server and share")
    check(MountedShare.smbShare(remountURL: URL(string: "afp://server/share")) == nil, "network: other volumes are no SMB shares")
}

let missingURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("gubu-missing-\(UUID().uuidString).json")
check(FavoritesStore(fileURL: missingURL).load() == Favorite.defaults, "missing favorites fall back to defaults")

let tempFavoritesURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("gubu-\(UUID().uuidString).json")
let favoritesStore = FavoritesStore(fileURL: tempFavoritesURL)
var customFavorites = Favorite.defaults
customFavorites.append(Favorite(name: "Temp", path: "/tmp"))
favoritesStore.save(customFavorites)
check(favoritesStore.load() == customFavorites, "favorites persist to disk")
try? FileManager.default.removeItem(at: tempFavoritesURL)

// MARK: - Local provider

let provider = LocalFileProvider()

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    try Data("visible".utf8).write(to: root.appendingPathComponent("visible.txt"))
    try Data("hidden".utf8).write(to: root.appendingPathComponent(".hidden"))

    let visible = try await provider.list(root)
    check(visible.map(\.name) == ["visible.txt"], "hidden files are skipped by default")

    let all = try await provider.list(root, options: ListOptions(showHidden: true))
    check(Set(all.map(\.name)) == ["visible.txt", ".hidden"], "showHidden returns everything")
} catch {
    failures += 1
    print("FAIL listing: \(error)")
}

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("a.txt")
    let destination = root.appendingPathComponent("b.txt")
    try Data("x".utf8).write(to: source)

    try await provider.move(source, to: destination)
    check(FileManager.default.fileExists(atPath: destination.path), "move writes destination")
    check(!FileManager.default.fileExists(atPath: source.path), "move removes source")

    try await provider.createDirectory(at: root.appendingPathComponent("sub", isDirectory: true))
    check(FileManager.default.fileExists(atPath: root.appendingPathComponent("sub").path), "createDirectory")

    try await provider.delete(destination)
    check(!FileManager.default.fileExists(atPath: destination.path), "delete removes file")
} catch {
    failures += 1
    print("FAIL operations: \(error)")
}

func collectSearch(
    _ criteria: SearchCriteria,
    cancellation: CancellationToken = CancellationToken()
) async -> (items: [FileItem], summary: SearchSummary?) {
    var items: [FileItem] = []
    var summary: SearchSummary?
    for await event in SearchEngine().search(criteria, cancellation: cancellation) {
        switch event {
        case .batch(let batch):
            items.append(contentsOf: batch)
        case .finished(let result):
            summary = result
        case .progress:
            break
        }
    }
    return (items, summary)
}

// MARK: - Transfers

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let sourceDir = root.appendingPathComponent("A", isDirectory: true)
    let targetDir = root.appendingPathComponent("B", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

    let file = sourceDir.appendingPathComponent("note.txt")
    try Data("hello".utf8).write(to: file)

    let transfer = FileTransfer()

    let copied = await transfer.transfer([file], to: targetDir, kind: .copy, policy: .replace)
    check(copied.transferred.count == 1, "copy transfers one item")
    check(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("note.txt").path), "copy writes destination")
    check(FileManager.default.fileExists(atPath: file.path), "copy keeps source")

    let kept = await transfer.transfer([file], to: targetDir, kind: .copy, policy: .keepBoth)
    check(kept.transferred.first?.lastPathComponent == "note copy.txt", "keepBoth renames the copy")

    let skipped = await transfer.transfer([file], to: targetDir, kind: .copy, policy: .skip)
    check(skipped.skipped.count == 1, "skip leaves the existing item")

    let moved = await transfer.transfer([file], to: targetDir, kind: .move, policy: .replace)
    check(moved.transferred.count == 1, "move transfers one item")
    check(!FileManager.default.fileExists(atPath: file.path), "move removes source")
} catch {
    failures += 1
    print("FAIL transfers: \(error)")
}

// MARK: - Transfer plan, progress, cancellation

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let sourceDir = root.appendingPathComponent("src", isDirectory: true)
    let targetDir = root.appendingPathComponent("dst", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

    let nested = sourceDir.appendingPathComponent("folder/sub", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data("deep".utf8).write(to: nested.appendingPathComponent("deep.txt"))
    let top = sourceDir.appendingPathComponent("top.txt")
    try Data("top".utf8).write(to: top)

    // Planning: conflicts, per-item policies, sizes.
    try Data("old".utf8).write(to: targetDir.appendingPathComponent("top.txt"))
    let planner = TransferPlanner()
    let plan = planner.plan(
        sources: [top, sourceDir.appendingPathComponent("folder")],
        to: targetDir,
        kind: .copy,
        policy: .replace
    )
    check(plan.conflicts == [top], "planner reports existing destination names")
    check(plan.itemCount == 2, "planner keeps non-conflicting items")
    check(plan.totalBytes == Int64(3 + 4), "planner sums file sizes")

    let skipPlan = planner.plan(sources: [top], to: targetDir, kind: .copy, policy: .skip)
    check(skipPlan.itemCount == 0 && skipPlan.skipped == [top], "planner drops skipped items")

    let keepPlan = planner.plan(sources: [top], to: targetDir, kind: .copy, policy: .keepBoth)
    check(keepPlan.entries.first?.target.lastPathComponent == "top copy.txt", "planner renames keepBoth copies")

    let mixedPlan = planner.plan(
        sources: [top],
        to: targetDir,
        kind: .copy,
        policy: .skip,
        policies: [top: .replace]
    )
    check(mixedPlan.itemCount == 1, "per-item policy overrides the batch policy")

    // Copy tree with metadata.
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: top.path)
    let copyPlan = planner.plan(
        sources: [sourceDir.appendingPathComponent("folder"), top],
        to: targetDir,
        kind: .copy,
        policy: .replace
    )
    let lastFraction = ValueBox<Double>(0)
    let copyOutcome = TransferExecutor().execute(
        copyPlan,
        kind: .copy,
        progress: { value in lastFraction.value = value.fraction }
    )
    let copiedDeep = targetDir.appendingPathComponent("folder/sub/deep.txt")
    check(FileManager.default.fileExists(atPath: copiedDeep.path), "executor copies a directory tree")
    check(
        (try? String(contentsOf: copiedDeep, encoding: .utf8)) == "deep",
        "executor writes nested contents"
    )
    let copiedTop = targetDir.appendingPathComponent("top.txt")
    check((try? String(contentsOf: copiedTop, encoding: .utf8)) == "top", "executor replaces the target")
    let permissions = (try? FileManager.default.attributesOfItem(atPath: copiedTop.path)[.posixPermissions]) as? Int
    check(permissions == 0o640, "executor copies POSIX permissions")
    check(copyOutcome.transferred.count == 2, "executor reports transferred items")
    check(lastFraction.value == 1, "progress ends at 100%")

    let leftovers = try FileManager.default.contentsOfDirectory(atPath: targetDir.path)
        .filter { $0.contains(".gubu-") }
    check(leftovers.isEmpty, "executor leaves no staging files behind")

    // Move across a volume boundary (forced copy-and-delete path).
    let moveSource = sourceDir.appendingPathComponent("top.txt")
    let movePlan = planner.plan(sources: [moveSource], to: targetDir, kind: .move, policy: .replace)
    let moveOutcome = TransferExecutor(moveStrategy: .copyAndDelete).execute(movePlan, kind: .move)
    check(moveOutcome.transferred.count == 1, "copy-and-delete move completes")
    check(!FileManager.default.fileExists(atPath: moveSource.path), "copy-and-delete move removes the source")
    check((try? String(contentsOf: targetDir.appendingPathComponent("top.txt"), encoding: .utf8)) == "top",
          "copy-and-delete move writes the target")

    // Cancellation inside a large file: nothing partial is left behind.
    let bigDir = root.appendingPathComponent("big", isDirectory: true)
    try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
    let big = bigDir.appendingPathComponent("big.bin")
    try Data(count: 16 << 20).write(to: big)
    let bigTargetDir = root.appendingPathComponent("bigdst", isDirectory: true)
    try FileManager.default.createDirectory(at: bigTargetDir, withIntermediateDirectories: true)

    let token = CancellationToken()
    let bigPlan = planner.plan(sources: [big], to: bigTargetDir, kind: .copy, policy: .replace)
    let cancelledOutcome = TransferExecutor().execute(
        bigPlan,
        kind: .copy,
        isCancelled: { token.isCancelled },
        progress: { value in
            if value.bytesCompleted > 0 { token.cancel() }
        }
    )
    check(cancelledOutcome.cancelled, "cancellation is reported")
    check(cancelledOutcome.transferred.isEmpty, "cancelled transfer reports nothing transferred")
    let bigLeftovers = try FileManager.default.contentsOfDirectory(atPath: bigTargetDir.path)
    check(bigLeftovers.isEmpty, "cancelled transfer leaves no partial file")
    check(FileManager.default.fileExists(atPath: big.path), "cancelled copy keeps the source")
} catch {
    failures += 1
    print("FAIL transfer engine: \(error)")
}

// MARK: - Search filter and archives

do {
    // In-folder search is a name filter, case- and diacritic-insensitive.
    let report = item("Report.txt")
    let photo = item("photo.png", directory: true)
    let second = item("REPORT-2.pdf")
    check(FileItemOrdering.filtered([report, photo, second], by: "report").count == 2, "search filters names case-insensitively")
    check(FileItemOrdering.filtered([report, photo], by: "  ").count == 2, "blank search keeps everything")
    check(FileItemOrdering.filtered([report, photo], by: "zzz").isEmpty, "search can match nothing")

    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("deep".utf8).write(to: folder.appendingPathComponent("deep.txt"))
    let single = root.appendingPathComponent("one.txt")
    try Data("one".utf8).write(to: single)

    let singleDestination = ArchiveCreator.destination(for: [single], in: root)
    check(singleDestination.lastPathComponent == "one.txt.zip", "single file archive is named name.zip")
    let folderDestination = ArchiveCreator.destination(for: [folder], in: root)
    check(folderDestination.lastPathComponent == "folder.zip", "single folder archive is named folder.zip")

    let destination = ArchiveCreator.destination(for: [single, folder], in: root)
    check(destination.lastPathComponent == "Archive.zip", "multi-item archive is Archive.zip")
    let result = try await ArchiveCreator().createArchive(containing: [single, folder], to: destination)
    check(FileManager.default.fileExists(atPath: destination.path), "zip archive is created")
    check(result.itemCount == 2, "zip archive reports its input count")
    let listing = try zipListing(destination)
    check(listing.contains("one.txt"), "zip keeps a selected file at the top level")
    check(listing.contains("folder/deep.txt"), "zip keeps a selected folder and its contents")

    let nextDestination = ArchiveCreator.destination(for: [single, folder], in: root)
    check(nextDestination.lastPathComponent == "Archive copy.zip", "zip naming avoids overwriting an archive")

    // A file whose name looks like a zip option ("-m" would delete the
    // originals after packing) is packed as a file and nothing is removed.
    let dashed = root.appendingPathComponent("-m")
    try Data("dash".utf8).write(to: dashed)
    let dashZip = root.appendingPathComponent("dash.zip")
    _ = try await ArchiveCreator().createArchive(containing: [dashed, single], to: dashZip)
    check(FileManager.default.fileExists(atPath: single.path) && FileManager.default.fileExists(atPath: dashed.path), "zip never removes the originals, whatever they are called")
    let dashListing = try zipListing(dashZip).split(separator: "\n")
    check(dashListing.contains("-m"), "a file called -m is packed as a file")
} catch {
    failures += 1
    print("FAIL search/archives: \(error)")
}

// MARK: - Advanced search

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("folder", isDirectory: true)
    let sub = folder.appendingPathComponent("sub", isDirectory: true)
    let empty = root.appendingPathComponent("empty", isDirectory: true)
    for directory in [folder, sub, empty] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try Data("needle in alpha".utf8).write(to: root.appendingPathComponent("alpha.txt"))
    try Data("other".utf8).write(to: root.appendingPathComponent("beta.md"))
    try Data("needle in gamma".utf8).write(to: folder.appendingPathComponent("gamma.txt"))
    try Data("delta".utf8).write(to: sub.appendingPathComponent("delta.txt"))
    try Data("needle hidden".utf8).write(to: root.appendingPathComponent(".hidden.txt"))

    // Single-level name search.
    var criteria = SearchCriteria(root: root, nameContains: "alpha", recursive: false)
    var outcome = await collectSearch(criteria)
    check(outcome.items.map(\.url.lastPathComponent) == ["alpha.txt"], "search finds a file by name in one level")
    check(outcome.summary?.matched == 1, "search summary counts matches")

    // Recursive content search skips hidden files by default.
    criteria = SearchCriteria(root: root, contentContains: "needle", recursive: true)
    outcome = await collectSearch(criteria)
    check(Set(outcome.items.map(\.url.lastPathComponent)) == ["alpha.txt", "gamma.txt"], "content search covers subfolders")
    check(!outcome.items.contains { $0.name == ".hidden.txt" }, "content search skips hidden files by default")

    // Including hidden finds the hidden file too.
    criteria.includeHidden = true
    outcome = await collectSearch(criteria)
    check(outcome.items.contains { $0.name == ".hidden.txt" }, "content search can include hidden files")

    // With Spotlight included, Gubu's own reading still finds text files
    // that are not indexed yet.
    criteria = SearchCriteria(root: root, contentContains: "needle", recursive: true, useSpotlight: true)
    outcome = await collectSearch(criteria)
    check(Set(outcome.items.map(\.url.lastPathComponent)) == ["alpha.txt", "gamma.txt"], "Spotlight search still reads text files itself")
    check(SearchEngine.spotlightQuery(for: "two  words") == #"kMDItemTextContent == "two*"cdw && kMDItemTextContent == "words*"cdw"#, "Spotlight query needs every word")
    check(SearchEngine.spotlightQuery(for: #"a"b*"#) == #"kMDItemTextContent == "a\"b\**"cdw"#, "Spotlight query escapes quotes and wildcards")
    check(SearchEngine.spotlightQuery(for: "   ").isEmpty, "Spotlight query is empty for blank text")
    check(SearchEngine.spotlightQuery(for: "Ab", caseSensitive: true) == #"kMDItemTextContent == "Ab*"dw"#, "Spotlight query can match case")

    // Match case: "needle" is lower case in the files.
    criteria = SearchCriteria(root: root, contentContains: "Needle", recursive: true, caseSensitive: true)
    outcome = await collectSearch(criteria)
    check(outcome.items.isEmpty, "case-sensitive content search skips other case")
    criteria = SearchCriteria(root: root, contentContains: "needle", recursive: true, caseSensitive: true)
    outcome = await collectSearch(criteria)
    check(Set(outcome.items.map(\.url.lastPathComponent)) == ["alpha.txt", "gamma.txt"], "case-sensitive content search finds same case")
    criteria = SearchCriteria(root: root, nameContains: "ALPHA", recursive: true, caseSensitive: true)
    outcome = await collectSearch(criteria)
    check(outcome.items.isEmpty, "case-sensitive name search skips other case")
    criteria = SearchCriteria(root: root, nameContains: "ALPHA", recursive: true)
    outcome = await collectSearch(criteria)
    check(outcome.items.map(\.url.lastPathComponent) == ["alpha.txt"], "name search ignores case by default")

    // Single-level content search must not descend.
    criteria = SearchCriteria(root: root, contentContains: "needle", recursive: false)
    outcome = await collectSearch(criteria)
    check(outcome.items.map(\.url.lastPathComponent) == ["alpha.txt"], "single-level content search stays in the folder")

    // Folders-only search.
    criteria = SearchCriteria(root: root, recursive: true, itemType: .folders)
    outcome = await collectSearch(criteria)
    check(outcome.items.allSatisfy(\.isDirectory), "folders-only search returns directories")
    check(Set(outcome.items.map(\.url.lastPathComponent)) == ["folder", "sub", "empty"], "folders-only search walks the tree")

    // Extension filter.
    criteria = SearchCriteria(root: root, recursive: true, extensions: ["md"])
    outcome = await collectSearch(criteria)
    check(outcome.items.map(\.url.lastPathComponent) == ["beta.md"], "extension filter limits results")

    // Result cap.
    criteria = SearchCriteria(root: root, recursive: true, maxResults: 1)
    outcome = await collectSearch(criteria)
    check(outcome.items.count == 1 && outcome.summary?.truncated == true, "search stops at the result limit")

    // Cancellation before the scan starts.
    let token = CancellationToken()
    token.cancel()
    outcome = await collectSearch(
        SearchCriteria(root: root, recursive: true),
        cancellation: token
    )
    check(outcome.summary?.cancelled == true, "search reports cancellation")
    check(outcome.items.isEmpty, "cancelled search returns no items")

    // Search results provider drops entries that disappeared since the search.
    let providerFiles = [
        root.appendingPathComponent("alpha.txt"),
        root.appendingPathComponent("beta.md")
    ]
    let providerItems = providerFiles.compactMap { LocalFileProvider().item(at: $0) }
    let provider = SearchResultsProvider(items: providerItems)
    var listed = try await provider.list(root, options: ListOptions(showHidden: false))
    check(listed.count == 2, "results provider lists the captured items")
    try FileManager.default.removeItem(at: providerFiles[0])
    listed = try await provider.list(root, options: ListOptions(showHidden: false))
    check(listed.count == 1, "results provider drops removed items on reload")
} catch {
    failures += 1
    print("FAIL advanced search: \(error)")
}

// MARK: - Batch rename

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let alpha = root.appendingPathComponent("alpha.txt")
    let beta = root.appendingPathComponent("beta.txt")
    let gamma = root.appendingPathComponent("gamma.md")
    try Data("A".utf8).write(to: alpha)
    try Data("B".utf8).write(to: beta)
    try Data("G".utf8).write(to: gamma)

    let planner = BatchRenamePlanner()
    var plan = planner.plan(
        urls: [alpha, beta, gamma],
        options: BatchRenameOptions(template: "{name}-{nn}{ext}", startNumber: 1, numberPadding: 2)
    )
    check(plan.entries.map(\.proposedName) == ["alpha-01.txt", "beta-02.txt", "gamma-03.md"], "batch template numbers in name order")

    plan = planner.plan(
        urls: [alpha],
        options: BatchRenameOptions(find: "a", replace: "X")
    )
    check(plan.entries.first?.proposedName == "XlphX.txt", "batch find/replace is case-insensitive by default")

    plan = planner.plan(
        urls: [alpha],
        options: BatchRenameOptions(find: "A", replace: "X", caseSensitive: true)
    )
    check(plan.entries.first?.proposedName == "alpha.txt", "case-sensitive find skips lowercase matches")
    check(plan.hasChanges == false, "an unchanged plan reports no changes")

    let dottedFolder = root.appendingPathComponent("Docs.v1", isDirectory: true)
    try FileManager.default.createDirectory(at: dottedFolder, withIntermediateDirectories: true)
    plan = planner.plan(
        urls: [dottedFolder],
        options: BatchRenameOptions(template: "{name}-{n}")
    )
    check(plan.entries.first?.proposedName == "Docs.v1-1", "folders keep dots in their base name")

    let dirA = root.appendingPathComponent("A", isDirectory: true)
    let dirB = root.appendingPathComponent("B", isDirectory: true)
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    let fileA = dirA.appendingPathComponent("a.txt")
    let fileB = dirB.appendingPathComponent("b.txt")
    try Data("a".utf8).write(to: fileA)
    try Data("b".utf8).write(to: fileB)
    plan = planner.plan(
        urls: [fileA, fileB],
        options: BatchRenameOptions(template: "same.txt")
    )
    check(plan.isValid, "the same new name is allowed in different folders")

    let existing = root.appendingPathComponent("existing.txt")
    try Data("E".utf8).write(to: existing)
    plan = planner.plan(
        urls: [alpha],
        options: BatchRenameOptions(template: "existing.txt")
    )
    check(plan.entries.first?.issue != nil, "batch rename refuses to overwrite an existing name")

    plan = planner.plan(
        urls: [alpha, beta],
        options: BatchRenameOptions(template: "same.txt")
    )
    check(plan.entries.allSatisfy { $0.issue != nil }, "batch rename refuses duplicate proposed names")

    plan = planner.plan(
        urls: [alpha],
        options: BatchRenameOptions(template: "bad/name{ext}")
    )
    check(plan.entries.first?.issue != nil, "batch rename rejects slashes")

    let executablePlan = planner.plan(
        urls: [alpha, beta, gamma],
        options: BatchRenameOptions(template: "{name}-renamed{ext}")
    )
    check(executablePlan.isValid, "a clean plan is valid")
    let pairs = try BatchRenameExecutor().execute(executablePlan)
    check(pairs.count == 3, "executor reports one pair per renamed item")
    check(FileManager.default.fileExists(atPath: root.appendingPathComponent("alpha-renamed.txt").path), "executor writes the new name")
    check(!FileManager.default.fileExists(atPath: alpha.path), "executor removes the old name")
    check(
        (try? String(contentsOf: root.appendingPathComponent("beta-renamed.txt"), encoding: .utf8)) == "B",
        "executor preserves contents"
    )

    // Swapping two names must go through staging, not overwrite half-way.
    let swapA = root.appendingPathComponent("swapA.txt")
    let swapB = root.appendingPathComponent("swapB.txt")
    try Data("one".utf8).write(to: swapA)
    try Data("two".utf8).write(to: swapB)
    let swapPlan = BatchRenamePlan(entries: [
        BatchRenameEntry(
            source: swapA,
            originalName: "swapA.txt",
            proposedName: "swapB.txt",
            issue: nil
        ),
        BatchRenameEntry(
            source: swapB,
            originalName: "swapB.txt",
            proposedName: "swapA.txt",
            issue: nil
        )
    ])
    _ = try BatchRenameExecutor().execute(swapPlan)
    check(
        (try? String(contentsOf: swapB, encoding: .utf8)) == "one"
            && (try? String(contentsOf: swapA, encoding: .utf8)) == "two",
        "executor swaps names without losing data"
    )
} catch {
    failures += 1
    print("FAIL batch rename: \(error)")
}

// MARK: - Remote listings

do {
    let base = RemoteURL.make(
        scheme: "sftp",
        username: "demo",
        host: "example.com",
        port: 22,
        path: "/home/demo"
    )
    let parser = UnixListingParser()
    let listing = """
    sftp> ls -la "/home/demo"
    drwx------ 2 demo users          0 Mar 31  2023 pub
    -rw------- 1 demo users        379 Sep 19  2023 readme.txt
    lrwxrwxrwx 1 demo users          8 Aug 20  2004 link -> target.txt
    -rw-r--r-- 1 demo users         12 Oct 27 13:07 .hidden
    total 4
    """
    let items = parser.items(from: listing, base: base, showHidden: false)
    check(items.count == 3, "remote listing skips prompts, totals and hidden files")
    check(items.first(where: { $0.name == "pub" })?.isDirectory == true, "remote listing detects folders")
    check(items.first(where: { $0.name == "readme.txt" })?.size == 379, "remote listing reads sizes")
    check(items.first(where: { $0.name == "link" })?.isSymlink == true, "remote listing detects symlinks")
    check(items.first(where: { $0.name == "link" })?.url.lastPathComponent == "link", "symlink targets are stripped from names")
    check(
        parser.items(from: listing, base: base, showHidden: true).contains { $0.name == ".hidden" },
        "remote listing can include hidden files"
    )

    let macListing = """
    drwxr-xr-x    ? demo  wheel         128 Dec 18 02:34 /home/demo/.
    drwxr-xr-x    ? demo  wheel         352 Dec 18 02:34 /home/demo/..
    -rw-r--r--    ? demo  wheel          11 Dec 18 02:34 /home/demo/server file.txt
    drwxr-xr-x    ? demo  wheel          96 Dec 18 02:34 /home/demo/folder
    """
    let macItems = parser.items(from: macListing, base: base, showHidden: true)
    check(macItems.map(\.name).sorted() == ["folder", "server file.txt"], "listings with full paths and \"?\" link counts (macOS sftp-server) are read")

    do {
        let calendar = Calendar.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 3))!
        let recent = UnixListingParser.parseRecentDate("Dec 18 02:34", now: now)
        check(recent.map { calendar.dateComponents([.year, .month, .day, .hour, .minute], from: $0) }
              == DateComponents(year: 2026, month: 12, day: 18, hour: 2, minute: 34),
              "remote dates without a year keep their day and time")
        let lastYear = UnixListingParser.parseRecentDate("Dec 30 10:00", now: calendar.date(from: DateComponents(year: 2027, month: 1, day: 5))!)
        check(lastYear.map { calendar.component(.year, from: $0) } == 2026, "remote dates without a year are never in the future")
    }

    let ftpListing = """
    lrwxrwxrwx    1 0        0               8 Aug 20  2004 CRYPTO.README -> .message
    -rw-r--r--    1 0        0           17864 Oct 23  2003 MISSING-FILES
    drwxrwxr-x  326 0        3003        12288 Jan 21  2026 gnu
    """
    let ftpItems = parser.items(from: ftpListing, base: base, showHidden: false)
    check(ftpItems.count == 3, "FTP LIST output is parsed with the same parser")
    check(ftpItems.first(where: { $0.name == "gnu" })?.isDirectory == true, "FTP folders are recognized")

    // The server picks the names: none may point out of its folder.
    let hostile = """
    -rw-r--r-- 1 demo users 12 Oct 27 13:07 ../../.zshenv
    -rw-r--r-- 1 demo users 12 Oct 27 13:07 sub/file.txt
    -rw-r--r-- 1 demo users 12 Oct 27 13:07 fine.txt
    """
    check(parser.items(from: hostile, base: base, showHidden: true).map(\.name) == ["fine.txt"], "remote names with a path in them are dropped")

    check(base.host == "example.com" && base.user == "demo", "remote URLs keep host and user")
    check(RemoteURL.child(base, "file name.txt").lastPathComponent == "file name.txt", "remote children keep spaces")

    let connection = RemoteConnection(
        proto: .sftp,
        host: "example.com",
        username: "demo",
        password: "secret"
    )
    check(connection.displayName.contains("demo@example.com"), "remote connections have a display name")
    check(RemoteProtocol.ftps.defaultPort == 21, "FTPS uses the FTP port")
}

// MARK: - WebDAV listings

do {
    let base = URL(string: "http://example.com/dav/")!
    let xml = """
    <?xml version="1.0" encoding="utf-8"?>
    <D:multistatus xmlns:D="DAV:">
      <D:response>
        <D:href>/dav/</D:href>
        <D:propstat><D:prop>
          <D:displayname>dav</D:displayname>
          <D:resourcetype><D:collection/></D:resourcetype>
        </D:prop></D:propstat>
      </D:response>
      <D:response>
        <D:href>/dav/Notes/</D:href>
        <D:propstat><D:prop>
          <D:displayname>Notes</D:displayname>
          <D:resourcetype><D:collection/></D:resourcetype>
        </D:prop></D:propstat>
      </D:response>
      <D:response>
        <D:href>/dav/readme.txt</D:href>
        <D:propstat><D:prop>
          <D:displayname>readme.txt</D:displayname>
          <D:resourcetype/>
          <D:getcontentlength>42</D:getcontentlength>
          <D:getcontenttype>text/plain</D:getcontenttype>
          <D:getlastmodified>Mon, 27 Oct 2026 12:00:00 GMT</D:getlastmodified>
        </D:prop></D:propstat>
      </D:response>
      <D:response>
        <D:href>/dav/.hidden</D:href>
        <D:propstat><D:prop>
          <D:displayname>.hidden</D:displayname>
          <D:resourcetype/>
          <D:getcontentlength>1</D:getcontentlength>
        </D:prop></D:propstat>
      </D:response>
    </D:multistatus>
    """
    let parser = WebDAVListingParser()
    let items = parser.items(from: Data(xml.utf8), base: base, showHidden: false)
    check(items.count == 2, "WebDAV parser skips the collection itself and hidden entries")
    check(items.first(where: { $0.name == "Notes" })?.isDirectory == true, "WebDAV collections become folders")
    check(items.first(where: { $0.name == "readme.txt" })?.size == 42, "WebDAV parser reads content lengths")
    check(items.first(where: { $0.name == "readme.txt" })?.modified != nil, "WebDAV parser reads modification dates")
    check(
        parser.items(from: Data(xml.utf8), base: base, showHidden: true).contains { $0.name == ".hidden" },
        "WebDAV parser can include hidden entries"
    )

    let connection = RemoteConnection(proto: .webdav, host: "example.com")
    let hostileXML = xml.replacingOccurrences(of: "<D:displayname>readme.txt</D:displayname>", with: "<D:displayname>../../.zshenv</D:displayname>")
    check(!parser.items(from: Data(hostileXML.utf8), base: base, showHidden: true).contains { $0.name.contains("/") }, "WebDAV names with a path in them are dropped")

    check(connection.rootURL.scheme == "http", "WebDAV uses HTTP URLs")
    check(connection.proto.defaultPort == 80, "WebDAV defaults to port 80")
    check(RemoteProtocol.webdavs.defaultPort == 443 && RemoteProtocol.webdavs.urlScheme == "https",
          "WebDAV over TLS uses HTTPS and port 443")
}

// MARK: - Cloud drives

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home", isDirectory: true)
    let cloudStorage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
    for path in [
        "Library/Mobile Documents/com~apple~CloudDocs",
        "Dropbox",
        "Library/CloudStorage/GoogleDrive-me@example.com",
        "Library/CloudStorage/OneDrive-Personal",
        "Library/CloudStorage/Box-Box"
    ] {
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(path, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    let drives = CloudDriveLocator().locate(home: home, cloudStorage: cloudStorage)
    let names = drives.map(\.name)
    check(names.contains("iCloud Drive"), "cloud locator finds iCloud Drive")
    check(names.contains("Google Drive (me@example.com)"), "cloud locator labels Google Drive accounts")
    check(names.contains("OneDrive (Personal)"), "cloud locator labels OneDrive accounts")
    check(names.contains("Box (Box)") || names.contains("Box"), "cloud locator finds Box")
    check(Set(drives.map(\.url.path)).count == drives.count, "cloud drives are de-duplicated")
} catch {
    failures += 1
    print("FAIL cloud drives: \(error)")
}

// MARK: - Remote bookmarks

do {
    let suite = "GubuSelfTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = RemoteBookmarkStore(defaults: defaults, storageKey: "bookmarks")
    let connection = RemoteConnection(
        proto: .ftp,
        host: "example.com",
        port: 2121,
        username: "demo",
        password: "secret",
        path: "/files"
    )
    let bookmark = RemoteBookmark(connection: connection)
    check(bookmark.name.contains("demo@example.com"), "bookmarks have a readable name")
    check(bookmark.connection.password.isEmpty, "bookmarks never keep passwords")

    store.add(bookmark)
    check(store.load().count == 1, "a server bookmark is saved")

    var replacement = RemoteBookmark(connection: connection)
    replacement.name = "Renamed server"
    store.add(replacement)
    check(store.load().count == 1, "saving the same server/path replaces the bookmark")
    check(store.load().first?.name == "Renamed server", "replacement keeps the new label")

    var other = RemoteBookmark(connection: connection)
    other.path = "/other"
    store.add(other)
    check(store.load().count == 2, "different paths create separate bookmarks")

    store.remove(replacement.id)
    check(store.load().count == 1, "bookmarks can be removed")
    store.removeAll()
    check(store.load().isEmpty, "all bookmarks can be forgotten")

    let sftp = RemoteConnection(
        proto: .sftp,
        host: "sftp.example.com",
        username: "demo",
        identityFile: "~/.ssh/id_ed25519"
    )
    check(sftp.identityFile == "~/.ssh/id_ed25519", "connections carry an SSH key path")
    let sftpBookmark = RemoteBookmark(connection: sftp)
    check(sftpBookmark.identityFile == "~/.ssh/id_ed25519", "bookmarks keep the SSH key path")
    check(sftpBookmark.connection.identityFile == "~/.ssh/id_ed25519", "bookmarks restore the SSH key path")
    check(sftpBookmark.connection.password.isEmpty, "restored connections still omit passwords")

    let legacy = #"[{"id":"8E2F0A1C-6B3D-4A3F-9C2E-6D0B1A5E7C11","name":"Old","proto":"sftp","host":"h","port":22,"username":"u","path":"/"}]"#
    check(
        (try? JSONDecoder().decode([RemoteBookmark].self, from: Data(legacy.utf8)))?.first?.identityFile == nil,
        "older bookmarks without a key path still decode"
    )
}

// MARK: - Folder comparison and sync

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let left = root.appendingPathComponent("left", isDirectory: true)
    let right = root.appendingPathComponent("right", isDirectory: true)
    for directory in [left, right, left.appendingPathComponent("sub", isDirectory: true)] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    try Data("same".utf8).write(to: left.appendingPathComponent("same.txt"))
    try Data("same".utf8).write(to: right.appendingPathComponent("same.txt"))
    try Data("left-only".utf8).write(to: left.appendingPathComponent("left.txt"))
    try Data("right-only".utf8).write(to: right.appendingPathComponent("right.txt"))
    try Data("old".utf8).write(to: left.appendingPathComponent("changed.txt"))
    try Data("new value".utf8).write(to: right.appendingPathComponent("changed.txt"))
    try Data("nested".utf8).write(to: left.appendingPathComponent("sub/nested.txt"))

    let comparator = FolderComparator()
    let result = try comparator.compare(left: left, right: right)
    check(result.leftOnlyCount == 3, "folder compare counts left-only files and folders")
    check(result.rightOnlyCount == 1, "folder compare counts right-only files")
    check(result.differentCount == 1, "folder compare finds changed files")
    check(result.sameCount == 1, "folder compare counts identical files")
    check(
        result.entries.first(where: { $0.relativePath == "changed.txt" })?.status == .different,
        "changed files are marked different"
    )

    // Same size and date, different bytes: still a difference.
    let stamp = Date(timeIntervalSince1970: 1_700_000_000)
    for (side, text) in [(left, "a"), (right, "b")] {
        let file = side.appendingPathComponent("same-stamp.txt")
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
    }
    let stamped = try comparator.compare(left: left, right: right)
    check(
        stamped.entries.first(where: { $0.relativePath == "same-stamp.txt" })?.status == .different,
        "files with equal size and date but other bytes are different"
    )
    try FileManager.default.removeItem(at: left.appendingPathComponent("same-stamp.txt"))
    try FileManager.default.removeItem(at: right.appendingPathComponent("same-stamp.txt"))

    let sync = FolderSync()
    let leftToRight = sync.copy(
        result.entries.filter { $0.left != nil },
        direction: .leftToRight,
        leftRoot: left,
        rightRoot: right
    )
    check(leftToRight.failures.isEmpty, "left-to-right sync succeeds")
    check(
        (try? String(contentsOf: right.appendingPathComponent("left.txt"), encoding: .utf8)) == "left-only",
        "sync copies a left-only file"
    )
    check(
        (try? String(contentsOf: right.appendingPathComponent("sub/nested.txt"), encoding: .utf8)) == "nested",
        "sync recreates nested folders"
    )
    check(
        (try? String(contentsOf: right.appendingPathComponent("changed.txt"), encoding: .utf8)) == "old",
        "sync replaces a changed file"
    )

    let after = try comparator.compare(left: left, right: right)
    check(after.leftOnlyCount == 0, "nothing remains only on the left after sync")
    check(after.differentCount == 0, "no differences remain after sync")

    let rightToLeft = sync.copy(
        after.entries.filter { $0.right != nil },
        direction: .rightToLeft,
        leftRoot: left,
        rightRoot: right
    )
    check(rightToLeft.failures.isEmpty, "right-to-left sync succeeds")
    check(
        (try? String(contentsOf: left.appendingPathComponent("right.txt"), encoding: .utf8)) == "right-only",
        "sync can copy in the other direction"
    )
} catch {
    failures += 1
    print("FAIL folder comparison: \(error)")
}

// MARK: - Archive browsing

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let payload = root.appendingPathComponent("payload", isDirectory: true)
    let sub = payload.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data("deep".utf8).write(to: sub.appendingPathComponent("deep.txt"))
    try Data("top".utf8).write(to: payload.appendingPathComponent("top.txt"))

    let zip = root.appendingPathComponent("payload.zip")
    _ = try await ArchiveCreator().createArchive(containing: [payload], to: zip)
    let reader = try ArchiveReader(url: zip)
    let entries = try await reader.entries()
    check(entries.contains { $0.path == "payload/top.txt" && !$0.isDirectory }, "zip reader lists files")
    check(entries.contains { $0.path == "payload/sub" && $0.isDirectory }, "zip reader synthesizes folders")
    check(entries.first(where: { $0.path == "payload/top.txt" })?.size == 3, "zip reader reads sizes")

    let provider = ArchiveFileProvider(reader: reader, entries: entries)
    let roots = try await provider.list(provider.root, options: ListOptions())
    check(roots.first(where: { $0.name == "payload" })?.isDirectory == true, "archive provider lists the root folder")
    let payloadURL = provider.root.appendingPathComponent("payload")
    let children = try await provider.list(payloadURL, options: ListOptions())
    check(children.contains { $0.name == "sub" && $0.isDirectory }, "archive provider browses nested folders")

    let extracted = root.appendingPathComponent("extracted.txt")
    try await provider.extract("payload/top.txt", to: extracted)
    check((try? String(contentsOf: extracted, encoding: .utf8)) == "top", "archive provider extracts a file")

    let tar = root.appendingPathComponent("payload.tar")
    let tarProcess = Process()
    tarProcess.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tarProcess.currentDirectoryURL = root
    tarProcess.arguments = ["-cf", tar.path, "payload"]
    try tarProcess.run()
    tarProcess.waitUntilExit()
    let tarEntries = try await ArchiveReader(url: tar).entries()
    check(tarEntries.contains { $0.path == "payload/top.txt" }, "tar reader lists files")
} catch {
    failures += 1
    print("FAIL archive browsing: \(error)")
}

// MARK: - Editor preference

do {
    let suite = "dev.gubu.selftest.editor-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = EditorStore(defaults: defaults, storageKey: "editor")
    check(store.applicationPath == nil, "no custom editor is stored by default")
    check(store.displayName == "TextEdit", "the default editor is TextEdit")
    check(!store.isCustomized, "the default editor is not customized")

    let custom = FileManager.default.temporaryDirectory
        .appendingPathComponent("GubuEditor-\(UUID().uuidString).app", isDirectory: true)
    try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: custom) }
    store.setApplicationPath(custom.path)
    check(store.resolvedApplicationPath == custom.path, "a chosen editor is used")
    check(store.displayName == custom.deletingPathExtension().lastPathComponent, "the editor name is shown")
    check(store.isCustomized, "a chosen editor is marked as customized")

    let reloaded = EditorStore(defaults: defaults, storageKey: "editor")
    check(reloaded.resolvedApplicationPath == custom.path, "the editor choice persists")

    reloaded.setApplicationPath("/missing/Nowhere.app")
    check(
        reloaded.resolvedApplicationPath == EditorStore.defaultApplicationPath,
        "a missing editor falls back to TextEdit"
    )

    reloaded.resetToDefault()
    check(reloaded.applicationPath == nil, "reset forgets the custom editor")
    check(!reloaded.isCustomized, "reset returns to the default")
}

// MARK: - Themes

do {
    check(Set(Theme.builtIn.map(\.id)).count == Theme.builtIn.count, "theme identifiers are unique")
    check(Theme.theme(withID: "nord")?.name == "Nord", "theme lookup resolves built-ins")
    check(Theme.theme(withID: "does-not-exist") == nil, "unknown theme identifiers do not resolve")
    check(Theme.gubu.background == nil && Theme.gubu.selection == nil && Theme.gubu.accent == nil, "the Gubu theme leaves colors to AppKit and the logo orange")
    check(Theme.system.accent == "system:accent" && SystemColorName(reference: "system:accent") == .accent, "the System theme takes the system accent")
    check(Theme.gubu.id == "system", "the Gubu theme keeps the old identifier")
    check(Theme.gubu.appearance == .system && Theme.gubuLight.appearance == .light && Theme.gubuDark.appearance == .dark, "Gubu follows macOS, and has a light and a dark twin")
    check(Theme.gubuLight.background == nil && Theme.gubuDark.accent == nil, "the twins have Gubu's colors")
    check(Theme.nord.appearance == .dark, "nord is a dark theme")
    check(Theme.solarizedLight.appearance == .light, "solarized light is a light theme")
    check(Theme.graphite.background != nil && Theme.graphite.selection != nil, "graphite defines row colors")

    let suite = "dev.gubu.selftest.theme-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)

    let store = ThemeStore(defaults: defaults, storageKey: "theme")
    check(store.current.id == Theme.gubu.id, "theme store defaults to Gubu")
    store.select(Theme.nord)
    check(store.current.id == Theme.nord.id, "theme store updates the current theme")

    let reloaded = ThemeStore(defaults: defaults, storageKey: "theme")
    check(reloaded.current.id == Theme.nord.id, "theme store persists the selection")

    defaults.set("missing-theme", forKey: "theme")
    let unknown = ThemeStore(defaults: defaults, storageKey: "theme")
    check(unknown.current.id == Theme.gubu.id, "unknown stored theme falls back to Gubu")

    unknown.select(Theme.graphite)
    check(defaults.string(forKey: "theme") == Theme.graphite.id, "theme selection is written back")

    // Custom themes: saved, found, edited, persisted, deleted.
    var mine = Theme.crazy.customCopy(named: "Mine")
    mine.accent = "112233"
    unknown.save(mine)
    check(!mine.isBuiltIn && unknown.theme(withID: mine.id)?.accent == "112233", "a custom theme is saved and found")
    unknown.select(mine)
    mine.selection = "system:blue"
    mine.previewBackground = "101010"
    mine.sidebarBackground = "system:window"
    mine.windowBackground = "202020"
    mine.tabBackground = "system:purple"
    unknown.save(mine)
    check(unknown.current.selection == "system:blue", "editing the selected custom theme updates the current theme")
    let again = ThemeStore(defaults: defaults, storageKey: "theme")
    check(again.custom.count == 1 && again.current.id == mine.id && again.current.selection == "system:blue", "custom themes and their selection survive a relaunch")
    check(again.current.previewBackground == "101010" && again.current.sidebarBackground == "system:window", "preview and sidebar colors are saved with a theme")
    check(again.current.windowBackground == "202020" && again.current.tabBackground == "system:purple", "window and tab colors are saved with a theme")
    check(Theme.gubu.previewBackground == nil && Theme.gubu.sidebarBackground == nil && Theme.crazy.sidebarBackground != nil, "Gubu keeps the system preview and sidebar; Crazy colors them")
    again.delete(id: mine.id)
    check(again.custom.isEmpty && again.current.id == Theme.gubu.id, "deleting the selected custom theme falls back to Gubu")
    defaults.removePersistentDomain(forName: suite)
}

// MARK: - Git integration

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", root.path] + arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(
                decoding: errors.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            )
            throw NSError(domain: "git", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }
    }

    try git(["init", "-q"])
    try git(["config", "user.email", "selftest@example.com"])
    try git(["config", "user.name", "Self Test"])

    let file = root.appendingPathComponent("tracked.txt")
    try Data("one".utf8).write(to: file)
    try Data("loose".utf8).write(to: root.appendingPathComponent("untracked.txt"))

    let detected = await GitClient.repositoryRoot(containing: root)
    check(detected?.standardizedFileURL.path == root.standardizedFileURL.path, "git locates the repository root")
    let outside = await GitClient.repositoryRoot(containing: FileManager.default.temporaryDirectory)
    check(outside == nil, "git reports non-repositories as nil")

    let initial = try await GitClient.snapshot(at: root)
    check(initial.isDirty, "snapshot reports untracked files")
    check(initial.entriesByPath["untracked.txt"]?.isUntracked == true, "untracked file is flagged")
    check(initial.branch == "main" || initial.branch == "master", "snapshot reads the branch name")
    check(initial.relativePath(of: file) == "tracked.txt", "snapshot maps paths inside the repository")
    check(initial.relativePath(of: URL(fileURLWithPath: "/tmp/elsewhere.txt")) == nil, "snapshot rejects paths outside the repository")

    try await GitClient.stage(["tracked.txt", "untracked.txt"], at: root)
    let staged = try await GitClient.snapshot(at: root)
    check(staged.entriesByPath["tracked.txt"]?.hasStagedChanges == true, "staging marks a file as staged")
    check(staged.entriesByPath["tracked.txt"]?.badgeLetter == "A", "staged file gets an added badge")

    try await GitClient.unstage(["tracked.txt"], at: root)
    let unstaged = try await GitClient.snapshot(at: root)
    check(unstaged.entriesByPath["tracked.txt"]?.hasStagedChanges == false, "unstaging clears the staged flag")

    try await GitClient.stageAll(at: root)
    let hash = try await GitClient.commit(message: "Initial commit", at: root)
    check(!hash.isEmpty, "commit returns a short hash")
    let clean = try await GitClient.snapshot(at: root)
    check(!clean.isDirty, "commit leaves a clean tree")
    check(clean.summaryText.contains("clean"), "clean summary mentions clean")

    let log = try await GitClient.recentCommits(at: root)
    check(log.first?.subject == "Initial commit", "recent commits are parsed")

    try Data("two".utf8).write(to: file)
    let modified = try await GitClient.snapshot(at: root)
    check(modified.entriesByPath["tracked.txt"]?.hasUnstagedChanges == true, "modification appears as unstaged")
    check(modified.entriesByPath["tracked.txt"]?.badgeLetter == "M", "modified file gets a modified badge")
    check(modified.entriesByPath["tracked.txt"]?.summary.contains("Modified") == true, "status summary describes the change")

    try await GitClient.discardChanges(["tracked.txt"], at: root)
    check((try? String(contentsOf: file, encoding: .utf8)) == "one", "discard restores tracked content")

    try git(["mv", "tracked.txt", "renamed.txt"])
    let renamed = try await GitClient.snapshot(at: root)
    check(renamed.entriesByPath["renamed.txt"]?.originalPath == "tracked.txt", "rename records the original path")
    check(renamed.entriesByPath["renamed.txt"]?.badgeLetter == "R", "renamed file gets a renamed badge")

    try await GitClient.stageAll(at: root)
    try await GitClient.commit(message: "Rename", at: root)
    try git(["checkout", "-q", "-b", "feature"])
    let feature = try await GitClient.snapshot(at: root)
    check(feature.branch == "feature", "branch switch is reflected")

    let parsed = GitClient.parseStatus("R  renamed.txt\0tracked.txt\0 M other.txt\0?? new.txt\0")
    check(parsed.count == 3, "porcelain parser splits records")
    check(parsed.first(where: { $0.path == "renamed.txt" })?.originalPath == "tracked.txt", "porcelain parser reads rename sources")
    check(parsed.first(where: { $0.path == "new.txt" })?.isUntracked == true, "porcelain parser flags untracked files")
} catch {
    failures += 1
    print("FAIL git integration: \(error)")
}

// MARK: - Folder sizes

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("abc".utf8).write(to: root.appendingPathComponent("a.txt"))
    let sub = root.appendingPathComponent("sub", isDirectory: true)
    let deep = sub.appendingPathComponent("deep", isDirectory: true)
    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    try Data("12345".utf8).write(to: sub.appendingPathComponent("b.txt"))
    try Data("1234567".utf8).write(to: deep.appendingPathComponent("c.txt"))
    let empty = root.appendingPathComponent("empty", isDirectory: true)
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

    let total = await FolderSizer.size(of: root)
    check(total == 15, "folder sizes add every nested file")
    let emptySize = await FolderSizer.size(of: empty)
    check(emptySize == 0, "empty folders have a zero size")
    let subSize = await FolderSizer.size(of: sub)
    check(subSize == 12, "subfolder sizes only include their own contents")

    try FileManager.default.createSymbolicLink(
        at: sub.appendingPathComponent("link"),
        withDestinationURL: root.appendingPathComponent("a.txt")
    )
    let withLink = await FolderSizer.size(of: root)
    check(withLink == 15, "symlinks are not followed or counted")

    let missing = root.appendingPathComponent("missing", isDirectory: true)
    let missingSize = await FolderSizer.size(of: missing)
    check(missingSize == nil, "missing folders have no size")
}

// MARK: - Unique destinations

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("report.txt")
    try Data("one".utf8).write(to: file)

    let free = root.appendingPathComponent("fresh.txt")
    check(FileTransfer.uniqueDestination(for: free) == free, "a free name is kept as is")
    check(FileTransfer.uniqueDestination(for: file).lastPathComponent == "report copy.txt", "an existing name becomes a copy")
    try Data("two".utf8).write(to: root.appendingPathComponent("report copy.txt"))
    check(FileTransfer.uniqueDestination(for: file).lastPathComponent == "report copy 2.txt", "later copies are numbered")

    // A dot in a folder's name starts no extension, unless it is a package.
    func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let version = try folder("Aurora-1.0")
    check(FileTransfer.uniqueDestination(for: version).lastPathComponent == "Aurora-1.0 copy", "a folder's name with a dot is kept whole")
    check(ArchiveExtractor.uniqueURL(version, isFolder: true).lastPathComponent == "Aurora-1.0 2", "also when it is numbered")
    let app = try folder("Notes.app")
    check(FileTransfer.uniqueDestination(for: app).lastPathComponent == "Notes copy.app", "an app keeps its extension")
    check(FileTransfer.uniqueDestination(for: version, isFolder: false).lastPathComponent == "Aurora-1 copy.0", "a file of that name has an extension")
    let source = try folder("from/Aurora-1.0")
    try Data("x".utf8).write(to: source.appendingPathComponent("a.txt"))
    let zip = root.appendingPathComponent("Aurora-1.0.zip")
    let ditto = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-c", "-k", "--keepParent", source.path, zip.path])
    ditto.waitUntilExit()
    let secondTime = try ArchiveExtractor.extractHere(zip)
    check(secondTime.lastPathComponent == "Aurora-1.0 2", "an archive unpacked a second time gets a 2 behind its folder's name")
}

// MARK: - Undo records

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let performer = OperationUndo()

    // Move: undoing puts the item back where it came from.
    let from = root.appendingPathComponent("from.txt")
    let to = root.appendingPathComponent("to.txt")
    try Data("payload".utf8).write(to: from)
    try FileManager.default.moveItem(at: from, to: to)
    let moveRecord = FileOperationRecord(kind: .move, pairs: [.init(source: from, target: to)])
    check(moveRecord.title == "Move “from.txt”", "move record has a menu title")
    let moveBack = try await performer.perform(moveRecord, forward: false)
    check(FileManager.default.fileExists(atPath: from.path), "undoing a move restores the source")
    check(!FileManager.default.fileExists(atPath: to.path), "undoing a move removes the target")
    check(moveBack.kind == .move && moveBack.pairs.first?.source == to, "undoing a move yields the reverse move")

    // Redo applies the stored inverse backwards, which moves it forward again.
    let moveForward = try await performer.perform(moveBack, forward: false)
    check(FileManager.default.fileExists(atPath: to.path), "redoing a move writes the target again")
    check(moveForward.pairs.first?.source == from, "redoing a move yields the original move")
    _ = try await performer.perform(moveForward, forward: false)

    // Copy: undoing trashes what was created.
    let copyTarget = root.appendingPathComponent("copy.txt")
    try FileManager.default.copyItem(at: from, to: copyTarget)
    let copyRecord = FileOperationRecord(kind: .copy, pairs: [.init(source: from, target: copyTarget)])
    let copyUndo = try await performer.perform(copyRecord, forward: false)
    check(!FileManager.default.fileExists(atPath: copyTarget.path), "undoing a copy removes the copy")
    check(copyUndo.kind == .trash, "undoing a copy remembers the trashed item")
    if let trashURL = copyUndo.pairs.first?.target {
        check(FileManager.default.fileExists(atPath: trashURL.path), "the copy landed in the Trash")
        try? FileManager.default.removeItem(at: trashURL)
    }

    // Trash: undoing restores the item from the Trash.
    let doomed = root.appendingPathComponent("doomed.txt")
    try Data("bye".utf8).write(to: doomed)
    let trashed = try await LocalFileProvider().trash(doomed)
    let trashRecord = FileOperationRecord(kind: .trash, pairs: [.init(source: doomed, target: trashed)])
    let restoreRecord = try await performer.perform(trashRecord, forward: false)
    check(FileManager.default.fileExists(atPath: doomed.path), "undoing a trash restores the item")
    check(!FileManager.default.fileExists(atPath: trashed.path), "the trashed copy is gone after restore")
    check(restoreRecord.kind == .move, "undoing a trash yields a move out of the Trash")
    let reTrashed = try await performer.perform(restoreRecord, forward: false)
    check(FileManager.default.fileExists(atPath: doomed.path) == false, "redoing a trash removes the item again")
    if let trashURL = reTrashed.pairs.first?.target {
        try? FileManager.default.removeItem(at: trashURL)
    }

    // A copy that replaced something: undo brings the replaced item back,
    // redo replaces it again, and a second undo brings it back once more.
    let slot = root.appendingPathComponent("slot.txt")
    let parked = root.appendingPathComponent("parked-original.txt")
    try Data("original".utf8).write(to: parked)
    try Data("newcomer".utf8).write(to: slot)
    let replacing = FileOperationRecord(
        kind: .copy,
        pairs: [.init(source: from, target: slot)],
        replaced: [.init(source: slot, target: parked)]
    )
    let afterUndo = try await performer.perform(replacing, forward: false)
    check((try? String(contentsOf: slot, encoding: .utf8)) == "original", "undoing a replacing copy brings the replaced item back")
    check(afterUndo.replaces == [slot], "the undo remembers what a redo will replace again")
    let afterRedo = try await performer.perform(afterUndo, forward: false)
    check((try? String(contentsOf: slot, encoding: .utf8)) == "newcomer", "redoing puts the copy back in place")
    check(afterRedo.replaced.count == 1, "redoing sends the original to the Trash again and remembers where")
    let afterSecondUndo = try await performer.perform(afterRedo, forward: false)
    check((try? String(contentsOf: slot, encoding: .utf8)) == "original", "a second undo brings the original back again")
    for pair in afterSecondUndo.pairs { try? FileManager.default.removeItem(at: pair.target) }

    // New folder: undoing removes the folder.
    let folder = root.appendingPathComponent("fresh", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let folderRecord = FileOperationRecord(kind: .createDirectory, pairs: [.init(source: folder, target: folder)])
    let folderUndo = try await performer.perform(folderRecord, forward: false)
    check(!FileManager.default.fileExists(atPath: folder.path), "undoing a new folder removes it")
    if let trashURL = folderUndo.pairs.first?.target {
        try? FileManager.default.removeItem(at: trashURL)
    }

    // New file: "New File.txt", then "New File 2.txt"; undo and redo.
    let firstFile = try NewFile.create(in: root)
    let secondFile = try NewFile.create(in: root)
    check(firstFile.lastPathComponent == "New File.txt" && secondFile.lastPathComponent == "New File 2.txt",
          "new files are called New File.txt, then New File 2.txt")
    check((try? Data(contentsOf: firstFile))?.isEmpty == true, "a new file is empty")
    let fileRecord = FileOperationRecord(kind: .createFile, pairs: [.init(source: secondFile, target: secondFile)])
    let fileUndo = try await performer.perform(fileRecord, forward: false)
    check(!FileManager.default.fileExists(atPath: secondFile.path), "undoing a new file removes it")
    _ = try await performer.perform(fileRecord, forward: true)
    check(FileManager.default.fileExists(atPath: secondFile.path), "redoing a new file makes it again")
    if let trashURL = fileUndo.pairs.first?.target { try? FileManager.default.removeItem(at: trashURL) }
    let newFolder = try NewFolder.create(in: root)
    let newFolder2 = try NewFolder.create(in: root)
    var isDir: ObjCBool = false
    check(newFolder.lastPathComponent == "New Folder" && newFolder2.lastPathComponent == "New Folder 2"
          && FileManager.default.fileExists(atPath: newFolder.path, isDirectory: &isDir) && isDir.boolValue,
          "new folders are called New Folder, then New Folder 2")
    try? FileManager.default.removeItem(at: newFolder)
    try? FileManager.default.removeItem(at: newFolder2)
    try? FileManager.default.removeItem(at: firstFile)
    try? FileManager.default.removeItem(at: secondFile)
} catch {
    failures += 1
    print("FAIL undo records: \(error)")
}

// MARK: - Activity log

do {
    let log = await MainActor.run { ActivityLog() }
    let first = await MainActor.run {
        log.begin(title: "Copy “a.txt”", detail: "to “Desktop”")
    }
    await MainActor.run {
        log.update(first, detail: "“a.txt” → “Desktop”", fraction: 0.42)
    }
    let running = await MainActor.run { log.entries.first }
    check(running?.status == .running, "activity entry starts running")
    check(running?.fraction == 0.42, "activity entry reports live progress")
    check(running?.detail.hasPrefix("“a.txt”") == true, "activity update changes the detail")
    let runningCount = await MainActor.run { log.runningCount }
    check(runningCount == 1, "activity counts running entries")

    await MainActor.run { log.finish(first, status: .completed) }
    let finished = await MainActor.run { log.entries.first }
    check(finished?.status == .completed, "activity entry can finish")
    check(finished?.fraction == nil, "finished entries drop their progress")
    check(finished?.finishedAt != nil, "finished entries keep a timestamp")

    // Late progress for a finished entry must not resurrect it.
    await MainActor.run { log.update(first, fraction: 0.9) }
    let lateFraction = await MainActor.run { log.entries.first?.fraction }
    check(lateFraction == nil, "finished entries ignore further progress")

    // Newest first, and failures keep their message.
    let second = await MainActor.run { log.begin(title: "Move “b.txt”", detail: "to “Desktop”") }
    await MainActor.run { log.finish(second, status: .failed, message: "Permission denied") }
    let top = await MainActor.run { log.entries.first }
    check(top?.title == "Move “b.txt”", "newest activity entry comes first")
    check(top?.message == "Permission denied", "failed entries keep the reason")

    await MainActor.run { log.clear() }
    let isEmpty = await MainActor.run { log.entries.isEmpty }
    check(isEmpty, "activity log can be cleared")
}

// MARK: - App settings and activity limits

do {
    let suite = "GubuSelfTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = await MainActor.run { AppSettingsStore(defaults: defaults, storageKey: "settings") }
    let initial = await MainActor.run { store.settings }
    check(initial.undoLimit == 50 && initial.activityLimit == 200, "app settings start with defaults")

    await MainActor.run {
        store.update(AppSettings(undoLimit: 25, activityLimit: 80))
    }
    let reloaded = await MainActor.run { AppSettingsStore(defaults: defaults, storageKey: "settings") }
    let persisted = await MainActor.run { reloaded.settings }
    check(persisted.undoLimit == 25, "undo limit persists")
    check(persisted.activityLimit == 80, "activity limit persists")

    let log = await MainActor.run { ActivityLog() }
    await MainActor.run { log.limit = 1 }
    _ = await MainActor.run { log.begin(title: "One", detail: "") }
    _ = await MainActor.run { log.begin(title: "Two", detail: "") }
    let count = await MainActor.run { log.entries.count }
    check(count == 1, "lowering the activity limit trims old entries")
    let newest = await MainActor.run { log.entries.first?.title }
    check(newest == "Two", "trimming keeps the newest entries")
}

// MARK: - Keyboard shortcuts

do {
    let suite = "GubuSelfTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ShortcutStore(defaults: defaults, storageKey: "shortcuts")

    check(
        store.shortcut(for: .newFolder) == KeyboardShortcut(key: "n", modifiers: [.command, .shift]),
        "new folder has its default shortcut"
    )
    check(
        store.shortcut(for: .rename) == KeyboardShortcut(key: "\r", modifiers: []),
        "rename has its default Return shortcut"
    )

    let custom = KeyboardShortcut(key: "k", modifiers: [.command, .option])
    store.set(custom, for: .newFolder)
    check(store.shortcut(for: .newFolder) == custom, "a custom shortcut replaces the default")
    check(store.isCustomized(.newFolder), "customized commands are marked")
    check(
        store.conflictingCommand(for: KeyboardShortcut(key: "r", modifiers: [.command]), excluding: .newFolder) == .refresh,
        "shortcut conflicts are detected"
    )
    check(
        store.conflictingCommand(for: custom, excluding: .newFolder) == nil,
        "a unique shortcut has no conflict"
    )

    store.set(nil, for: .refresh)
    check(store.shortcut(for: .refresh) == nil, "a shortcut can be removed")
    let reloaded = ShortcutStore(defaults: defaults, storageKey: "shortcuts")
    check(reloaded.shortcut(for: .refresh) == nil, "a removed shortcut stays removed")
    check(reloaded.shortcut(for: .newFolder) == custom, "custom shortcuts persist")

    reloaded.resetAll()
    check(
        reloaded.shortcut(for: .refresh) == KeyboardShortcut(key: "r", modifiers: [.command]),
        "reset restores defaults"
    )
    check(!reloaded.isCustomized(.newFolder), "reset forgets overrides")

    let defaultsList = ShortcutCommand.allCases.compactMap(\.defaultShortcut)
    check(Set(defaultsList).count == defaultsList.count, "default shortcuts are unique")
    check(
        Set(ShortcutCommand.allCases.map(\.title)).count == ShortcutCommand.allCases.count,
        "shortcut command titles are unique"
    )

    // Presets.
    let presetStore = ShortcutStore(defaults: defaults, storageKey: "presets")
    check(presetStore.preset == .standard, "the default preset is Gubu Default")
    check(
        presetStore.shortcut(for: .newFolder) == KeyboardShortcut(key: "n", modifiers: [.command, .shift]),
        "the default preset uses the standard new-folder key"
    )

    presetStore.setPreset(.classicCommander)
    check(presetStore.preset == .classicCommander, "the classic preset can be selected")
    check(
        presetStore.shortcut(for: .newFolder) == KeyboardShortcut(key: ShortcutKey.f7, modifiers: []),
        "classic new folder is F7"
    )
    check(
        presetStore.shortcut(for: .copyToOtherPane) == KeyboardShortcut(key: ShortcutKey.f5, modifiers: []),
        "classic copy is F5"
    )
    check(
        presetStore.shortcut(for: .moveToTrash) == KeyboardShortcut(key: ShortcutKey.f8, modifiers: []),
        "classic delete is F8"
    )
    check(ShortcutKey.isFunctionKey(ShortcutKey.f5), "function-key spellings are recognized")
    check(
        presetStore.shortcut(for: .openItem) == KeyboardShortcut(key: ShortcutKey.returnKey, modifiers: []),
        "classic Enter opens the selection"
    )
    check(
        presetStore.shortcut(for: .goUp) == KeyboardShortcut(key: ShortcutKey.backspace, modifiers: []),
        "classic Backspace goes to the enclosing folder"
    )
    check(
        ShortcutCommand.openItem.defaultShortcut == KeyboardShortcut(key: "o", modifiers: [.command]),
        "the standard preset keeps Command-O for open"
    )
    check(
        ShortcutCommand.goUp.defaultShortcut
            == KeyboardShortcut(key: ShortcutKey.upArrow, modifiers: [.command]),
        "the standard preset keeps Command-Up for the enclosing folder"
    )
    check(
        ShortcutCommand.calculateFolderSize.defaultShortcut
            == KeyboardShortcut(key: "s", modifiers: [.command, .shift]),
        "folder sizes are on Command-Shift-S"
    )
    check(
        ShortcutCommand.editSelection.defaultShortcut
            == KeyboardShortcut(key: "e", modifiers: [.command]),
        "edit is on Command-E"
    )
    check(
        ShortcutCommand.editSelection.shortcut(in: .classicCommander)
            == KeyboardShortcut(key: ShortcutKey.f4, modifiers: []),
        "classic edit is F4"
    )
    check(
        ShortcutCommand.swapPanes.defaultShortcut
            == KeyboardShortcut(key: "x", modifiers: [.command, .shift]),
        "swap panes moved off Command-Shift-S"
    )
    check(
        ShortcutCommand.calculateFolderSize.shortcut(in: .classicCommander)
            == KeyboardShortcut(key: "l", modifiers: [.control]),
        "classic folder sizes are on Control-L, as in Total Commander"
    )
    check(
        ShortcutCommand.refresh.shortcut(in: .classicCommander) == KeyboardShortcut(key: "r", modifiers: [.control]),
        "classic refresh is Control-R"
    )
    check(
        ShortcutCommand.rename.shortcut(in: .windowsLinux) == KeyboardShortcut(key: ShortcutKey.f2, modifiers: []),
        "the Windows and Linux layout renames with F2"
    )

    // No layout gives one key to two commands, or uses a key macOS keeps:
    // F11 shows the desktop, Control-F2 to F8 move the keyboard focus.
    for preset in ShortcutPreset.allCases {
        let all = preset.keys.values.flatMap { $0 }
        check(Set(all).count == all.count, "\(preset.rawValue): every key belongs to one command")
        check(preset.keys.values.allSatisfy { (1...2).contains($0.count) }, "\(preset.rawValue): one or two keys per command")
        check(
            !all.contains { $0.key == ShortcutKey.f11 || ($0.modifiers == [.control] && ShortcutKey.isFunctionKey($0.key)) },
            "\(preset.rawValue): no key that macOS keeps for itself"
        )
    }

    check(NumberKeys.functionKey(code: 23, modifiers: [.option]) == KeyboardShortcut(key: ShortcutKey.f5, modifiers: []), "⌥5 is F5")
    check(NumberKeys.functionKey(code: 29, modifiers: [.option]) == KeyboardShortcut(key: ShortcutKey.f10, modifiers: []), "⌥0 is F10")
    check(NumberKeys.functionKey(code: 26, modifiers: [.option, .command]) == KeyboardShortcut(key: ShortcutKey.f7, modifiers: [.option]), "⌥⌘7 is ⌥F7")
    check(NumberKeys.functionKey(code: 22, modifiers: [.option, .shift]) == KeyboardShortcut(key: ShortcutKey.f6, modifiers: [.shift]), "⌥⇧6 is ⇧F6")
    check(NumberKeys.functionKey(code: 23, modifiers: [.command]) == nil, "⌘5 stays ⌘5")
    check(NumberKeys.digitKey(for: KeyboardShortcut(key: ShortcutKey.f10, modifiers: [])) == KeyboardShortcut(key: "0", modifiers: [.option]), "F10 is shown as ⌥0")
    check(NumberKeys.digitKey(for: KeyboardShortcut(key: ShortcutKey.f7, modifiers: [.option])) == KeyboardShortcut(key: "7", modifiers: [.option, .command]), "⌥F7 as ⌥⌘7")
    check(NumberKeys.digitKey(for: KeyboardShortcut(key: ShortcutKey.f11, modifiers: [])) == nil, "F11 has no digit")
    check(Welcome.isFirstLaunch(stored: ["AppleLanguages": ["en"]]), "nothing of Gubu's stored: the first launch")
    check(!Welcome.isFirstLaunch(stored: ["Gubu.recentFolders": []]), "someone who used Gubu before is not asked")
    Welcome.resume(at: 1, defaults)
    check(Welcome.takeResumePage(defaults) == 1 && Welcome.takeResumePage(defaults) == nil, "the welcome window goes on after a restart, once")
    let styleKeys = ShortcutStore(defaults: defaults, storageKey: "welcome.shortcuts")
    check(WorkStyle.current(shortcuts: styleKeys, defaults: defaults) == .finder, "Finder style is the default")
    WorkStyle.commander.apply(shortcuts: styleKeys, defaults: defaults)
    check(styleKeys.preset == .classicCommander && SelectionStyle.current(defaults) == .commander, "Commander style sets keys and selection")
    SelectionStyle.setCurrent(.commanderLeft, defaults)
    check(WorkStyle.current(shortcuts: styleKeys, defaults: defaults) == .commander, "marking with the left button is Commander style too")
    WorkStyle.commander.apply(shortcuts: styleKeys, defaults: defaults)
    check(SelectionStyle.current(defaults) == .commanderLeft, "and choosing the style again keeps it")
    SelectionStyle.setCurrent(.finder, defaults)
    check(WorkStyle.current(shortcuts: styleKeys, defaults: defaults) == nil, "each can be changed on its own")
    WorkStyle.finder.apply(shortcuts: styleKeys, defaults: defaults)
    check(WorkStyle.current(shortcuts: styleKeys, defaults: defaults) == .finder, "and Finder style sets both back")
    defaults.removeObject(forKey: SelectionStyle.storageKey)
    check(NumberKeys.use(defaults) == .functionKeys, "digits as function keys are on by default")
    defaults.set(false, forKey: NumberKeys.storageKey)
    check(NumberKeys.use(defaults) == .off, "turned off in Gubu 0.5.0 stays off")
    NumberKeys.setUse(.tabs, defaults)
    check(NumberKeys.use(defaults) == .tabs, "and they can go to tabs")
    check(NumberKeys.tabIndex(code: 19, modifiers: [.option], count: 3) == 1, "⌥2 is the second tab")
    check(NumberKeys.tabIndex(code: 29, modifiers: [.option], count: 3) == 2, "⌥0 is the last tab")
    check(NumberKeys.tabIndex(code: 21, modifiers: [.option], count: 3) == nil, "⌥4 is no tab of three")
    check(NumberKeys.tabIndex(code: 19, modifiers: [.option, .command], count: 3) == nil, "⌥⌘2 is no tab")
    check(ShortcutKey.recorded(typed: "z", code: 16) == "z", "the key marked Z on a German keyboard is Z")
    check(ShortcutKey.recorded(typed: "ü", code: 33) == "ü", "and Ü is Ü")
    check(ShortcutKey.recorded(typed: "н", code: 16) == "y", "a Cyrillic letter is the US key in its place")
    check(SelectionStyle.current(defaults) == .finder, "files are selected as in Finder by default")
    SelectionStyle.setCurrent(.commander, defaults)
    check(SelectionStyle.current(defaults) == .commander, "the selection style is remembered")

    // The Total Commander keys of 2026-12-19.
    let classic = ShortcutPreset.classicCommander.keys
    check(classic["togglePreviewArea:"]?.first == KeyboardShortcut(key: "q", modifiers: [.control]), "classic: Control-Q shows the preview")
    check(classic["calculateFolderSizes:"]?.first == KeyboardShortcut(key: "l", modifiers: [.control]), "classic: Control-L sizes folders")
    check(classic["goUp:"]?.contains(KeyboardShortcut(key: ShortcutKey.pageUp, modifiers: [.control])) == true, "classic: Control-Page Up goes up")
    check(classic["openSelection:"]?.contains(KeyboardShortcut(key: ShortcutKey.pageDown, modifiers: [.control])) == true, "classic: Control-Page Down opens")
    check(classic["makeAlias:"]?.first == KeyboardShortcut(key: ShortcutKey.f5, modifiers: [.control, .shift]), "classic: Control-Shift-F5 makes an alias")
    check(classic["openInLeftSide:"] == [KeyboardShortcut(key: ShortcutKey.leftArrow, modifiers: [.control, .shift]), KeyboardShortcut(key: ShortcutKey.leftArrow, modifiers: [.control])], "classic: Control-Shift-Left, then Control-Left, open on the left")
    let shiftF8 = KeyboardShortcut(key: ShortcutKey.f8, modifiers: [.shift])
    check(classic["deleteImmediately:"]?.first == shiftF8, "classic: Shift-F8 deletes at once")
    check(classic["extractToOtherPane:"]?.contains(KeyboardShortcut(key: ShortcutKey.f6, modifiers: [.option])) == true, "classic: Option-F6 extracts")
    for (id, letter) in [("cut:", "x"), ("copy:", "c"), ("paste:", "v"), ("selectAll:", "a")] {
        check(classic[id] == [KeyboardShortcut(key: letter, modifiers: [.control]), KeyboardShortcut(key: letter, modifiers: [.command])], "classic: Control-\(letter) beside Command-\(letter)")
    }
    let allClassic = classic.values.flatMap { $0 } + ShortcutPreset.classicCommander.extraKeys.values.flatMap { $0 }
    check(Set(allClassic).count == allClassic.count, "classic: no key stands for two commands")
    for preset in ShortcutPreset.allCases where preset.isCommander {
        let all = preset.keys.values.flatMap { $0 } + preset.extraKeys.values.flatMap { $0 }
        check(Set(all).count == all.count, "\(preset.rawValue): no key stands for two commands, extra keys included")
        check(preset.keys["copyToOtherPane:"] == [KeyboardShortcut(key: ShortcutKey.f5, modifiers: [])], "\(preset.rawValue): F5 copies")
        styleKeys.setPreset(preset)
        SelectionStyle.setCurrent(.commander, defaults)
        WorkStyle.commander.apply(shortcuts: styleKeys, defaults: defaults)
        check(styleKeys.preset == preset && WorkStyle.current(shortcuts: styleKeys, defaults: defaults) == .commander, "\(preset.rawValue) is Commander style, and choosing the style keeps it")
    }
    let macStyle = ShortcutPreset.classicCommanderMac.keys
    for (id, letter) in [("swapPanes:", "u"), ("calculateFolderSizes:", "l"), ("showFavoritesHotlist:", "d"), ("addTerminal:", "o"), ("copy:", "c")] {
        check(macStyle[id]?.first == KeyboardShortcut(key: letter, modifiers: [.command]), "Mac Style: Command-\(letter) for Ctrl-\(letter)")
    }
    let reserved = ["q", "m", "h", "\t", ShortcutKey.backspace].map { KeyboardShortcut(key: $0, modifiers: [.command]) }
    check(macStyle.filter { $0.key != "performMiniaturize:" && $0.key != "moveToTrash:" }.values.allSatisfy { Set($0).isDisjoint(with: reserved) }, "Mac Style leaves the Mac's own keys alone")
    let windowsStyle = ShortcutPreset.classicCommander.keys
    for (id, letter) in [("copy:", "c"), ("paste:", "v"), ("cut:", "x"), ("undo:", "z"), ("newTab:", "t"), ("swapPanes:", "u")] {
        check(windowsStyle[id]?.first == KeyboardShortcut(key: letter, modifiers: [.control]), "Windows Style: Control-\(letter)")
    }
    let extraStore = ShortcutStore(defaults: defaults, storageKey: "extra")
    extraStore.setPreset(.classicCommander)
    let controlN = KeyboardShortcut(key: "n", modifiers: [.control])
    let extraItems: [(id: String, builtIn: KeyboardShortcut?)] = [("connectToServer:", nil), ("other:", nil)]
    check(extraStore.resolvedKeys(for: extraItems)["connectToServer:"]?.count == 3, "classic: Control-N connects beside the two other keys")
    extraStore.setKeys([controlN], forID: "other:")
    check(extraStore.resolvedKeys(for: extraItems)["other:"] == [controlN] && extraStore.resolvedKeys(for: extraItems)["connectToServer:"]?.count == 2, "a command given that key keeps it")
    extraStore.reset(id: "other:")
    extraStore.setKeys([], forID: "connectToServer:")
    check(extraStore.resolvedKeys(for: extraItems)["connectToServer:"] == [], "a command without keys has no extra one")
    check(ShortcutPreset.allCases.allSatisfy { $0.keys["goToVolumeRoot:"]?.count == 2 }, "every layout has two keys for the top of the disk")
    check(FavoritesHotlist.keys(for: ["Macintosh HD", "Medien", "Musik", "iCloud Drive"]) == ["m", "m", "m", "i"], "location menus share the hotlist's letters")

    let classicShortcuts = ShortcutCommand.allCases.compactMap { $0.shortcut(in: .classicCommander) }
    check(Set(classicShortcuts).count == classicShortcuts.count, "classic shortcuts are unique")

    let persistedPreset = ShortcutStore(defaults: defaults, storageKey: "presets")
    check(persistedPreset.preset == .classicCommander, "the preset choice persists")

    persistedPreset.set(custom, for: .newFolder)
    check(persistedPreset.shortcut(for: .newFolder) == custom, "a custom key overrides the preset")
    persistedPreset.setPreset(.standard)
    check(
        persistedPreset.shortcut(for: .newFolder) == KeyboardShortcut(key: "n", modifiers: [.command, .shift]),
        "switching preset clears custom overrides"
    )
    check(!persistedPreset.isCustomized(.newFolder), "switching preset forgets overrides")
}

// MARK: - Per-folder view settings

do {
    let suite = "GubuSelfTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = ViewSettingsStore(defaults: defaults)
    var folderSettings = ViewSettings.default
    folderSettings.sort = SortDescriptor(key: .size, ascending: false, foldersFirst: true)
    folderSettings.group = .kind
    folderSettings.showHidden = true

    store.set(folderSettings, for: "/tmp/gubu-a")
    check(store.settings(for: "/tmp/gubu-a") == folderSettings, "view settings persist per path")
    check(store.settings(for: "/tmp/gubu-b") == nil, "an unseen folder has no stored settings")

    let model = BrowserModel(
        provider: LocalFileProvider(),
        directory: URL(fileURLWithPath: "/tmp/gubu-a", isDirectory: true),
        settings: .default,
        settingsStore: store
    )
    check(model.settings == folderSettings, "browser model adopts stored folder settings")

    store.remove(for: "/tmp/gubu-a")
    check(store.settings(for: "/tmp/gubu-a") == nil, "settings can be removed")
}

// MARK: - Window state with tabs

do {
    let first = PaneState(path: "/tmp", settings: .default)
    let second = PaneState(path: "/Users")
    let state = WindowState(
        frame: CGRect(x: 0, y: 0, width: 900, height: 600),
        left: first,
        right: second,
        leftTabs: [first, second],
        rightTabs: [second],
        leftActiveTab: 1,
        rightActiveTab: 0
    )

    let data = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(WindowState.self, from: data)
    check(decoded == state, "window state with tabs survives a JSON round trip")
    check(decoded.leftTabs?.count == 2, "both tabs are preserved")

    // Older builds wrote no tab keys at all; those states must still load.
    if var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
        for key in ["leftTabs", "rightTabs", "leftActiveTab", "rightActiveTab"] {
            object.removeValue(forKey: key)
        }
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let legacy = try JSONDecoder().decode(WindowState.self, from: legacyData)
        check(legacy.leftTabs == nil, "legacy window state without tab keys decodes")
        check(legacy.left.path == "/tmp", "legacy window state keeps the pane path")
    } else {
        check(false, "window state encodes as a JSON object")
    }
}

// MARK: - Directory watcher

do {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }

    let fired = DispatchSemaphore(value: 0)
    let watcher = DirectoryWatcher(debounceInterval: 0.05) { fired.signal() }
    watcher.watch(root)
    // Stream creation is asynchronous, so give the control queue a moment.
    try await Task.sleep(for: .milliseconds(500))

    try Data("change".utf8).write(to: root.appendingPathComponent("created.txt"))
    check(fired.wait(timeout: .now() + 3) == .success, "directory watcher reports a created file")
    watcher.stop()
}

// FSEvents is recursive; a listing only cared about its own level.
do {
    let watched = "/Users/example"
    check(DirectoryWatcher.isRelevantChange(watched, for: watched), "a change to the watched folder itself is relevant")
    check(
        DirectoryWatcher.isRelevantChange("/Users/example/file.txt", for: watched),
        "a change to a direct child is relevant"
    )
    check(
        !DirectoryWatcher.isRelevantChange("/Users/example/Library/Caches/x", for: watched),
        "a change deeper in the tree is ignored"
    )
}

// MARK: - List text size

check(ListTextSize.clamped(3) == ListTextSize.minimum, "list text size has a lower bound")
check(ListTextSize.clamped(99) == ListTextSize.maximum, "list text size has an upper bound")
check(ListTextSize.bigger(than: ListTextSize.maximum) == ListTextSize.maximum, "bigger stops at the maximum")
check(ListTextSize.smaller(than: 13) == 12, "smaller steps down by one point")
check(ListTextSize.afterPinch(from: 13, scale: 1.03) == 13, "a small pinch keeps the size until it reaches half a point")
check(ListTextSize.afterPinch(from: 13, scale: 1.2) == 16, "pinching out scales the text with the gesture")
check(ListTextSize.afterPinch(from: 13, scale: 0.1) == ListTextSize.minimum, "pinching in stops at the minimum")
check(ListTextSize.afterPinch(from: 13, scale: .nan) == 13, "a broken magnification leaves the size")

// MARK: - Icon size

do {
    check(IconSize.clamped(1) == IconSize.minimum, "icon size has a lower bound")
    check(IconSize.clamped(10_000) == IconSize.maximum, "icon size has an upper bound")
    check(IconSize.clamped(.nan) == IconSize.standard, "a broken icon size falls back to the standard")
    let standard = IconSize.metrics(for: IconSize.standard)
    check(standard.icon == 60 && standard.tileWidth == 104 && standard.tileHeight == 104
          && standard.iconTop == 8 && standard.interitemSpacing == 8 && standard.lineSpacing == 12,
          "the standard icon size lays out the tiles exactly as before")
    let big = IconSize.metrics(for: 240)
    check(big.tileWidth == 284 && big.interitemSpacing == 16 && big.lineSpacing == 24, "tiles and spacing grow with the icons, spacing more slowly")
    check(IconSize.metrics(for: 60.4).icon == 60, "icons are laid out in whole points")
    check(IconSize.afterScroll(60, deltaY: 10, precise: true) > 60, "scrolling up makes the icons bigger")
    check(IconSize.afterScroll(60, deltaY: -10, precise: true) < 60, "scrolling down makes them smaller")
    check(abs(IconSize.afterScroll(60, deltaY: 1, precise: false) - IconSize.afterScroll(60, deltaY: 10, precise: true)) < 0.0001,
          "one wheel line zooms as much as ten points of trackpad scrolling, as in the preview")
    check(IconSize.afterScroll(IconSize.maximum, deltaY: 50, precise: false) == IconSize.maximum, "zooming stops at the maximum")
    check(abs(IconSize.afterMagnification(100, magnification: 0.1) - 110) < 0.0001, "pinching scales by the gesture's magnification")
    check(IconSize.afterMagnification(40, magnification: -0.9) == IconSize.minimum, "pinching stops at the minimum")
    check(IconSize.bigger(than: 60) == 75 && IconSize.smaller(than: 75) == 60, "⌘+ and ⌘− step by a quarter")
    let suite = "GubuSelfTest.iconSize.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suite) {
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = IconSizeStore(defaults: defaults)
        check(store.current == IconSize.standard, "without a stored size the icons have the standard size")
        // Posted and delivered synchronously on this thread.
        final class Counter: @unchecked Sendable { var value = 0 }
        let notified = Counter()
        let observer = NotificationCenter.default.addObserver(forName: .gubuIconSizeDidChange, object: store, queue: nil) { _ in notified.value += 1 }
        store.set(128)
        store.set(128)
        NotificationCenter.default.removeObserver(observer)
        check(notified.value == 1, "a change is announced once, an unchanged size not at all")
        check(IconSizeStore(defaults: defaults).current == 128, "the icon size is remembered")
        store.set(IconSize.standard)
        check(defaults.object(forKey: "Gubu.iconSize") == nil, "the standard size is not stored")
    }
}

// MARK: - Finder favorites import

do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-finder-fav-\(UUID().uuidString)", isDirectory: true)
    let projects = root.appendingPathComponent("Projects", isDirectory: true)
    try? FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("note.txt")
    FileManager.default.createFile(atPath: file.path, contents: Data())
    let folderBookmark = (try? projects.bookmarkData()) ?? Data()
    let fileBookmark = (try? file.bookmarkData()) ?? Data()
    let archive: NSDictionary = [
        "items": [
            ["Bookmark": folderBookmark] as NSDictionary,
            ["Bookmark": fileBookmark] as NSDictionary,
            ["Bookmark": Data([1, 2, 3])] as NSDictionary,
            ["Name": "no bookmark"] as NSDictionary
        ] as NSArray
    ]
    let data = (try? NSKeyedArchiver.archivedData(withRootObject: archive, requiringSecureCoding: false)) ?? Data()
    let urls = (try? FinderFavorites.folderURLs(fromArchive: data)) ?? []
    check(urls.map(\.lastPathComponent) == ["Projects"], "finder favorites keep only existing folders")
    check((try? FinderFavorites.folderURLs(fromArchive: Data("junk".utf8))) == nil, "a non-archive is rejected")

    let merged = FinderFavorites.merge(urls, into: Favorite.defaults)
    check(merged.added == 1, "an unknown folder is imported")
    check(merged.favorites.first?.children?.last?.path == projects.standardizedFileURL.path, "imported folders go into Favorites")
    let again = FinderFavorites.merge(urls, into: merged.favorites)
    check(again.added == 0, "importing twice adds nothing")
    let home = FinderFavorites.merge([FileManager.default.homeDirectoryForCurrentUser], into: Favorite.defaults)
    check(home.added == 0, "folders already in the sidebar are skipped")
    try? FileManager.default.removeItem(at: root)
}

// MARK: - File comparison

do {
    let same = FileComparison.rows(left: ["a", "b"], right: ["a", "b"])
    check(same.allSatisfy { $0.kind == .same } && same.count == 2, "identical lines compare as same")

    let edited = FileComparison.rows(left: ["a", "b", "c"], right: ["a", "B", "c"])
    check(edited.map(\.kind) == [.same, .changed, .same], "an edited line is shown as changed")
    check(edited[1].leftText == "b" && edited[1].rightText == "B", "changed rows pair the old and new line")

    let added = FileComparison.rows(left: ["a", "c"], right: ["a", "b", "c"])
    check(added.map(\.kind) == [.same, .added, .same], "an inserted line is shown as added")
    check(added[1].leftNumber == nil && added[1].rightNumber == 2, "added rows only have a right line number")

    let removed = FileComparison.rows(left: ["a", "b", "c", "d"], right: ["a", "d"])
    check(removed.map(\.kind) == [.same, .removed, .removed, .same], "deleted lines are shown as removed")
    check(FileComparison.summarize(removed).removed == 2, "the summary counts removed lines")

    let spans = FileComparison.changedSpans(old: "let size = 12", new: "let size = 14")
    check(spans.old == 12..<13 && spans.new == 12..<13, "only the differing characters are highlighted")
    let grown = FileComparison.changedSpans(old: "abc", new: "abXc")
    check(grown.old.isEmpty && grown.new == 2..<3, "an insertion inside a line highlights only the new text")
    let repeated = FileComparison.changedSpans(old: "aa", new: "aaa")
    check(repeated.new.count == 1 && repeated.old.isEmpty, "prefix and suffix never overlap")
    let empty = FileComparison.rows(left: [], right: ["x"])
    check(empty.map(\.kind) == [.added], "comparing against an empty file adds every line")
    check(FileComparison.lines(of: "a\r\nb\n") == ["a", "b"], "lines split on any line ending")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-file-compare-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let one = root.appendingPathComponent("one.txt")
    let two = root.appendingPathComponent("two.txt")
    let blob = root.appendingPathComponent("blob.bin")
    try? Data("hello\nworld\n".utf8).write(to: one)
    try? Data("hello\nthere\n".utf8).write(to: two)
    try? Data([0, 1, 2, 3]).write(to: blob)
    if case .text(_, let summary)? = try? FileComparison.compare(left: one, right: two) {
        check(summary.changed == 1 && !summary.isIdentical, "text files are diffed line by line")
    } else {
        check(false, "text files are diffed line by line")
    }
    check((try? FileComparison.compare(left: blob, right: blob)) == .binary(identical: true, leftSize: 4, rightSize: 4), "binary files are compared byte for byte")
    try? FileManager.default.removeItem(at: root)
}

// MARK: - Merging compared files

do {
    func merge(_ left: String, _ right: String) -> FileMerge {
        FileMerge(left: TextFile(text: left), right: TextFile(text: right))
    }

    let file = TextFile(text: "a\r\nb\nc")
    check(file.lines == ["a", "b", "c"] && file.endings == ["\r\n", "\n", ""], "a text file keeps each line's ending")
    check(file.text == "a\r\nb\nc", "a text file is written back byte for byte")
    check(TextFile(text: "").lines.isEmpty && TextFile(text: "").text.isEmpty, "an empty file has no lines")
    check(TextFile(text: "\n").lines == [""], "a lone line break is one empty line")
    check(TextFile(text: "x\ry").lines == ["x", "y"], "a lone carriage return ends a line")

    var changed = merge("one\ntwo\nthree\n", "one\nTWO\nthree\n")
    check(changed.hunks.count == 1 && changed.hunks[0].left == 1..<2 && changed.hunks[0].right == 1..<2, "a changed line is one block")
    changed.copyHunk(at: 0, to: .right)
    check(changed.right.text == "one\ntwo\nthree\n" && changed.summary.isIdentical, "a block copies from left to right")
    check(changed.isModified(.right) && !changed.isModified(.left), "only the side that got the block is modified")
    check(changed.hunks.isEmpty, "the comparison is recomputed after copying")

    var back = merge("one\ntwo\nthree\n", "one\nTWO\nthree\n")
    back.copyHunk(at: 0, to: .left)
    check(back.left.text == "one\nTWO\nthree\n" && !back.isModified(.right), "a block copies from right to left")

    var several = merge("a\nb\nc\nd\ne\n", "a\nB\nc\nD\ne\n")
    check(several.hunks.count == 2, "separate changes are separate blocks")
    several.copyHunk(at: 1, to: .right)
    check(several.right.text == "a\nB\nc\nd\ne\n" && several.hunks.count == 1, "copying one block leaves the others")
    several.copyHunk(at: 0, to: .left)
    check(several.left.text == "a\nB\nc\nd\ne\n" && several.summary.isIdentical, "blocks go either way in one comparison")

    var insert = merge("a\nnew 1\nnew 2\nb\n", "a\nb\n")
    check(insert.hunks.first?.right == 1..<1, "a block only on the left has an empty place on the right")
    insert.copyHunk(at: 0, to: .right)
    check(insert.right.text == "a\nnew 1\nnew 2\nb\n", "lines only on the left are inserted on the right")

    var delete = merge("a\nb\n", "a\ngone\nb\n")
    delete.copyHunk(at: 0, to: .right)
    check(delete.right.text == "a\nb\n", "copying an empty side deletes the lines")

    var undo = merge("a\nb\nc\n", "a\nX\nc\nY\n")
    undo.copyHunk(at: 0, to: .right)
    undo.copyHunk(at: 0, to: .right)
    check(undo.right.text == "a\nb\nc\n", "two blocks are copied one after the other")
    check(undo.undo() == .right && undo.right.text == "a\nb\nc\nY\n", "undo takes back the last block")
    check(undo.undo() == .right && undo.right.text == "a\nX\nc\nY\n" && !undo.isModified(.right), "undo back to the start leaves the side unmodified")
    check(!undo.canUndo && undo.canRedo, "redo is offered after undo")
    undo.redo()
    check(undo.right.text == "a\nb\nc\nY\n" && undo.canUndo, "redo applies the block again")
    undo.markSaved(.right)
    check(!undo.isModified(.right), "a saved side is no longer modified")
    undo.copyHunk(at: 0, to: .left)
    check(!undo.canRedo, "a new copy clears redo")

    var intoEmpty = merge("x\ny\n", "")
    intoEmpty.copyHunk(at: 0, to: .right)
    check(intoEmpty.right.text == "x\ny\n", "an empty file takes the lines with their final line break")
    var toEmpty = merge("", "x\n")
    toEmpty.copyHunk(at: 0, to: .right)
    check(toEmpty.right.text.isEmpty, "copying an empty file empties the other")

    var noFinalBreak = merge("a\nb\nc", "a\nB\n")
    noFinalBreak.copyHunk(at: 0, to: .right)
    check(noFinalBreak.right.text == "a\nb\nc\n", "the target keeps its final line break")
    var keepsMissingBreak = merge("a\nb\nc\n", "a\nB")
    keepsMissingBreak.copyHunk(at: 0, to: .right)
    check(keepsMissingBreak.right.text == "a\nb\nc", "the target keeps a missing final line break")
    var windows = merge("a\nb\nnew\n", "a\r\nb\r\n")
    windows.copyHunk(at: 0, to: .right)
    check(windows.right.text == "a\r\nb\r\nnew\r\n", "copied lines take the target's line endings")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-file-merge-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let script = root.appendingPathComponent("run.sh")
    let latin = root.appendingPathComponent("latin.txt")
    let marked = root.appendingPathComponent("marked.txt")
    try? Data("echo old\n".utf8).write(to: script)
    try? FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: script.path)
    try? Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: latin)
    try? Data([0xEF, 0xBB, 0xBF] + Array("bom\n".utf8)).write(to: marked)
    if let loaded = try? FileComparison.loadText(script) {
        var scriptMerge = FileMerge(left: TextFile(text: "echo new\n"), right: loaded)
        scriptMerge.copyHunk(at: 0, to: .right)
        let date = FileComparison.modificationDate(of: script)
        do {
            try FileComparison.save(scriptMerge.right, to: script, expectedModificationDate: date)
            let mode = (try? FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int) ?? 0
            check((try? String(contentsOf: script, encoding: .utf8)) == "echo new\n", "a merged file is saved")
            check(mode == 0o750, "saving keeps the file's permissions")
        } catch {
            check(false, "a merged file is saved (\(error))")
        }
        check((try? FileComparison.save(scriptMerge.right, to: script, expectedModificationDate: Date.distantPast)) == nil,
              "a file changed by another app is not overwritten")
    } else {
        check(false, "a text file loads for merging")
    }
    if let loaded = try? FileComparison.loadText(latin) {
        check(loaded.encoding == .isoLatin1 && loaded.lines == ["café"], "a Latin-1 file is read as Latin-1")
        check((try? loaded.data()) == Data([0x63, 0x61, 0x66, 0xE9, 0x0A]), "a Latin-1 file is written back as Latin-1")
        var latinMerge = FileMerge(left: TextFile(text: "日本\n"), right: loaded)
        latinMerge.copyHunk(at: 0, to: .right)
        check((try? latinMerge.right.data()) == nil, "text Latin-1 can't hold is not saved")
        let utf8 = latinMerge.right.converted(to: .utf8)
        check((try? utf8.data()) == Data("日本\n".utf8) && utf8.lines == latinMerge.right.lines, "such text can be saved as UTF-8 instead")
    } else {
        check(false, "a Latin-1 file loads for merging")
    }
    if let loaded = try? FileComparison.loadText(marked) {
        check(loaded.lines == ["bom"] && (try? loaded.data()) == Data([0xEF, 0xBB, 0xBF] + Array("bom\n".utf8)), "a byte order mark is kept")
    } else {
        check(false, "a file with a byte order mark loads")
    }
    let blob = root.appendingPathComponent("blob.bin")
    try? Data([0, 1, 2]).write(to: blob)
    check((try? FileComparison.loadText(blob)) == .some(nil), "binary files are not merged")
    check(FileComparison.isWritable(script), "a file in a writable folder can be merged into")
    try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: latin.path)
    check(!FileComparison.isWritable(latin), "a read-only file can't be merged into")
    try? FileManager.default.removeItem(at: root)
}

// MARK: - One undo history for file operations and other steps

do {
    let root = try makeRoot()
    let history = OperationHistory()
    var log: [String] = []
    func step(_ name: String, owner: ObjectIdentifier? = nil) -> HistoryStep {
        HistoryStep(title: name, owner: owner, undo: { log.append("undo \(name)") }, redo: { log.append("redo \(name)") })
    }
    final class Comparison {}
    let comparison = Comparison()
    let owner = ObjectIdentifier(comparison)

    let before = root.appendingPathComponent("before.txt")
    let after = root.appendingPathComponent("after.txt")
    try Data("x".utf8).write(to: before)
    try FileManager.default.moveItem(at: before, to: after)

    history.record(step("Copy Block", owner: owner))
    history.record(FileOperationRecord(kind: .rename, pairs: [.init(source: before, target: after)]))
    history.record(step("Save “a.txt”"))
    history.record(step("Copy Block", owner: owner))
    check(history.undoTitles.count == 4 && history.undoTitles.last == "Copy Block", "file operations and other steps share one history, in order")
    check(history.undoTitle.hasSuffix("Copy Block"), "the menu names the most recent step")

    history.undo()
    history.undo()
    check(log == ["undo Copy Block", "undo Save “a.txt”"], "undo takes back the most recent step first, whatever kind it is")
    history.redo()
    check(log.last == "redo Save “a.txt”", "redo applies the step undone last")
    history.undo()

    history.undo()
    var waited = 0
    while !history.canRedo || FileManager.default.fileExists(atPath: after.path), waited < 200 {
        try await Task.sleep(nanoseconds: 10_000_000)
        waited += 1
    }
    check(FileManager.default.fileExists(atPath: before.path) && !FileManager.default.fileExists(atPath: after.path),
          "a file operation in between is undone in its turn")

    history.removeSteps(of: owner)
    check(history.undoTitles.isEmpty && history.canRedo, "a closed comparison's blocks leave the history, other steps stay")
    log.removeAll()
    history.redo()
    while FileManager.default.fileExists(atPath: before.path), waited < 400 {
        try await Task.sleep(nanoseconds: 10_000_000)
        waited += 1
    }
    history.redo()
    check(log == ["redo Save “a.txt”"], "the remaining steps redo in order without the dropped blocks")

    let failing = HistoryStep(title: "Cancelled", undo: { throw CancellationError() }, redo: {})
    history.record(failing)
    history.undo()
    check(history.undoTitles.last == "Cancelled", "a step that is cancelled stays where it was")

    // Undoing a save writes the earlier bytes back, keeping the file's permissions.
    let saved = root.appendingPathComponent("saved.sh")
    try Data("old\n".utf8).write(to: saved)
    try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: saved.path)
    let original = try Data(contentsOf: saved)
    try FileComparison.save(TextFile(text: "new\n"), to: saved)
    let savedDate = FileComparison.modificationDate(of: saved)
    try FileComparison.write(original, to: saved, expectedModificationDate: savedDate)
    let mode = (try? FileManager.default.attributesOfItem(atPath: saved.path)[.posixPermissions] as? Int) ?? 0
    check((try? Data(contentsOf: saved)) == original && mode == 0o750, "undoing a save restores the bytes and the permissions")
    check((try? FileComparison.write(Data("new\n".utf8), to: saved, expectedModificationDate: .distantPast)) == nil,
          "a save is not redone over a file another app changed")
    var merge = FileMerge(left: TextFile(text: "a\n"), right: TextFile(text: "b\n"))
    merge.copyHunk(at: 0, to: .right)
    merge.markSaved(.right)
    merge.setSaved(TextFile(text: "b\n"), on: .right)
    check(merge.isModified(.right), "after an undone save the side counts as unsaved again")
    try? FileManager.default.removeItem(at: root)
}

// MARK: - SMB addresses

check(NetworkShares.smbURL(from: "smb://nas.local/Media")?.absoluteString == "smb://nas.local/Media", "a full smb URL is kept")
check(NetworkShares.smbURL(from: "nas.local/Public Share")?.absoluteString == "smb://nas.local/Public%20Share", "a bare server/share gets the smb scheme")
check(NetworkShares.smbURL(from: "\\\\server\\share")?.absoluteString == "smb://server/share", "the Windows form is accepted")
check(NetworkShares.smbURL(from: "  server  ")?.absoluteString == "smb://server", "a server without a share is allowed")
check(NetworkShares.smbURL(from: "bob@nas:4455/x")?.absoluteString == "smb://bob@nas:4455/x", "user and port are kept")
check(NetworkShares.smbURL(from: "smb://") == nil, "an address without a host is rejected")
check(NetworkShares.smbURL(from: "ftp://server") == nil, "other schemes are rejected")
check(NetworkShares.smbURL(forBonjourService: "Bob’s Mac")?.absoluteString == "smb://Bob%E2%80%99s%20Mac._smb._tcp.local", "Bonjour names become service URLs")

// MARK: - Text preview

do {
    check(TextPreview.lineCount(of: "") == 1, "empty text has one line")
    check(TextPreview.lineCount(of: "a\nb") == 2, "two lines")
    check(TextPreview.lineCount(of: "a\nb\n") == 3, "final newline starts a new line")
    check(TextPreview.lineCount(of: "a\r\nb\r\n") == 3, "CRLF counts once")
    check(TextPreview.lineCount(of: "a\rb") == 2, "lone CR is a line break")
    check(TextPreview.wordCount(of: "Hello, big world") == 3, "word count")
    if case .text(let doc) = TextPreview.document(from: Data("# Title\nText\n".utf8), markdown: true) {
        check(doc.isMarkdown && doc.lineCount == 3 && doc.encodingName == "UTF-8", "markdown document stats")
    } else { check(false, "markdown text loads") }
    if case .binary = TextPreview.document(from: Data([0x41, 0x00, 0x42]), markdown: false) {
        check(true, "NUL byte means binary")
    } else { check(false, "NUL byte means binary") }
    if case .text(let doc) = TextPreview.document(from: Data([0xEF, 0xBB, 0xBF, 0x68, 0x69]), markdown: false) {
        check(doc.text == "hi", "UTF-8 BOM is dropped")
    } else { check(false, "UTF-8 BOM text loads") }
    if case .text(let doc) = TextPreview.document(from: Data([0x47, 0x72, 0xFC, 0xDF]), markdown: false) {
        check(doc.text == "Grüß" && doc.encodingName == "ISO Latin 1", "Latin-1 fallback")
    } else { check(false, "Latin-1 text loads") }
    check(TextPreview.isMarkdown(URL(fileURLWithPath: "/x/README.MD")), "markdown extension check is case-insensitive")
    check(!TextPreview.isMarkdown(URL(fileURLWithPath: "/x/notes.txt")), "txt is not markdown")
}


// MARK: - Folder sync plan
do {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-syncplan-\(UUID().uuidString)")
    let left = base.appendingPathComponent("L"), right = base.appendingPathComponent("R")
    for d in [left, right, left.appendingPathComponent("sub"), right.appendingPathComponent("extra")] {
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    }
    func write(_ text: String, _ url: URL, age: TimeInterval) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }
    try write("new", left.appendingPathComponent("leftnew.txt"), age: 10)
    try write("nested", left.appendingPathComponent("sub/n.txt"), age: 10)
    try write("newer left", left.appendingPathComponent("a.txt"), age: 10)
    try write("older right", right.appendingPathComponent("a.txt"), age: 1000)
    try write("older left", left.appendingPathComponent("b.txt"), age: 1000)
    try write("newer right", right.appendingPathComponent("b.txt"), age: 10)
    try write("x", right.appendingPathComponent("extra/x.txt"), age: 10)
    try write("only right", right.appendingPathComponent("r.txt"), age: 10)

    let compared = try FolderComparator().compare(left: left, right: right)
    let update = FolderSyncPlan(result: compared, mode: .updateRight)
    check(update.copyCount == 3, "update right copies left-only folder, nested file and file")
    check(update.replaceCount == 1 && update.skipped.count == 1, "update right replaces only the older right file")
    check(update.trashCount == 0, "update right never removes anything")
    let both = FolderSyncPlan(result: compared, mode: .bothWays)
    check(both.replaceCount == 2 && both.copyCount == 6, "both ways: newer wins and new items go both directions")
    let mirror = FolderSyncPlan(result: compared, mode: .mirrorRight)
    check(mirror.trashCount == 2, "mirror trashes only the outermost extra folder and the extra file")
    check(mirror.replaceCount == 2, "mirror replaces every different file")

    let synced = FolderSync().run(mirror, leftRoot: left, rightRoot: right)
    check(synced.failures.isEmpty, "mirror sync runs without failures")
    let after = try FolderComparator().compare(left: left, right: right)
    check(after.entries.isEmpty, "after mirroring both folders are identical")
    try? FileManager.default.removeItem(at: base)
} catch {
    check(false, "folder sync plan test threw \(error)")
}


// MARK: - Network and cloud folders
do {
    let home = FileManager.default.homeDirectoryForCurrentUser
    check(FolderSizer.isNetworkOrCloud(home.appendingPathComponent("Library/CloudStorage/OneDrive-Test/Docs")), "OneDrive-style folders count as cloud")
    check(FolderSizer.isNetworkOrCloud(home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")), "iCloud Drive counts as cloud")
    check(!FolderSizer.isNetworkOrCloud(FileManager.default.temporaryDirectory), "a local folder is not network or cloud")
    // Cloud folders inside a local one, in a home folder made for the test.
    let sizeHome = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-sizes-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: sizeHome) }
    for (path, bytes) in [("Library/local.bin", 10), ("Library/CloudStorage/OneDrive/a.bin", 100), ("Library/Mobile Documents/b.bin", 1000), ("Backup/Library/CloudStorage/c.bin", 10000)] {
        let file = sizeHome.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(count: bytes).write(to: file)
    }
    let everything = await FolderSizer.size(of: sizeHome, home: sizeHome)
    check(everything == 11110, "a size on demand counts cloud folders too")
    let withoutCloud = await FolderSizer.size(of: sizeHome, skippingNetworkAndCloud: true, home: sizeHome)
    check(withoutCloud == 10010, "an automatic size leaves out the cloud folders inside, but not a copy of one (\(withoutCloud ?? -1))")
    let cloudItself = await FolderSizer.size(of: sizeHome.appendingPathComponent("Library/CloudStorage"), skippingNetworkAndCloud: true, home: sizeHome)
    check(cloudItself == nil, "a cloud folder itself gets no automatic size")
}


// MARK: - More archive formats
do {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-arch-\(UUID().uuidString)")
    let source = base.appendingPathComponent("src/inner")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: source.appendingPathComponent("a.txt"))
    let archive = base.appendingPathComponent("test.tar.xz")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = ["-cJf", archive.path, "-C", base.appendingPathComponent("src").path, "inner"]
    try process.run(); process.waitUntilExit()
    check(ArchiveFormat.detect(archive) != nil, "tar.xz is recognised as an archive")
    check(ArchiveFormat.detect(URL(fileURLWithPath: "/x/y.7z")) != nil && ArchiveFormat.detect(URL(fileURLWithPath: "/x/y.rar")) != nil, "7z and rar are recognised")
    let entries = try await ArchiveReader(url: archive).entries()
    check(entries.contains { $0.path.hasSuffix("inner/a.txt") && $0.size == 5 }, "tar.xz entries are listed with sizes")
    try? FileManager.default.removeItem(at: base)
} catch {
    check(false, "archive format test threw \(error)")
}


// MARK: - Archive extraction
do {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-extract-\(UUID().uuidString)")
    let src = base.appendingPathComponent("src")
    try FileManager.default.createDirectory(at: src.appendingPathComponent("one"), withIntermediateDirectories: true)
    try Data("a".utf8).write(to: src.appendingPathComponent("one/a.txt"))
    try Data("b".utf8).write(to: src.appendingPathComponent("b.txt"))
    func tar(_ args: [String]) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/tar"); p.arguments = args
        try p.run(); p.waitUntilExit()
    }
    let out = base.appendingPathComponent("out")
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let many = out.appendingPathComponent("many.tar.gz")
    try tar(["-czf", many.path, "-C", src.path, "one", "b.txt"])
    let single = out.appendingPathComponent("single.tar.xz")
    try tar(["-cJf", single.path, "-C", src.path, "one"])
    let zipped = out.appendingPathComponent("z.zip")
    let d = Process(); d.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); d.arguments = ["-c", "-k", "--sequesterRsrc", src.appendingPathComponent("b.txt").path, zipped.path]
    try d.run(); d.waitUntilExit()

    check(ArchiveExtractor.baseName(of: many) == "many", "base name drops .tar.gz")
    let manyOut = try ArchiveExtractor.extractHere(many)
    check(manyOut.lastPathComponent == "many" && FileManager.default.fileExists(atPath: manyOut.appendingPathComponent("one/a.txt").path), "several top-level items go into a folder named after the archive")
    let singleOut = try ArchiveExtractor.extractHere(single)
    check(singleOut.lastPathComponent == "one 2" || singleOut.lastPathComponent == "one", "a single top-level folder comes out as it is")
    let again = try ArchiveExtractor.extractHere(many)
    check(again.lastPathComponent == "many 2", "extracting again never overwrites: numbered name")
    let custom = try ArchiveExtractor.extract(zipped, into: out.appendingPathComponent("Chosen"))
    check(FileManager.default.fileExists(atPath: custom.appendingPathComponent("b.txt").path), "zip extracts into a chosen folder")
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasPrefix(".gubu-extract") }
    check(leftovers.isEmpty, "no staging folders are left behind")
    try? FileManager.default.removeItem(at: base)
} catch {
    check(false, "archive extraction test threw \(error)")
}


// MARK: - Finder tags
do {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-tags-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let a = base.appendingPathComponent("a.txt"), b = base.appendingPathComponent("b.txt")
    try Data("a".utf8).write(to: a); try Data("b".utf8).write(to: b)
    let red = FileTags.standard[0]
    try FileTags.toggle(red, on: [a])
    check(FileTags.tags(of: a) == [red], "a tag is written with its color")
    check((try? a.resourceValues(forKeys: [.tagNamesKey]).tagNames) == ["Red"], "macOS reads the written tag")
    try FileTags.toggle(red, on: [a, b])
    check(FileTags.tags(of: b) == [red] && FileTags.tags(of: a) == [red], "toggling on a mixed selection adds the tag to all")
    try FileTags.toggle(red, on: [a, b])
    check(FileTags.tags(of: a).isEmpty && FileTags.tags(of: b).isEmpty, "toggling again removes it from all")
    try FileTags.setTags([FileTag(name: "Projekt X", color: 0), FileTags.standard[4]], on: a)
    check(FileTags.tags(of: a).map(\.name) == ["Projekt X", "Blue"], "custom tags keep their order")
    check(FileTags.parse("Green") == FileTag(name: "Green", color: 2), "a standard tag without color number gets its color")
    let listed = try await LocalFileProvider().list(base, options: ListOptions())
    check(listed.first { $0.name == "a.txt" }?.tags.count == 2, "listings carry the tags")
    try? FileManager.default.removeItem(at: base)
} catch {
    check(false, "tags test threw \(error)")
}


// MARK: - Drop rules
do {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-drop-\(UUID().uuidString)")
    let target = base.appendingPathComponent("target")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let file = base.appendingPathComponent("doc.txt")
    try Data("x".utf8).write(to: file)
    check(DropRules.action(sources: [file], destination: target, option: false, command: false) == .move, "same volume without keys moves")
    check(DropRules.action(sources: [file], destination: target, option: true, command: false) == .copy, "Option copies")
    check(DropRules.action(sources: [file], destination: target, option: false, command: true) == .move, "Command moves")
    check(DropRules.action(sources: [file], destination: target, option: true, command: true) == .alias, "Option-Command makes an alias")
    let aliases = try DropRules.makeAliases(for: [file], in: target)
    let resolved = try? URL(resolvingAliasFileAt: aliases[0])
    check(resolved?.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path, "the alias points to the original")
    check((try? aliases[0].resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true, "macOS sees an alias file")
    try? FileManager.default.removeItem(at: base)
} catch {
    check(false, "drop rules test threw \(error)")
}


// MARK: - Configuring the favorites
do {
    func named(_ name: String) -> Favorite { Favorite(name: name, path: "/" + name) }
    let a = named("a"), b = named("b"), c = named("c")
    let sub = Favorite(kind: .group, name: "Sub", children: [])
    let other = Favorite(kind: .group, name: "Other", children: [])
    var list = FavoritesList([a, b, sub, c])
    func names(_ list: FavoritesList) -> String {
        list.items.map { $0.kind == .group ? "\($0.name)(\(($0.children ?? []).map(\.name).joined(separator: " ")))" : $0.name }.joined(separator: " ")
    }
    list.move(a.id, to: sub.id, at: 0)
    check(names(list) == "b Sub(a) c", "a favorite moves into a submenu (\(names(list)))")
    list.move(c.id, to: sub.id, at: 0)
    list.move(c.id, to: sub.id, at: 2)
    check(names(list) == "b Sub(a c)", "and down inside it (\(names(list)))")
    list.move(b.id, to: nil, at: 2)
    check(names(list) == "Sub(a c) b", "and down at the top (\(names(list)))")
    list.insert(other, in: nil, at: 0)
    check(!list.canMove(other.id, to: sub.id) && list.canMove(other.id, to: nil), "a submenu goes into no other submenu")
    list.move(other.id, to: sub.id, at: 0)
    check(names(list) == "Other() Sub(a c) b", "not even when asked to (\(names(list)))")
    list.move(a.id, to: nil, at: 0)
    check(names(list) == "a Other() Sub(c) b", "a favorite comes out of a submenu (\(names(list)))")
    check(list.placeForNew(submenu: false, selected: sub.id) == (sub.id, 1), "a folder goes into the submenu selected")
    check(list.placeForNew(submenu: false, selected: c.id) == (sub.id, 1), "or after the item selected in it")
    check(list.placeForNew(submenu: true, selected: c.id) == (nil, 3), "a submenu goes after the one the selection is in")
    check(list.placeForNew(submenu: false, selected: nil) == (nil, 4), "with nothing selected it goes to the end")
    check(list.setTitle(" Work ", of: c.id) && list.item(c.id)?.name == "Work" && list.item(c.id)?.path == "/c", "a title changes, the folder stays")
    check(!list.setTitle("  ", of: c.id) && list.item(c.id)?.name == "Work", "an empty title is not taken")
    check(list.setPath("/usr/share/", of: c.id) && list.item(c.id)?.path == "/usr/share", "the folder of a favorite changes")
    check(!list.setPath("share", of: c.id) && !list.setPath("/usr", of: sub.id), "not to half a path, and a submenu has none")
    check(list.item(for: URL(fileURLWithPath: "/usr/share"))?.id == c.id, "a folder is found in a submenu")
    let roots = list.stored(in: Favorite.defaults)
    check(FavoritesList(roots: roots) == list && roots.count == Favorite.defaults.count, "the list goes into the stored tree and out again")
    check(FavoritesEditing.contains(URL(fileURLWithPath: "/usr/share"), in: roots), "a favorite in a submenu counts as one")
    let out = FavoritesEditing.add([URL(fileURLWithPath: "/usr/share")], at: nil, in: roots)
    check(names(FavoritesList(roots: out)) == "a Other() Sub() b Work", "dropped on the sidebar again it comes out of the submenu (\(names(FavoritesList(roots: out))))")
    let gone = FavoritesEditing.remove(c.id, in: roots)
    check(names(FavoritesList(roots: gone)) == "a Other() Sub() b", "and it can be removed there")
    list.remove(sub.id)
    check(names(list) == "a Other() b", "a submenu goes with what is in it")
}

// MARK: - Favorites editing
do {
    let roots = Favorite.defaults
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-fav-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let added = FavoritesEditing.add([tmp], at: 1, in: roots)
    let children = added[0].children ?? []
    check(children.count == 6 && children[1].path == tmp.standardizedFileURL.path, "a dropped folder becomes a favorite at the drop position")
    let again = FavoritesEditing.add([tmp], at: 0, in: added)
    check(again[0].children?.count == 6 && again[0].children?[0].path == tmp.standardizedFileURL.path, "dropping an existing favorite moves it instead of adding it twice")
    let firstID = children[0].id
    let moved = FavoritesEditing.move(firstID, to: 3, in: added)
    check(moved[0].children?[2].id == firstID, "moving a favorite down lands before the drop gap")
    let removed = FavoritesEditing.remove(children[1].id, in: added)
    check(removed[0].children?.count == 5 && !(removed[0].children?.contains { $0.path == tmp.standardizedFileURL.path } ?? true), "removing a favorite takes it out of the sidebar")
    try? FileManager.default.removeItem(at: tmp)
} catch {
    check(false, "favorites editing test threw \(error)")
}


// MARK: - Sidebar order
do {
    let suite = "gubu-sidebar-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let order = SidebarOrder(defaults: defaults)
    order.sections = ["tags", "favorites"]
    let sorted = SidebarOrder.sorted(["favorites", "locations", "network", "tags"], key: { $0 }, order: order.sections)
    check(sorted == ["tags", "favorites", "locations", "network"], "stored sections come first in their order, new ones keep their place after them")
    check(SidebarOrder.moving(["a", "b", "c", "d"], from: 0, to: 3) == ["b", "c", "a", "d"], "moving down lands before the drop gap")
    check(SidebarOrder.moving(["a", "b", "c", "d"], from: 3, to: 1) == ["a", "d", "b", "c"], "moving up lands at the drop gap")
    order.setItems(["/Volumes/B", "/"], in: "locations")
    check(SidebarOrder.sorted(["/", "/Volumes/A", "/Volumes/B"], key: { $0 }, order: order.items(in: "locations")) == ["/Volumes/B", "/", "/Volumes/A"], "a section's items follow their saved order")
    defaults.removePersistentDomain(forName: suite)
}


// MARK: - 3D model preview
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-model-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // A 20 × 10 × 5 box corner: two triangles in ASCII STL.
    let stl = """
    solid test
    facet normal 0 0 1
     outer loop
      vertex 0 0 0
      vertex 20 0 0
      vertex 20 10 5
     endloop
    endfacet
    facet normal 0 0 1
     outer loop
      vertex 0 0 0
      vertex 20 10 5
      vertex 0 10 0
     endloop
    endfacet
    endsolid test
    """
    let url = dir.appendingPathComponent("part.stl")
    try stl.write(to: url, atomically: true, encoding: .utf8)
    check(ModelPreview.isModel(url), "STL files are recognized as 3D models")
    check(!ModelPreview.isModel(dir.appendingPathComponent("notes.txt")), "text files are not 3D models")
    let info = ModelPreview.info(of: MDLAsset(url: url))
    check(info.triangles == 2, "the triangle count of an STL is read")
    check(abs(info.size.x - 20) < 0.01 && abs(info.size.y - 10) < 0.01 && abs(info.size.z - 5) < 0.01, "the size of an STL is read")
    try? FileManager.default.removeItem(at: dir)
} catch {
    check(false, "3D model test threw \(error)")
}


// MARK: - Tagging by drop
do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-tagdrop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("b.txt")
    try "a".write(to: a, atomically: true, encoding: .utf8)
    try "b".write(to: b, atomically: true, encoding: .utf8)
    let red = FileTag(name: "Red", color: 6)
    try FileTags.setTags([red], on: a)
    try FileTags.add(red, to: [a, b])
    check(FileTags.tags(of: a).map(\.name) == ["Red"], "adding a tag a file has keeps it once")
    check(FileTags.tags(of: b).map(\.name) == ["Red"], "adding a tag tags files without it")
    try? FileManager.default.removeItem(at: dir)
} catch {
    check(false, "tag drop test threw \(error)")
}


// MARK: - Color tags in any language
do {
    check(FileTags.isColorTag(FileTag(name: "Lila", color: 3)), "a German color tag is a color tag")
    check(FileTags.isColorTag(FileTag(name: "Rouge", color: 6)), "a French color tag is a color tag")
    check(!FileTags.isColorTag(FileTag(name: "Büro", color: 6)), "an own tag with a color is not a color tag")
    check(FileTags.isColorTag(FileTag(name: "Rosso", color: 0), extra: [:]), "a color name without a stored color is a color tag")
    check(FileTags.same(FileTag(name: "Purple", color: 3), FileTag(name: "Lila", color: 3)), "Purple and Lila are the same tag")
    check(!FileTags.same(FileTag(name: "Red", color: 6), FileTag(name: "Büro", color: 6)), "a color tag differs from an own tag of that color")
    check(FileTags.colorNames(for: 3, extra: ["Viola-X"]).contains("Viola-X"), "the system's own color names are added")
}


// MARK: - CSV preview
do {
    let semicolon = CSVTable(text: "Name;Ort;Betrag\nAnna;Berlin;12,50\nBen;\"Köln; Mitte\";3,00\n")
    check(semicolon.delimiter == ";", "semicolon CSV is detected even with decimal commas")
    check(semicolon.rows.count == 3 && semicolon.columnCount == 3, "semicolon CSV has 3 rows and 3 columns")
    check(semicolon.rows[2][1] == "Köln; Mitte", "a quoted field keeps its separator")
    let comma = CSVTable(text: "a,b,c\r\n1,\"x \"\"quoted\"\"\",3\r\n4,\"two\nlines\",6")
    check(comma.delimiter == ",", "comma CSV is detected")
    check(comma.rows[1][1] == "x \"quoted\"", "doubled quotes become one quote")
    check(comma.rows[2][1] == "two\nlines", "a quoted field may span lines")
    check(CSVTable(text: "a\tb\n1\t2\n").delimiter == "\t", "tab separated text is detected")
    check(CSVTable(text: "a|b|c\n1|2|3\n").delimiter == "|", "pipe separated text is detected")
    check(CSVTable.isTable(URL(fileURLWithPath: "/x/Data.CSV")), "CSV files are recognized")
}


// MARK: - Quick Look in the preview
do {
    func pick(_ name: String, local: Bool = true, directory: Bool = false, media: Bool = false) -> PreviewRenderer {
        PreviewRouting.renderer(for: URL(fileURLWithPath: "/x/" + name), .init(isDirectory: directory, isLocal: local, isMedia: media))
    }
    // Documents Gubu has no renderer for go to Quick Look.
    for name in ["Brief.docx", "Alt.doc", "Zahlen.xlsx", "Alt.xls", "Folien.pptx", "Alt.ppt",
                 "Text.pages", "Tabelle.numbers", "Vortrag.key", "Offen.odt", "Offen.ods",
                 "Schrift.ttf", "Schrift.otf", "Schrift.woff2", "Notiz.rtf", "Buch.epub", "Seite.webarchive"] {
        check(pick(name) == .quickLook, "\(name) is shown by Quick Look (got \(pick(name)))")
    }
    // Gubu's own renderers come first.
    check(pick("a.txt") == .text, "plain text stays with the text view")
    check(pick("data.csv") == .text, "CSV stays a table, not a spreadsheet for Quick Look")
    check(pick("data.json") == .text && pick("README.md") == .text && pick("index.html") == .text, "JSON, Markdown and HTML stay text")
    check(pick("main.swift") == .text, "code stays text with syntax colors")
    check(pick("photo.jpg") == .image && pick("photo.heic") == .image, "pictures stay with the image view")
    check(pick("logo.svg") == .svg, "SVG stays with its own view")
    check(pick("doc.pdf") == .pdf, "PDFs stay with the PDF view")
    check(pick("film.mov", media: true) == .media, "media stays with the player")
    check(pick("part.stl") == .model, "3D models stay with the model view")
    check(pick("stuff.zip") == .archive && pick("stuff.tar.gz") == .archive, "archives stay a contents list")
    check(pick("Folder", directory: true) == .folder, "a folder gets the treemap")
    check(pick("Gubu.app", directory: true) == .folder, "an app bundle gets the treemap, not Quick Look")
    check(pick("Notes.rtfd", directory: true) == .quickLook, "an RTFD package is a document for Quick Look")
    check(pick("unknown.bin") == .text, "unknown files are first read as text")
    // Files on servers keep today's preview.
    check(pick("Brief.docx", local: false) == .text, "a Word file on a server is not given to Quick Look")
    check(pick("Notes.rtfd", local: false, directory: true) == .folder, "an RTFD on a server stays a folder")
    check(pick("photo.jpg", local: false) == .image, "a picture on a server still shows as one")
    check(PreviewRouting.quickLookForBinary(isLocal: true), "a local file that is not text may still go to Quick Look")
    check(!PreviewRouting.quickLookForBinary(isLocal: false), "a remote file that is not text keeps the message")
    check(PreviewRouting.prefersQuickLook(URL(fileURLWithPath: "/x/noext"), contentType: .rtf), "the file's own type counts when the name has no extension")
    check(PreviewRouting.isLocal(FileManager.default.temporaryDirectory), "the temporary folder is local")
    check(!PreviewRouting.isLocal(URL(string: "sftp://host/file.docx")!), "an SFTP address is not local")
}


// MARK: - JSON and XML formatting
do {
    let json = StructuredText.json("{\"b\":1,\"a\":[1,2,{}],\"s\":\"x, {y}: \\\"z\\\"\"}")
    check(json == "{\n  \"b\": 1,\n  \"a\": [\n    1,\n    2,\n    {}\n  ],\n  \"s\": \"x, {y}: \\\"z\\\"\"\n}", "JSON is indented in its own order, strings untouched")
    check(StructuredText.json("{nope") == nil, "invalid JSON is not formatted")
    let xml = StructuredText.xml("<a><b x=\"1\">t</b><c/></a>")
    check(xml?.contains("\n    <b x=\"1\">t</b>") == true, "XML is indented")
    check(StructuredText.xml("<a><b></a>") == nil, "broken XML is not formatted")
    check(StructuredText.kind(for: URL(fileURLWithPath: "/x/data.json")) == .json, "JSON files are recognized")
    check(StructuredText.kind(for: URL(fileURLWithPath: "/x/feed.xml")) == .xml, "XML files are recognized")
}

// MARK: - Named shortcut layouts

do {
    let suite = "GubuSelfTest.layouts.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ShortcutStore(defaults: defaults, storageKey: "s")
    let builtIn = KeyboardShortcut(key: "d", modifiers: [.command, .shift])
    check(store.shortcut(forID: "goToStandardFolder:desktop", builtIn: builtIn) == builtIn, "any menu item starts with its built-in key")
    let mine = KeyboardShortcut(key: "j", modifiers: [.command, .option])
    store.set(mine, forID: "goToStandardFolder:desktop")
    check(store.shortcut(forID: "goToStandardFolder:desktop", builtIn: builtIn) == mine, "any menu item can get its own key")
    let copy = "Copy of " + ShortcutPreset.standard.title
    check(store.currentLayout == .saved(copy) && store.layoutNames == [copy], "the first change to a ready-made layout makes a copy of it")
    store.use(.preset(.standard))
    check(store.shortcut(forID: "goToStandardFolder:desktop", builtIn: builtIn) == builtIn, "the ready-made layout is as it was")
    store.reset(id: "goToStandardFolder:desktop")
    check(store.activeLayoutName == nil, "putting back what was not changed makes no copy")
    store.set(nil, forID: "refresh:")
    check(store.layoutNames == [copy, copy + " 2"] && store.activeLayoutName == copy + " 2", "changed again, it gets a second copy (\(store.layoutNames))")
    store.renameLayout(copy + " 2", to: copy)
    check(store.layoutNames == [copy, copy + " 2"], "a copy does not replace another one by its name")
    store.deleteLayout(named: copy + " 2")
    check(store.currentLayout == .preset(.standard) && !store.isCustomized(id: "refresh:"), "without its copy the ready-made layout is used again")
    store.useLayout(named: copy)
    store.renameLayout(copy, to: "Mine")
    check(store.activeLayoutName == "Mine" && store.layoutNames == ["Mine"], "the copy gets a name")
    store.set(nil, forID: "refresh:")
    store.setPreset(.standard)
    check(store.activeLayoutName == nil, "choosing a preset leaves the saved layout")
    check(store.shortcut(forID: "goToStandardFolder:desktop", builtIn: builtIn) == builtIn, "a preset brings the built-in keys back")
    check(store.useLayout(named: "Mine"), "a saved layout can be chosen again")
    check(store.shortcut(forID: "goToStandardFolder:desktop", builtIn: builtIn) == mine, "a chosen layout brings its keys back")
    check(store.shortcut(forID: "refresh:", builtIn: KeyboardShortcut(key: "r", modifiers: [.command])) == nil, "changes made while a layout is in use are saved into it")
    store.renameLayout("Mine", to: "Work")
    check(store.activeLayoutName == "Work" && store.layoutNames == ["Work"], "a layout can be renamed")
    store.deleteLayout(named: "Work")
    check(store.layoutNames.isEmpty && store.activeLayoutName == nil, "a layout can be deleted")
    check(store.shortcut(forID: "goToStandardFolder:desktop", builtIn: builtIn) == builtIn, "deleting it brings the ready-made keys back")

    // Keys changed with a Gubu that made no copies yet.
    let was = #"{"refresh:":{"key":"j","modifiers":4},"same:":{"key":"d","modifiers":3}}"#
    defaults.set(Data(was.utf8), forKey: "was")
    let updated = ShortcutStore(defaults: defaults, storageKey: "was")
    updated.moveChangesIntoCopy(of: [("refresh:", nil), ("same:", builtIn)])
    check(updated.currentLayout == .saved(copy) && updated.shortcut(forID: "refresh:", builtIn: nil) == KeyboardShortcut(key: "j", modifiers: [.option]), "keys changed before an update go into a copy")
    check(!updated.isCustomized(id: "same:"), "those that are no change do not")
    let untouched = ShortcutStore(defaults: defaults, storageKey: "untouched")
    untouched.moveChangesIntoCopy(of: [("refresh:", nil)])
    check(untouched.layoutNames.isEmpty, "and without changes there is no copy")
    store.setPreset(.classicCommander)
    check(store.shortcut(forID: ShortcutCommand.newFolder.menuID, builtIn: builtIn) == KeyboardShortcut(key: ShortcutKey.f7, modifiers: []), "a preset's keys apply to their menu items")
}

// MARK: - Two keys per command

do {
    let suite = "GubuSelfTest.twoKeys.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ShortcutStore(defaults: defaults, storageKey: "s")
    let copyBuiltIn = KeyboardShortcut(key: "c", modifiers: [.command, .control])
    let f5 = KeyboardShortcut(key: ShortcutKey.f5, modifiers: [])
    check(store.keys(forID: "copyToOtherPane:", builtIn: copyBuiltIn) == [copyBuiltIn, f5], "the default layout adds F5 as a second key for copy")
    check(store.shortcut(forID: "copyToOtherPane:", builtIn: copyBuiltIn) == copyBuiltIn, "the first key is the one the menu shows")

    let optionJ = KeyboardShortcut(key: "j", modifiers: [.option])
    let optionK = KeyboardShortcut(key: "k", modifiers: [.option])
    store.setKeys([optionJ, optionK, optionJ, f5], forID: "refresh:")
    check(store.keys(forID: "refresh:", builtIn: nil) == [optionJ, optionK], "a command keeps at most two different keys")
    let reloaded = ShortcutStore(defaults: defaults, storageKey: "s")
    check(reloaded.keys(forID: "refresh:", builtIn: nil) == [optionJ, optionK], "both keys persist")
    store.saveLayout(named: "Two")
    store.setPreset(.standard)
    store.useLayout(named: "Two")
    check(store.keys(forID: "refresh:", builtIn: nil) == [optionJ, optionK], "a saved layout keeps both keys")
    store.setKeys([], forID: "refresh:")
    check(store.keys(forID: "refresh:", builtIn: KeyboardShortcut(key: "r", modifiers: [.command])).isEmpty, "both keys can be removed")
    store.reset(id: "refresh:")

    // A layout saved before second keys existed still loads.
    let old = #"{"refresh:":{"key":"j","modifiers":4}}"#
    defaults.set(Data(old.utf8), forKey: "old")
    let oldStore = ShortcutStore(defaults: defaults, storageKey: "old")
    check(oldStore.keys(forID: "refresh:", builtIn: nil) == [optionJ], "keys saved before second keys existed are read")

    // Each key goes to one command: own before preset before built-in.
    let resolveStore = ShortcutStore(defaults: defaults, storageKey: "resolve")
    resolveStore.setPreset(.windowsLinux)
    let optionLeft = KeyboardShortcut(key: ShortcutKey.leftArrow, modifiers: [.option])
    let items: [(id: String, builtIn: KeyboardShortcut?)] = [
        ("other:", optionLeft),
        ("goBack:", KeyboardShortcut(key: "[", modifiers: [.command])),
        ("third:", KeyboardShortcut(key: "y", modifiers: [.control]))
    ]
    var resolved = resolveStore.resolvedKeys(for: items)
    check(resolved["goBack:"]?.first == optionLeft, "the layout's key goes to its command")
    check(resolved["other:"] == [], "a built-in key the layout gave away is dropped")
    check(resolved["third:"] == [KeyboardShortcut(key: "y", modifiers: [.control])], "other built-in keys stay")
    resolveStore.setKeys([optionLeft], forID: "third:")
    resolved = resolveStore.resolvedKeys(for: items)
    check(resolved["third:"] == [optionLeft], "the user's own key wins over the layout's")
    check(resolved["goBack:"]?.contains(optionLeft) == false, "and the layout's command loses that key only")
    check(resolved["goBack:"]?.count == 1, "its other key stays")
}

// MARK: - Shortcut layout files

do {
    let suite = "GubuSelfTest.layoutFiles.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let samples: [(KeyboardShortcut, String)] = [
        (KeyboardShortcut(key: "n", modifiers: [.command, .shift]), "shift+cmd+n"),
        (KeyboardShortcut(key: ShortcutKey.f5, modifiers: []), "F5"),
        (KeyboardShortcut(key: ShortcutKey.leftArrow, modifiers: [.option]), "opt+left"),
        (KeyboardShortcut(key: ShortcutKey.returnKey, modifiers: [.control, .option, .shift, .command]), "ctrl+opt+shift+cmd+return"),
        (KeyboardShortcut(key: "+", modifiers: [.command]), "cmd+plus"),
        (KeyboardShortcut(key: "\\", modifiers: [.control]), "ctrl+\\")
    ]
    for (shortcut, text) in samples {
        check(ShortcutLayoutFile.text(for: shortcut) == text, "a key is written as \(text)")
        check(ShortcutLayoutFile.shortcut(from: text) == shortcut, "\(text) is read back")
    }
    check(ShortcutLayoutFile.shortcut(from: "Cmd+Shift+N") == samples[0].0, "keys are read in any case")
    check(ShortcutLayoutFile.shortcut(from: "hyper+n") == nil, "an unknown modifier is no key")
    check(ShortcutLayoutFile.shortcut(from: "cmd+") == nil, "a missing key is no key")

    let store = ShortcutStore(defaults: defaults, storageKey: "s")
    store.setPreset(.classicCommander)
    let own = KeyboardShortcut(key: "j", modifiers: [.option])
    store.setKeys([own, samples[1].0], forID: "refresh:")
    store.setKeys([], forID: "quickLook:")
    store.saveLayout(named: "Desk")
    let exported = store.exportedLayout()
    check(exported.name == "Desk" && exported.preset == .classicCommander, "the file carries the layout's name and preset")

    let other = ShortcutStore(defaults: defaults, storageKey: "other")
    let read = try? ShortcutLayoutFile(data: exported.data())
    check(read == exported, "a layout file is read back as written")
    if let read { other.importLayout(read, named: "Imported") }
    check(other.activeLayoutName == "Imported" && other.preset == .classicCommander, "an imported layout is saved and used")
    check(other.keys(forID: "refresh:", builtIn: nil) == [own, samples[1].0], "an imported layout brings its keys")
    check(other.keys(forID: "quickLook:", builtIn: KeyboardShortcut(key: "y", modifiers: [.command])).isEmpty, "and the keys it took away")
    other.setPreset(.standard)
    check(other.useLayout(named: "Imported") && other.keys(forID: "refresh:", builtIn: nil) == [own, samples[1].0], "an imported layout can be chosen again")

    let unsaved = ShortcutStore(defaults: defaults, storageKey: "fresh")
    check(unsaved.exportedLayout().name == ShortcutPreset.standard.title, "a preset in use is exported under its title")

    // A file lists every command; on import only keys that differ from the
    // preset's, or are marked changed, become the user's own.
    let f5 = KeyboardShortcut(key: ShortcutKey.f5, modifiers: [])
    var listed = ShortcutLayoutFile(name: "All", preset: .classicCommander, keys: [:], commands: [
        .init(id: "copyToOtherPane:", menu: "File › Copy to Other Pane", keys: [f5], changed: false),
        .init(id: "refresh:", menu: "View › Refresh", keys: [own], changed: false),
        .init(id: "quickLook:", menu: "File › Quick Look", keys: [], changed: true)
    ])
    let listedData = listed.data()
    let listedText = String(decoding: listedData, as: UTF8.self)
    check(listedText.contains("\"menu\" : \"View › Refresh\"") && listedText.contains("\"about\""), "a file lists every command with its place in the menu (\(listedText.prefix(200)))")
    check(!listedText.contains("\"keys\" : {"), "and no separate list of changed keys")
    let listedRead = try? ShortcutLayoutFile(data: listedData)
    check(listedRead == listed, "a file with every command is read back as written")
    listed = listedRead ?? listed
    let changed = listed.changedKeys { id in ShortcutPreset.classicCommander.keys[id] ?? [] }
    check(changed["copyToOtherPane:"] == nil, "a command with the preset's keys stays unchanged")
    check(changed["refresh:"] == [own], "a command with other keys takes them")
    check(changed["quickLook:"] == [], "a command marked changed keeps its keys, none included")

    let oldFile = #"{"format":"dev.gubu.shortcut-layout","version":1,"name":"x","preset":"standard","keys":{"refresh:":["opt+j"]}}"#
    check((try? ShortcutLayoutFile(data: Data(oldFile.utf8)))?.keys["refresh:"] == [own], "files of the first version are read")

    func readError(_ text: String) -> ShortcutLayoutFile.ReadError? {
        if case .failure(let error) = Result(catching: { try ShortcutLayoutFile(data: Data(text.utf8)) }) {
            return error as? ShortcutLayoutFile.ReadError
        }
        return nil
    }
    check(readError(#"{"a":1}"#) == .notALayout, "other JSON is not a layout")
    check(readError(#"{"format":"dev.gubu.shortcut-layout","version":9,"name":"x","preset":"standard","keys":{}}"#) == .newerVersion, "a newer file is refused")
    check(readError(#"{"format":"dev.gubu.shortcut-layout","version":1,"name":"x","preset":"nope","keys":{}}"#) == .unknownPreset("nope"), "an unknown preset is refused")
    check(readError(#"{"format":"dev.gubu.shortcut-layout","version":1,"name":"x","preset":"standard","keys":{"refresh:":["cmd+zz"]}}"#) == .unknownKey("cmd+zz"), "an unknown key is refused")
}

// MARK: - Switching layouts with a key

do {
    let suite = "GubuSelfTest.nextLayout.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ShortcutStore(defaults: defaults, storageKey: "s")
    check(store.currentLayout == .preset(.standard), "the layout in use starts as Gubu Default")
    check(store.useNextLayout() == .preset(.classicCommander) && store.preset == .classicCommander, "the next layout is the next ready-made one")
    check(store.useNextLayout() == .preset(.classicCommanderMac), "and then the one after")
    check(store.useNextLayout() == .preset(.windowsLinux), "and the last one")
    check(store.useNextLayout() == .preset(.standard), "after the last layout comes the first")

    let own = KeyboardShortcut(key: "j", modifiers: [.option])
    store.set(own, forID: "refresh:")
    store.renameLayout(store.activeLayoutName ?? "", to: "Desk")
    check(store.layoutChoices.last == .saved("Desk") && store.currentLayout == .saved("Desk"), "a saved layout is one of the choices")
    check(store.useNextLayout() == .preset(.standard), "from a saved layout the round starts again")
    for _ in 0..<ShortcutPreset.allCases.count { store.useNextLayout() }
    check(store.currentLayout == .saved("Desk") && store.shortcut(forID: "refresh:", builtIn: nil) == own, "the round reaches the saved layout with its keys")

    // The key that switches is the same in every layout.
    let switchKey = KeyboardShortcut(key: "k", modifiers: [.control, .option])
    let builtIn = KeyboardShortcut(key: "l", modifiers: [.control, .option, .command])
    store.set(switchKey, forID: ShortcutStore.nextLayoutCommandID)
    check(store.layoutNames == ["Desk"], "the switching key is no change to a layout")
    store.useNextLayout()
    check(store.shortcut(forID: ShortcutStore.nextLayoutCommandID, builtIn: builtIn) == switchKey, "the switching key stays when the layout changes")
    store.reset(id: ShortcutStore.nextLayoutCommandID)
    check(store.shortcut(forID: ShortcutStore.nextLayoutCommandID, builtIn: builtIn) == builtIn, "and can go back to its default")
}

// MARK: - Command palette

do {
    func score(_ query: String, _ name: String, _ menu: String = "") -> Int? {
        CommandMatcher.score(query: query, name: name, menu: menu)
    }
    check(score("", "New Folder") == 0, "an empty query matches every command")
    check(score("xyz", "New Folder") == nil, "a command without the letters does not match")
    check(score("new", "New Folder") != nil && score("NEW", "New Folder") == score("new", "New Folder"), "matching ignores case")
    check(score("ubergeordnet", "Übergeordneter Ordner") != nil, "matching ignores accents and umlauts")
    check((score("fold", "New Folder") ?? 0) > (score("fold", "Unfold All") ?? 0), "the start of a word counts more than its middle")
    check((score("new", "New Folder") ?? 0) > (score("new", "Open in New Tab") ?? 0), "the start of the name counts most")
    check(score("nf", "New Folder") != nil && score("nefo", "New Folder") != nil, "the first letters of words match")
    check(score("new", "Also in Network and Cloud Folders") == nil, "letters scattered inside a word do not match")
    check((score("new f", "New Folder") ?? 0) > (score("nf", "New Folder") ?? 0), "words as typed count more than scattered letters")
    check(score("folder new", "New Folder") != nil, "words match in any order")
    check(score("file", "Rename…", "File") != nil, "a word can match the menu")
    check((score("file", "New File", "File") ?? 0) > (score("file", "Rename…", "File") ?? 0), "the name counts more than the menu")
    check(score("file xyz", "New File", "File") == nil, "every word has to match")
    let names = ["Open in New Tab in Other Pane", "New Folder", "New Folder with Selection", "Refresh"]
    check(CommandMatcher.rank(names, query: "new fo", name: { $0 }, menu: { _ in "" }) == ["New Folder", "New Folder with Selection"],
          "commands are listed best first, the shorter name before the longer")
}

// MARK: - Sidebar sections

do {
    let suite = "GubuSelfTest.sidebarSections.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let sections = SidebarSections(defaults: defaults)
    check(sections.collapsed.isEmpty, "every sidebar section starts open")
    sections.setCollapsed(true, "tags")
    sections.setCollapsed(true, "locations")
    check(sections.isCollapsed("tags") && sections.isCollapsed("locations") && !sections.isCollapsed("cloud"), "closed sections are remembered by their key")
    check(SidebarSections(defaults: defaults).isCollapsed("tags"), "a closed section stays closed for the next launch")
    sections.setCollapsed(false, "tags")
    check(!sections.isCollapsed("tags") && sections.isCollapsed("locations"), "opening one section leaves the others as they are")
    sections.setCollapsed(true, "locations")
    check(defaults.stringArray(forKey: SidebarSections.collapsedKey) == ["locations"], "a section closed twice is stored once")

    check(sections.hidden.isEmpty, "every sidebar section starts shown")
    sections.setHidden(true, "network")
    check(sections.isHidden("network") && SidebarSections(defaults: defaults).isHidden("network"), "a hidden section stays hidden for the next launch")
    sections.setHidden(false, "network")
    check(!sections.isHidden("network"), "a hidden section can be shown again")
    check(SidebarSections.canHide("tags", shown: ["locations", "tags"]), "a section can be hidden while another one is shown")
    check(!SidebarSections.canHide("tags", shown: ["tags"]), "the last section shown cannot be hidden")
    check(SidebarSections.canHide("network", shown: ["tags"]), "a section that is not shown takes nothing away")

    let all = ["fav", "locations", "cloud", "tags", "workspaces"]
    check(SidebarOrder.moving(all, shown: ["fav", "locations", "tags"], from: 2, to: 0) == ["tags", "fav", "cloud", "locations", "workspaces"],
          "moving a shown section keeps the hidden ones in their places")
    check(SidebarOrder.moving(all, shown: ["fav", "locations", "tags"], from: 0, to: 3) == ["locations", "tags", "cloud", "fav", "workspaces"],
          "a section moved to the end of the shown ones takes the last shown place")
    check(SidebarOrder.moving(["fav"], shown: ["fav", "new"], from: 1, to: 0) == ["new", "fav"], "a shown section the order does not know yet is kept")
}

// MARK: - Recents

do {
    let home = "/Users/someone"
    func entry(_ path: String, _ minutesAgo: Double) -> RecentFiles.Entry {
        RecentFiles.Entry(path: path, lastUsed: Date(timeIntervalSince1970: 1_000_000 - minutesAgo * 60))
    }
    check(RecentFiles.isUserFile("/Users/someone/Documents/a.pdf", home: home), "a document in the home folder is recent")
    check(!RecentFiles.isUserFile("/Users/other/a.pdf", home: home) && !RecentFiles.isUserFile("/Users/someoneelse/a.pdf", home: home),
          "files outside the home folder are not listed")
    check(!RecentFiles.isUserFile("/Users/someone/.config/a.json", home: home) && !RecentFiles.isUserFile("/Users/someone/Code/.git/HEAD", home: home),
          "hidden files and files in hidden folders are not listed")
    check(!RecentFiles.isUserFile("/Users/someone/Library/Caches/x.png", home: home), "files in the Library are not listed")
    check(RecentFiles.isUserFile("/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/a.key", home: home)
          && RecentFiles.isUserFile("/Users/someone/Library/CloudStorage/OneDrive/a.docx", home: home),
          "files in iCloud Drive and other cloud drives are listed")
    let picked = RecentFiles.newestFirst([
        entry("/Users/someone/old.txt", 60),
        entry("/Users/someone/new.txt", 1),
        entry("/Users/someone/Library/Logs/x.log", 0),
        entry("/Users/someone/middle.txt", 30),
        entry("/Users/someone/old.txt", 5)
    ], home: home, limit: 2)
    check(picked.map(\.path) == ["/Users/someone/new.txt", "/Users/someone/old.txt"], "the newest files come first, each once, up to the limit (\(picked.map(\.path)))")
    check(RecentFiles.newestFirst([], home: home).isEmpty, "no recent files make an empty list")
    check(RecentFiles.query.contains("kMDItemLastUsedDate") && RecentFiles.query.contains("public.content"), "Recents asks Spotlight as Finder does")
}

// MARK: - Opening with keys held

do {
    check(OpenDestination.from(command: false, option: false) == .here, "a plain open stays where it was clicked")
    check(OpenDestination.from(command: true, option: false) == .newTabInOtherPane, "⌘ opens in a new tab in the other pane, beside the list clicked in")
    check(OpenDestination.from(command: false, option: true) == .otherPane, "⌥ opens in the other pane")
    check(OpenDestination.from(command: true, option: true) == .newTab, "⌥⌘ opens in a new tab on this side")
    // The keys' destinations are a setting.
    let keyDefaults = UserDefaults(suiteName: "gubu-selftest-openkeys-\(UUID().uuidString)")!
    let keyStore = OpenKeyRulesStore(defaults: keyDefaults)
    check(keyStore.current == .standard, "without a setting the keys open as they always did")
    keyStore.set(.newTab, for: .command)
    keyStore.set(.here, for: .both)
    check(OpenDestination.from(command: true, option: false, rules: keyStore.current) == .newTab
          && OpenDestination.from(command: true, option: true, rules: keyStore.current) == .here
          && OpenDestination.from(command: false, option: true, rules: keyStore.current) == .otherPane,
          "a key opens where the settings say; a key set to nothing opens as a plain open does")
    check(OpenKeyRulesStore(defaults: keyDefaults).current == keyStore.current, "the keys' destinations are remembered")
    keyStore.set(OpenKeyRules.standard.command, for: .command)
    keyStore.set(OpenKeyRules.standard.both, for: .both)
    check(OpenKeyRulesStore(defaults: keyDefaults).current == .standard
          && keyDefaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("Gubu.openKeys.") },
          "a key put back to its standard leaves no entry behind")
    check(OpenDestination.allCases.allSatisfy { $0.resolved(hasOtherPane: true) == $0 }, "with two panes every destination stays as it is")
    check(OpenDestination.otherPane.resolved(hasOtherPane: false) == .here
          && OpenDestination.newTabInOtherPane.resolved(hasOtherPane: false) == .newTab
          && OpenDestination.newTab.resolved(hasOtherPane: false) == .newTab,
          "in Single Pane mode ⌥ opens here and ⌥⌘ in a new tab here")
    check(OpenDestination.newTabInOtherPane.isOtherPane && OpenDestination.newTabInOtherPane.isNewTab
          && !OpenDestination.here.isOtherPane && !OpenDestination.otherPane.isNewTab,
          "a destination knows its side and whether it takes a new tab")
}

// MARK: - Terminal

do {
    check(TerminalSupport.shellQuote("it's") == "'it'\\''s'", "shell quoting keeps an apostrophe inside one word")
    let script = URL(fileURLWithPath: "/tmp/my dir/hello.py")
    check(TerminalSupport.isRunnable(script, isExecutable: false), "a Python file can be run")
    check(!TerminalSupport.isRunnable(URL(fileURLWithPath: "/tmp/notes.txt"), isExecutable: false), "a text file cannot be run")
    check(TerminalSupport.isRunnable(URL(fileURLWithPath: "/tmp/tool"), isExecutable: true), "an executable file can be run")
    check(TerminalSupport.runCommand(for: script, isExecutable: false) == "cd '/tmp/my dir' && python3 'hello.py'", "a script runs with its interpreter from its own folder")
    check(TerminalSupport.runCommand(for: script, isExecutable: true) == "cd '/tmp/my dir' && './hello.py'", "an executable script starts by itself")
    check(TerminalSupport.runCommand(for: URL(fileURLWithPath: "/tmp/notes.txt"), isExecutable: false) == nil, "no command for a file that cannot run")
    check(TerminalSupport.appleScriptString("say \"hi\"") == "\"say \\\"hi\\\"\"", "AppleScript strings escape quotes")
    check(TerminalSupport.app(bundleID: "com.googlecode.iterm2")?.supportsTabs == true, "iTerm can open tabs")
    check(TerminalSupport.app(bundleID: "dev.warp.Warp-Stable")?.canRunCommands == false, "Warp hands scripts to Terminal")
    let suite = "GubuSelfTest.terminal.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = TerminalSettings(defaults: defaults)
    check(settings.bundleID == "com.apple.Terminal" && settings.confirmsRun && !settings.opensTabs, "terminal settings start with Terminal, asking, no tabs")
    settings.bundleID = "com.googlecode.iterm2"
    settings.opensTabs = true
    check(TerminalSettings(defaults: defaults).bundleID == "com.googlecode.iterm2" && TerminalSettings(defaults: defaults).opensTabs, "terminal settings persist")
}

// MARK: - Workspaces

do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-ws-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir.appendingPathComponent("a/b"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = WorkspaceStore(fileURL: dir.appendingPathComponent("workspaces.json"))
    check(store.load().isEmpty, "no workspaces at first")
    let first = store.add(Workspace(name: "Project", leftTabs: [PaneState(path: "/tmp")], rightTabs: [PaneState(path: "/usr")]))
    store.add(Workspace(name: "Photos", leftTabs: [PaneState(path: "/a")], rightTabs: [PaneState(path: "/b")]))
    check(store.load().map(\.name) == ["Project", "Photos"], "workspaces keep their order")
    store.add(Workspace(name: "project", leftTabs: [PaneState(path: "/x"), PaneState(path: "/y")], rightTabs: [PaneState(path: "/z")], leftActiveTab: 1))
    let replaced = store.load()
    check(replaced.count == 2 && replaced[0].id == first.id && replaced[0].name == "Project" && replaced[0].leftTabs.count == 2 && replaced[0].leftActiveTab == 1, "saving under an existing name replaces its tabs")
    store.rename(first.id, to: "  Work  ")
    check(store.load()[0].name == "Work", "renaming trims the name")
    store.rename(first.id, to: "   ")
    check(store.load()[0].name == "Work", "an empty name is refused")
    store.update(first.id, with: Workspace(name: "ignored", leftTabs: [PaneState(path: "/q")], rightTabs: [PaneState(path: "/r")]))
    check(store.load()[0].name == "Work" && store.load()[0].leftTabs.map(\.path) == ["/q"], "updating keeps the name, takes the tabs")
    store.move(from: 1, to: 0)
    check(store.load().map(\.name) == ["Photos", "Work"], "workspaces can be reordered")
    store.delete(first.id)
    check(store.load().map(\.name) == ["Photos"], "deleting removes only that workspace")

    let unsaved = Workspace(name: "", leftTabs: [PaneState(path: "/Users/x/Aurora"), PaneState(path: "/tmp")], rightTabs: [PaneState(path: "/Users/x/Photos")], leftActiveTab: 0)
    check(unsaved.suggestedName == "Aurora + Photos", "unsaved tabs are named after the folders of the active tabs")
    check(Workspace(name: "", leftTabs: [PaneState(path: "/a/Same")], rightTabs: [PaneState(path: "/b/Same")]).suggestedName == "Same", "the same folder name is not repeated")
    check(Workspace(name: "", leftTabs: [PaneState(path: "/")], rightTabs: [PaneState(path: "/tmp")]).suggestedName == "/ + tmp", "the root folder keeps its slash")
    var renamed = unsaved
    renamed.name = "Other"
    renamed.leftActiveTab = 1
    check(unsaved.hasSameTabs(as: renamed), "the same folders in the same tabs count as the same tabs")
    check(!unsaved.hasSameTabs(as: Workspace(name: "", leftTabs: [PaneState(path: "/tmp")], rightTabs: [PaneState(path: "/Users/x/Photos")])), "other folders are other tabs")

    let deep = dir.appendingPathComponent("a/b").path
    check(FolderFallback.existingFolder(for: deep) == (deep as NSString).standardizingPath, "an existing folder stays")
    check(FolderFallback.existingFolder(for: deep + "/gone/too") == (deep as NSString).standardizingPath, "a missing folder falls back to its nearest parent")
    check(FolderFallback.existingFolder(for: "/Volumes/NoSuchDrive/x", home: "/home-x") == "/home-x", "a missing drive falls back to home")
}

// MARK: - Folder history

do {
    let suite = "GubuSelfTest.recent.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let recent = RecentFolders(defaults: defaults)
    recent.add("/usr", home: "/home-x")
    recent.add("/tmp", home: "/home-x")
    recent.add("/usr/", home: "/home-x")
    recent.add("/home-x", home: "/home-x")
    recent.add("/", home: "/home-x")
    check(recent.paths == ["/usr", "/tmp"], "recent folders: newest first, no duplicates, no home or /")
    for index in 0..<30 { recent.add("/tmp/r\(index)", home: "/home-x") }
    check(recent.paths.count == RecentFolders.limit && recent.paths.first == "/tmp/r29", "recent folders keep the newest \(RecentFolders.limit)")
    check(recent.existing().isEmpty, "recent folders leave out folders that are gone")
    recent.clear()
    check(recent.paths.isEmpty, "recent folders can be cleared")

    let history = await MainActor.run { () -> (String, [String], [String], String, Int) in
        let model = BrowserModel(
            provider: LocalFileProvider(),
            directory: URL(fileURLWithPath: "/", isDirectory: true),
            settings: .default,
            settingsStore: nil
        )
        for path in ["/usr", "/usr/bin", "/tmp"] {
            model.navigate(to: URL(fileURLWithPath: path, isDirectory: true))
        }
        model.goBack(steps: 2)
        let afterBack = model.directory.path
        let back = model.backStack.map(\.path)
        let forward = model.forwardStack.map(\.path)
        model.goForward(steps: 2)
        model.goBack(steps: 9)
        return (afterBack, back, forward, model.directory.path, model.backStack.count)
    }
    check(history.0 == "/usr", "going back two steps lands two folders back")
    check(history.1 == ["/"] && history.2 == ["/tmp", "/usr/bin"], "skipped folders move onto the forward stack")
    check(history.3 == "/tmp" && history.4 == 3, "going further back than the history does nothing")
}

// MARK: - Select by pattern

do {
    let images = SelectionPattern("*.jpg; *.PNG , IMG_2024*")
    check(images.patterns.count == 3, "patterns split at semicolons and commas")
    check(images.matches("Beach.JPG") && images.matches("icon.png") && images.matches("IMG_2024_01.heic"), "patterns match ignoring case")
    check(!images.matches("notes.txt") && !images.matches("photo.jpeg"), "patterns leave other names out")
    let plain = SelectionPattern("report")
    check(plain.matches("Q3 Report final.pdf") && !plain.matches("summary.pdf"), "text without wildcards matches names containing it")
    check(SelectionPattern(" ; ").isEmpty, "an empty pattern matches nothing")
    check(SelectionPattern("file?.txt").matches("file1.txt") && !SelectionPattern("file?.txt").matches("file10.txt"), "? stands for one character")
}

// MARK: - Checksums

do {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-sum-\(UUID().uuidString).txt")
    try? Data("abc".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    check((try? Checksum.compute(.md5, of: file)) == "900150983cd24fb0d6963f7d28e17f72", "MD5 of abc")
    check((try? Checksum.compute(.sha1, of: file)) == "a9993e364706816aba3e25717850c26c9cd0d89d", "SHA-1 of abc")
    check((try? Checksum.compute(.sha256, of: file)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 of abc")
    check((try? Checksum.compute(.sha512, of: file))?.count == 128, "SHA-512 has 128 hex digits")
    check(Checksum.matches("  BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD  file.txt\n", digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"), "a pasted shasum line matches ignoring case")
    check(!Checksum.matches("", digest: "abc"), "an empty clipboard does not match")
    check((try? Checksum.compute(.md5, of: URL(fileURLWithPath: "/no/such/file"))) == nil, "a missing file throws")
}

// MARK: - Cloud files

do {
    check(CloudFiles.isInCloudFolder(URL(fileURLWithPath: "/Users/x/Library/Mobile Documents/com~apple~CloudDocs/a.txt"), home: "/Users/x"), "iCloud Drive is a cloud folder")
    check(CloudFiles.isInCloudFolder(URL(fileURLWithPath: "/Users/x/Library/CloudStorage/OneDrive-Personal/b.docx"), home: "/Users/x"), "OneDrive in CloudStorage is a cloud folder")
    check(!CloudFiles.isInCloudFolder(URL(fileURLWithPath: "/Users/x/Documents/c.txt"), home: "/Users/x"), "Documents is not a cloud folder")
    check(!CloudFiles.isCloudOnly(URL(fileURLWithPath: "/tmp")), "a local folder is not cloud-only")
}

// MARK: - Merging folders

do {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-merge-\(UUID().uuidString)")
    let fm = FileManager.default
    func write(_ path: String, _ text: String, age: TimeInterval = 0) {
        let url = root.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }
    func read(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    defer { try? fm.removeItem(at: root) }
    // Source "A" and target "dst/A" share a file four levels down.
    write("src/A/only-src.txt", "s")
    write("src/A/b/c/d/deep.txt", "new", age: 0)
    write("src/A/b/c/d/new-here.txt", "n")
    write("dst/A/only-dst.txt", "d")
    write("dst/A/b/c/d/deep.txt", "old", age: 3600)
    let source = root.appendingPathComponent("src/A"), dst = root.appendingPathComponent("dst")
    let conflicts = FileTransfer.mergeFileConflicts(source: source, target: dst.appendingPathComponent("A"))
    check(conflicts.map(\.lastPathComponent) == ["deep.txt"], "a merge finds the files that exist on both sides, at any depth")
    let plan = TransferPlanner().plan(sources: [source], to: dst, kind: .copy, policy: .merge, mergeFiles: .keepNewer)
    check(plan.conflicts == [source] && plan.mergedFolders.count == 4, "a merge goes into every shared folder")
    let outcome = await FileTransfer().transfer([source], to: dst, kind: .copy, policy: .merge, mergeFiles: .keepNewer)
    check(outcome.failures.isEmpty, "a merging copy succeeds")
    check(read("dst/A/only-dst.txt") == "d" && read("dst/A/only-src.txt") == "s", "a merge keeps what only one side has")
    check(read("dst/A/b/c/d/deep.txt") == "new" && read("dst/A/b/c/d/new-here.txt") == "n", "a merge keeps the newer file deep inside")
    write("src/A/b/c/d/deep.txt", "older", age: 7200)
    _ = await FileTransfer().transfer([source], to: dst, kind: .copy, policy: .merge, mergeFiles: .keepNewer)
    check(read("dst/A/b/c/d/deep.txt") == "new", "keep newer does not overwrite with an older file")
    _ = await FileTransfer().transfer([source], to: dst, kind: .copy, policy: .merge, mergeFiles: .keepBoth)
    check(read("dst/A/b/c/d/deep copy.txt") == "older", "a merge can keep both versions of a file")
    let moved = await FileTransfer().transfer([source], to: dst, kind: .move, policy: .merge, mergeFiles: .replace)
    check(moved.failures.isEmpty && !fm.fileExists(atPath: source.path), "a merging move leaves no empty source folders")
    check(read("dst/A/b/c/d/deep.txt") == "older", "a merging move can replace files")
}

// MARK: - Cancelling a move

do {
    TransferExecutor.trashesReplacedItems = true
    defer { TransferExecutor.trashesReplacedItems = false }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("gubu-cancel-\(UUID().uuidString)")
    let src = root.appendingPathComponent("src"), dst = root.appendingPathComponent("dst")
    try? fm.createDirectory(at: src, withIntermediateDirectories: true)
    try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func write(_ url: URL, _ text: String) { try? text.write(to: url, atomically: true, encoding: .utf8) }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0; let limit: Int
        init(limit: Int) { self.limit = limit }
        func tick() -> Bool { lock.lock(); defer { lock.unlock() }; n += 1; return n > limit }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
    // How many cancellation checks one file takes on the copy-and-delete path.
    let probeSource = root.appendingPathComponent("probe.txt")
    write(probeSource, "p")
    let probe = Counter(limit: .max)
    let probePlan = TransferPlanner().plan(sources: [probeSource], to: dst, kind: .move, policy: .replace)
    _ = TransferExecutor(moveStrategy: .copyAndDelete).execute(probePlan, kind: .move, isCancelled: { probe.tick() })
    let perFile = probe.count

    let a = src.appendingPathComponent("a.txt"), b = src.appendingPathComponent("b.txt"), c = src.appendingPathComponent("c.txt")
    write(a, "A"); write(b, "B"); write(c, "C")
    write(dst.appendingPathComponent("a.txt"), "old A")   // a replaces an existing file
    // Cancel right inside b: after a's checks and b's first loop check.
    let cancel = Counter(limit: perFile + 1)
    let plan = TransferPlanner().plan(sources: [a, b, c], to: dst, kind: .move, policy: .replace)
    let outcome = TransferExecutor(moveStrategy: .copyAndDelete).execute(plan, kind: .move, isCancelled: { cancel.tick() })
    check(outcome.cancelled && outcome.pairs.count == 1, "a move cancelled inside the second file reports one moved item")
    check(read(b) == "B" && !fm.fileExists(atPath: dst.appendingPathComponent("b.txt").path), "the file being moved when cancelled stays in its old place")
    let leftovers = ((try? fm.contentsOfDirectory(atPath: dst.path)) ?? []).filter { $0.contains("gubu") || $0.hasPrefix(".") }
    check(leftovers.isEmpty, "a cancelled move leaves no half-written file behind")
    check(outcome.replaced.count == 1 && fm.fileExists(atPath: outcome.replaced[0].trashed.path), "a replaced file goes to the Trash, not away for good")
    check(outcome.replaced.first?.trashed.lastPathComponent.hasPrefix("a") == true, "a replaced file keeps its real name in the Trash")

    let failures = FileTransfer.undoMove(outcome)
    check(failures.isEmpty, "undoing a cancelled move succeeds")
    check(read(a) == "A" && read(b) == "B" && read(c) == "C", "undo puts the moved items back")
    check(read(dst.appendingPathComponent("a.txt")) == "old A", "undo brings the replaced file back from the Trash")
}

// MARK: - Cancelling a copy

do {
    TransferExecutor.trashesReplacedItems = true
    defer { TransferExecutor.trashesReplacedItems = false }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("gubu-cancelcopy-\(UUID().uuidString)")
    let src = root.appendingPathComponent("src"), dst = root.appendingPathComponent("dst")
    try? fm.createDirectory(at: src, withIntermediateDirectories: true)
    try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func write(_ url: URL, _ text: String) { try? text.write(to: url, atomically: true, encoding: .utf8) }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    let a = src.appendingPathComponent("a.txt"), b = src.appendingPathComponent("b.txt")
    let folder = src.appendingPathComponent("folder")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    write(a, "A"); write(b, "B"); write(folder.appendingPathComponent("x.txt"), "X")
    write(dst.appendingPathComponent("a.txt"), "old A")
    let plan = TransferPlanner().plan(sources: [a, folder, b], to: dst, kind: .copy, policy: .replace)
    var outcome = TransferExecutor().execute(plan, kind: .copy)
    check(outcome.pairs.count == 3, "a full copy reports every copied item")
    outcome.cancelled = true
    let failures = FileTransfer.undoCopy(outcome, remove: { try fm.removeItem(at: $0) })
    check(failures.isEmpty, "taking back a cancelled copy succeeds")
    check(!fm.fileExists(atPath: dst.appendingPathComponent("b.txt").path)
          && !fm.fileExists(atPath: dst.appendingPathComponent("folder").path), "taking back a copy removes the copied files and folders")
    check(read(dst.appendingPathComponent("a.txt")) == "old A", "taking back a copy brings the replaced file back")
    check(read(a) == "A" && read(b) == "B" && read(folder.appendingPathComponent("x.txt")) == "X", "taking back a copy leaves the originals alone")
}

// MARK: - Cancelling inside a folder

do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("gubu-partial-\(UUID().uuidString)")
    let src = root.appendingPathComponent("src"), dst = root.appendingPathComponent("dst")
    let folder = src.appendingPathComponent("Photos")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    for name in ["1.txt", "2.txt", "3.txt"] {
        try? name.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0; let limit: Int
        init(limit: Int) { self.limit = limit }
        func tick() -> Bool { lock.lock(); defer { lock.unlock() }; n += 1; return n > limit }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
    let plan = TransferPlanner().plan(sources: [folder], to: dst, kind: .copy, policy: .replace)
    let probe = Counter(limit: .max)
    let probeOutcome = TransferExecutor().execute(plan, kind: .copy, isCancelled: { probe.tick() })
    try? fm.removeItem(at: dst.appendingPathComponent("Photos"))
    check(probeOutcome.partial == nil && probeOutcome.pairs.count == 1, "a finished folder copy has no unfinished part")

    // Cancel at the very last check: two files are done, the third was being written.
    let cancel = Counter(limit: probe.count - 3)
    let outcome = TransferExecutor().execute(plan, kind: .copy, isCancelled: { cancel.tick() })
    check(outcome.cancelled && outcome.pairs.isEmpty, "a folder copy cancelled inside reports no finished item")
    if let partial = outcome.partial {
        let inside = ((try? fm.contentsOfDirectory(atPath: partial.staged.path)) ?? []).sorted()
        check(partial.filesTotal == 3 && partial.filesCopied == inside.count && inside.count >= 1 && inside.count < 3,
              "the unfinished folder holds only the finished files")
        let texts = inside.compactMap { try? String(contentsOf: partial.staged.appendingPathComponent($0), encoding: .utf8) }
        check(texts == inside, "files kept from a cancelled folder are complete")
        check(!fm.fileExists(atPath: dst.appendingPathComponent("Photos").path), "an unfinished folder is not visible under its real name")
        let kept = try? FileTransfer.keepPartial(partial, named: "Photos (incomplete)")
        check(kept?.lastPathComponent == "Photos (incomplete)" && fm.fileExists(atPath: kept?.path ?? "/nonexistent"), "keeping an unfinished folder names it as incomplete")
    } else {
        check(false, "a folder copy cancelled inside keeps its finished files")
    }
    let again = TransferExecutor().execute(plan, kind: .copy, isCancelled: { Counter(limit: 0).tick() })
    check(again.partial == nil, "cancelling before any file is done leaves no unfinished folder")
    let leftovers = ((try? fm.contentsOfDirectory(atPath: dst.path)) ?? []).filter { $0.hasPrefix(".") }
    check(leftovers.isEmpty, "no hidden temporary folder stays behind")
}

// MARK: - Transfer speed

do {
    var meter = TransferSpeedMeter(window: 3)
    meter.add(bytes: 0, at: 100)
    check(meter.bytesPerSecond == nil, "speed is unknown with one reading")
    meter.add(bytes: 100_000_000, at: 101)
    meter.add(bytes: 200_000_000, at: 102)
    check(meter.bytesPerSecond == 100_000_000, "speed averages the readings")
    check(meter.secondsLeft(totalBytes: 500_000_000) == 3, "time left follows the speed")
    meter.add(bytes: 210_000_000, at: 110)
    check((meter.bytesPerSecond ?? 0) < 10_000_000, "old readings drop out of the average")
    let progress = TransferProgress(itemsCompleted: 2, itemCount: 10, bytesCompleted: 1_000_000_000, totalBytes: 4_000_000_000, currentName: "x", finished: false)
    let text = progress.detailText(bytesPerSecond: 200_000_000, secondsLeft: 15)
    check(text.contains("3 of 10 items") && text.contains("/s") && text.contains("15"), "the status line shows items, speed and time left")
}

// MARK: - Date Added column

do {
    let older = FileItem(url: URL(fileURLWithPath: "/a"), name: "a", isDirectory: false, added: Date(timeIntervalSince1970: 100))
    let newer = FileItem(url: URL(fileURLWithPath: "/b"), name: "b", isDirectory: false, added: Date(timeIntervalSince1970: 200))
    let sorted = FileItemOrdering.sorted([newer, older], by: SortDescriptor(key: .added, ascending: true))
    check(sorted.map(\.name) == ["a", "b"], "Date Added sorts oldest first")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-added-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: folder.appendingPathComponent("x.txt").path, contents: Data("x".utf8))
    let listed = try? await LocalFileProvider().list(folder, options: ListOptions())
    check(listed?.first?.added != nil, "local files carry their Date Added")
    try? FileManager.default.removeItem(at: folder)
}

// MARK: - Treemap

do {
    let bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
    let values: [Double] = [600, 300, 100, 0]
    let rects = TreemapLayout.rects(for: values, in: bounds)
    let area = { (r: CGRect) in Double(r.width * r.height) }
    check(abs(area(rects[0]) - 36_000) < 1 && abs(area(rects[1]) - 18_000) < 1 && abs(area(rects[2]) - 6_000) < 1,
          "treemap areas follow the sizes")
    check(rects[3] == .zero && rects.prefix(3).allSatisfy { bounds.insetBy(dx: -0.01, dy: -0.01).contains($0) },
          "treemap rectangles stay inside, an empty entry gets none")
    var overlaps = false
    for i in 0..<3 { for j in (i + 1)..<3 where rects[i].insetBy(dx: 0.01, dy: 0.01).intersects(rects[j].insetBy(dx: 0.01, dy: 0.01)) { overlaps = true } }
    check(!overlaps, "treemap rectangles do not overlap")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-treemap-\(UUID().uuidString)")
    let fm = FileManager.default
    try? fm.createDirectory(at: root.appendingPathComponent("big/inner"), withIntermediateDirectories: true)
    fm.createFile(atPath: root.appendingPathComponent("big/inner/a.bin").path, contents: Data(count: 400_000))
    fm.createFile(atPath: root.appendingPathComponent("big/b.bin").path, contents: Data(count: 100_000))
    fm.createFile(atPath: root.appendingPathComponent("small.txt").path, contents: Data(count: 10_000))
    try? fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("big"))
    let tree = SizeTree.scan(root)
    check(tree?.children.first?.name == "big" && tree?.children.count == 2, "treemap scan sorts largest first and skips symbolic links")
    check(tree?.fileCount == 3 && tree?.folderCount == 2, "treemap scan counts files and folders")
    let bigSize = tree?.children.first?.size ?? 0
    check(bigSize >= 500_000 && (tree?.size ?? 0) >= bigSize, "treemap folder sizes add up their contents")
    let cancelled = FolderSizer.CancelFlag()
    cancelled.cancel()
    check(SizeTree.scan(root, cancel: cancelled) == nil, "a cancelled treemap scan returns nothing")
    try? fm.removeItem(at: root)
}
runTreemapStyleTests()

// MARK: - Case-sensitive filter

do {
    let names = ["Report.pdf", "report-old.pdf", "Résumé.txt"]
    let items = names.map { FileItem(url: URL(fileURLWithPath: "/" + $0), name: $0, isDirectory: false) }
    check(FileItemOrdering.filtered(items, by: "report").count == 2, "the filter ignores case by default")
    check(FileItemOrdering.filtered(items, by: "Report", caseSensitive: true).map(\.name) == ["Report.pdf"], "Match Case keeps only exact upper and lower case")
    check(FileItemOrdering.filtered(items, by: "Resume", caseSensitive: true).count == 1, "Match Case still ignores accents")
}

// MARK: - Same name twice in one batch

// Two sources from different folders can share a name (search results, a
// Finder selection across folders). The second must never write over the
// first: neither on a move (rename(2) replaces silently) nor on a copy.
do {
    let fm = FileManager.default
    for kind in [TransferKind.move, .copy] {
        for strategy in [TransferExecutor.MoveStrategy.automatic, .copyAndDelete] {
            let root = try makeRoot()
            defer { try? fm.removeItem(at: root) }
            let a = root.appendingPathComponent("A", isDirectory: true)
            let b = root.appendingPathComponent("B", isDirectory: true)
            let dest = root.appendingPathComponent("Dest", isDirectory: true)
            for dir in [a, b, dest] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            let first = a.appendingPathComponent("report.txt")
            let second = b.appendingPathComponent("report.txt")
            try Data("first".utf8).write(to: first)
            try Data("second".utf8).write(to: second)

            let plan = TransferPlanner().plan(sources: [first, second], to: dest, kind: kind, policy: .replace)
            let outcome = TransferExecutor(moveStrategy: strategy).execute(plan, kind: kind)

            let label = "\(kind) (\(strategy))"
            let landed = (try? fm.contentsOfDirectory(atPath: dest.path))?.filter { !$0.hasPrefix(".") } ?? []
            var contents = Set(landed.compactMap { try? String(contentsOf: dest.appendingPathComponent($0), encoding: .utf8) })
            for source in [first, second] {
                if let text = try? String(contentsOf: source, encoding: .utf8) { contents.insert(text) }
            }
            check(contents == ["first", "second"], "\(label): two items with one name both survive, got \(contents.sorted())")
            check(outcome.transferred.count + outcome.failures.count == 2, "\(label): both items are accounted for")
            check(outcome.replaced.isEmpty, "\(label): nothing counts as replaced")
        }
    }

    // Keep Both with the same name twice: two different new names.
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }
    let a = root.appendingPathComponent("A", isDirectory: true)
    let b = root.appendingPathComponent("B", isDirectory: true)
    let dest = root.appendingPathComponent("Dest", isDirectory: true)
    for dir in [a, b, dest] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try Data("old".utf8).write(to: dest.appendingPathComponent("report.txt"))
    try Data("first".utf8).write(to: a.appendingPathComponent("report.txt"))
    try Data("second".utf8).write(to: b.appendingPathComponent("report.txt"))
    let plan = TransferPlanner().plan(
        sources: [a.appendingPathComponent("report.txt"), b.appendingPathComponent("report.txt")],
        to: dest, kind: .copy, policy: .keepBoth
    )
    check(Set(plan.entries.map(\.target.lastPathComponent)).count == 2, "Keep Both gives two same-named items two different names")
    _ = TransferExecutor().execute(plan, kind: .copy)
    let names = (try? fm.contentsOfDirectory(atPath: dest.path))?.filter { !$0.hasPrefix(".") } ?? []
    check(names.count == 3, "Keep Both keeps the old item and both new ones, got \(names.sorted())")

    // Keep Both on a move within one volume (the rename path).
    let extra = a.appendingPathComponent("report.txt")
    let moved = await FileTransfer().transfer([extra], to: dest, kind: .move, policy: .keepBoth)
    check(moved.failures.isEmpty && moved.transferred.count == 1, "Keep Both works for a move, failures: \(moved.failures.map(\.reason))")
    check(!fm.fileExists(atPath: extra.path), "Keep Both move takes the source away")
    check((try? String(contentsOf: dest.appendingPathComponent("report.txt"), encoding: .utf8)) == "old", "Keep Both move leaves the existing item alone")
} catch {
    failures += 1
    print("FAIL same name twice: \(error)")
}

// MARK: - Archive entries that point outside

do {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }
    let payload = root.appendingPathComponent("payload", isDirectory: true)
    try fm.createDirectory(at: payload, withIntermediateDirectories: true)
    try Data("ok".utf8).write(to: payload.appendingPathComponent("ok.txt"))
    try Data("bad".utf8).write(to: payload.appendingPathComponent("bad.txt"))
    let tar = root.appendingPathComponent("hostile.tar")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = ["-c", "-P", "-f", tar.path, "-s", ",^payload/bad.txt,payload/../../escape.txt,", "-C", root.path, "payload"]
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()

    let reader = try ArchiveReader(url: tar)
    let entries = try await reader.entries()
    check(entries.contains { $0.path == "payload/ok.txt" }, "the hostile archive still lists its normal file")
    check(!entries.contains { $0.path.contains("..") }, "archive entries that point outside are left out")
    let out = root.appendingPathComponent("out/inner/payload", isDirectory: true)
    try await reader.extract("payload", to: out)
    check(fm.fileExists(atPath: out.appendingPathComponent("ok.txt").path), "the normal file is unpacked")
    check(!fm.fileExists(atPath: root.appendingPathComponent("out/escape.txt").path), "nothing is written outside the target folder")
} catch {
    failures += 1
    print("FAIL hostile archive: \(error)")
}

// MARK: - Volumes with and without a Trash

check(LocalFileProvider.volumeHasTrash(for: URL(fileURLWithPath: NSHomeDirectory())), "the home volume has a Trash")
check(LocalFileProvider.volumeHasTrash(for: FileManager.default.temporaryDirectory), "the temporary folder's volume has a Trash")
check(FileProviderError.noTrash(URL(fileURLWithPath: "/x/a.txt")).errorDescription?.contains("a.txt") == true, "the no-Trash error names the item")

// MARK: - SSH host keys

do {
    let fm = FileManager.default
    let root = try makeRoot()
    defer { try? fm.removeItem(at: root) }

    // What ssh-keyscan prints, with a comment line and a broken line.
    let scan = """
    # github.com:22 SSH-2.0-babeld
    github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
    github.com not-a-key
    """
    let keys = SSHHostKeys.parse(scanOutput: scan)
    check(keys.count == 1, "a host key scan keeps only real key lines")
    check(keys.first?.type == "ED25519", "the key type is named as ssh names it")
    check(keys.first?.fingerprint == "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU", "the fingerprint is the one ssh shows")

    check(SSHHostKeys.knownHostsName(host: "example.com", port: 22) == "example.com", "port 22 is known by the plain host name")
    check(SSHHostKeys.knownHostsName(host: "example.com", port: 2222) == "[example.com]:2222", "other ports are known as [host]:port")

    // Trusting writes known_hosts so that ssh finds the server afterwards.
    let known = root.appendingPathComponent("ssh/known_hosts")
    check(!SSHHostKeys.isKnown(host: "github.com", port: 22, in: known), "a server is unknown before it is trusted")
    try SSHHostKeys.trust(keys, in: known)
    check(SSHHostKeys.isKnown(host: "github.com", port: 22, in: known), "a trusted server is known")
    check(!SSHHostKeys.isKnown(host: "other.example", port: 22, in: known), "trusting one server does not trust another")
    check(!SSHHostKeys.isKnown(host: "github.com", port: 2222, in: known), "another port of the same host is still unknown")
    let mode = (try fm.attributesOfItem(atPath: known.path)[.posixPermissions] as? NSNumber)?.intValue
    check(mode == 0o600, "a new known_hosts is readable by its owner only")

    // A second server is appended; the first stays, also without a final line break.
    try Data("old.example ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl".utf8).write(to: known)
    try SSHHostKeys.trust(SSHHostKeys.parse(scanOutput: "[new.example]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"), in: known)
    check(SSHHostKeys.isKnown(host: "old.example", port: 22, in: known), "trusting keeps the servers already known")
    check(SSHHostKeys.isKnown(host: "new.example", port: 2222, in: known), "a server on another port is found under [host]:port")
    check(!SSHHostKeys.isKnown(host: "-oProxyCommand=x", port: 22, in: known), "a host that looks like an option is never looked up")
} catch {
    failures += 1
    print("FAIL ssh host keys: \(error)")
}

// MARK: - Window placement across displays

do {
    // The built-in display on the left, a larger one to its right.
    let builtIn = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let external = CGRect(x: 1440, y: 0, width: 2560, height: 1416)
    let screens = [builtIn, external]
    check(WindowScreenFit.screenIndex(for: CGRect(x: 100, y: 100, width: 800, height: 600), among: screens) == 0, "a frame on the built-in display is found there")
    check(WindowScreenFit.screenIndex(for: CGRect(x: 1300, y: 100, width: 800, height: 600), among: screens) == 1, "a frame across two displays belongs to the one with the larger part")
    check(WindowScreenFit.screenIndex(for: CGRect(x: -5000, y: 0, width: 800, height: 600), among: screens) == nil, "a frame off all displays lies on none")

    let inside = CGRect(x: 200, y: 100, width: 960, height: 680)
    check(WindowScreenFit.frame(inside, from: builtIn, onto: builtIn) == inside, "a frame inside the target display is left alone")

    // Centered on the external display, it lands centered on the built-in one.
    let centered = CGRect(x: 1440 + 800, y: 368, width: 960, height: 680)
    let moved = WindowScreenFit.frame(centered, from: external, onto: builtIn)
    check(builtIn.contains(moved), "a frame on another display is moved onto the target")
    check(moved.size == centered.size, "a frame that fits keeps its size")
    check(moved.origin == CGPoint(x: 240, y: 98), "a centered frame stays centered on the target")

    // In the upper left corner there, it lands in the upper left corner here.
    let corner = CGRect(x: 1440, y: 1416 - 680, width: 960, height: 680)
    check(WindowScreenFit.frame(corner, from: external, onto: builtIn).origin == CGPoint(x: 0, y: 875 - 680), "the relative place on the display is kept")

    let big = CGRect(x: 1500, y: 50, width: 2000, height: 1200)
    let shrunk = WindowScreenFit.frame(big, from: external, onto: builtIn)
    check(shrunk.size == CGSize(width: 1440, height: 875), "a frame larger than the target is shrunk to its visible area")
    check(builtIn.contains(shrunk), "a shrunk frame lies wholly on the target")

    let lost = CGRect(x: -5000, y: 3000, width: 960, height: 680)
    check(WindowScreenFit.frame(lost, from: nil, onto: builtIn) == CGRect(x: 240, y: 98, width: 960, height: 680), "a frame off screen is centered on the target")

    let overhanging = CGRect(x: 1000, y: 100, width: 960, height: 680)
    check(WindowScreenFit.frame(overhanging, from: builtIn, onto: builtIn) == CGRect(x: 480, y: 100, width: 960, height: 680), "on the same display a frame only moves as far as needed")
}

// MARK: - File operations (copy, move, trash, rename, …)

await runListingTests()
await runArchiveInTemporaryFolderTest()
await runTransferBuildingBlockTests()
await runTransferQueueTests()
await runCopyMoveOperationTests()
await runItemOperationBuildingBlockTests()
await runItemOperationTests()
await runRemoteTransferTests()
runDropRuleTests()
await runTransferEdgeTests()

// The grid over real volumes mounts disk images and takes a minute; it runs
// when asked for (Scripts/volume-test.sh).
if CommandLine.arguments.contains("--volumes") {
    await runCrossVolumeTests()
}

// MARK: - Summary

print("")
print(failures == 0
    ? "PASS — \(checks) checks"
    : "FAILED — \(failures) of \(checks) checks")
if failures > 0 {
    exit(1)
}
