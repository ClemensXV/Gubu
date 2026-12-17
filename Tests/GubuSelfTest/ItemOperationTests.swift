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
