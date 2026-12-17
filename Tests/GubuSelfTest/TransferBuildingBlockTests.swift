import Foundation
import GubuCore

// The pieces copy and move are put together from. The flow around them
// (questions, queue, cancel, undo record) relies on exactly this behaviour.

@MainActor
func runTransferBuildingBlockTests() async {
    let fm = FileManager.default
    do {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        for dir in [src, dst] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        func write(_ url: URL, _ text: String) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

        // Conflicts: only names that exist in the destination, in the
        // order the sources came.
        let a = src.appendingPathComponent("a.txt"), b = src.appendingPathComponent("b.txt")
        let c = src.appendingPathComponent("c.txt"), folder = src.appendingPathComponent("F", isDirectory: true)
        try write(a, "A"); try write(b, "B"); try write(c, "C"); try write(folder.appendingPathComponent("x.txt"), "X")
        try write(dst.appendingPathComponent("c.txt"), "old C")
        try write(dst.appendingPathComponent("a.txt"), "old A")
        try fm.createDirectory(at: dst.appendingPathComponent("F"), withIntermediateDirectories: true)
        check(FileTransfer.conflicts(for: [a, b, c, folder], in: dst) == [a, c, folder], "conflicts are the existing names, in source order")
        check(FileTransfer.conflicts(for: [b], in: dst).isEmpty, "a free name is no conflict")

        // Merge is offered for two folders only.
        check(FileTransfer.canMerge(folder, into: dst), "a folder onto a folder can be merged")
        check(!FileTransfer.canMerge(a, into: dst), "a file onto a file cannot be merged")
        try fm.createDirectory(at: dst.appendingPathComponent("b.txt"), withIntermediateDirectories: true)
        check(!FileTransfer.canMerge(b, into: dst), "a file onto a folder cannot be merged")
        try fm.removeItem(at: dst.appendingPathComponent("b.txt"))
        let fileNamedLikeFolder = src.appendingPathComponent("G")
        try write(fileNamedLikeFolder, "g")
        try fm.createDirectory(at: dst.appendingPathComponent("G"), withIntermediateDirectories: true)
        check(!FileTransfer.canMerge(fileNamedLikeFolder, into: dst), "a file onto a same-named folder cannot be merged")
        check(!FileTransfer.canMerge(src.appendingPathComponent("missing"), into: dst), "nothing to merge when the source is gone")

        // A file in both folders of a merge counts once, .DS_Store never.
        try write(folder.appendingPathComponent(".DS_Store"), "s")
        try write(dst.appendingPathComponent("F/.DS_Store"), "d")
        try write(dst.appendingPathComponent("F/x.txt"), "old X")
        check(FileTransfer.mergeFileConflicts(source: folder, target: dst.appendingPathComponent("F")).map(\.lastPathComponent) == ["x.txt"],
              "a merge never asks about .DS_Store")

        // Copying an item into its own folder with Keep Both: a "copy" next to it.
        let inPlace = await FileTransfer().transfer([a], to: src, kind: .copy, policy: .replace, policies: [a: .keepBoth])
        check(inPlace.transferred.map(\.lastPathComponent) == ["a copy.txt"] && read(a) == "A", "a copy into its own folder becomes “a copy”")

        // An item nobody was asked about follows the batch policy, which the
        // panes set to Replace. That is why a transfer must ask again about
        // names that appeared while it waited.
        let unasked = await FileTransfer().transfer([c], to: dst, kind: .copy, policy: .replace, policies: [:])
        check(unasked.transferred.count == 1 && read(dst.appendingPathComponent("c.txt")) == "C", "an unasked conflict is replaced under the batch policy")
        // Per-item answers win over the batch policy.
        let mixed = await FileTransfer().transfer([a, b], to: dst, kind: .copy, policy: .replace, policies: [a: .skip])
        check(mixed.skipped == [a] && read(dst.appendingPathComponent("a.txt")) == "old A" && read(dst.appendingPathComponent("b.txt")) == "B",
              "a per-item Skip keeps the existing item while the rest is copied")
    } catch {
        failures += 1
        print("FAIL transfer building blocks: \(error)")
    }
}
