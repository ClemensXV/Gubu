import Foundation

/// A folder of `count` small files, made once and kept in the temporary
/// folder (the same one Scripts/benchmark.sh uses).
func largeFolder(count: Int) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-bench-\(count)", isDirectory: true)
    let marker = root.appendingPathComponent(".complete")
    if !FileManager.default.fileExists(atPath: marker.path) {
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        print("  creating \(count) files …")
        for index in 0..<count {
            FileManager.default.createFile(atPath: root.appendingPathComponent("file-\(index).txt").path, contents: Data("x".utf8))
        }
        FileManager.default.createFile(atPath: marker.path, contents: Data())
    }
    return root
}

/// Milliseconds from a `[timing]` line: `built` is the list ready in the
/// window's data, `shown` the window drawn.
private func timing(_ line: String) -> (built: Double, shown: Double)? {
    func value(_ key: String) -> Double? {
        guard let range = line.range(of: key + "=") else { return nil }
        return Double(line[range.upperBound...].prefix { $0.isNumber || $0 == "." })
    }
    guard let built = value("built"), let shown = value("shown") else { return nil }
    return (built, shown)
}

/// The spec's promise (docs/spec/mvp.md): a 100 000-file folder opens in
/// under a second. Measured in the running app, from asking for the folder
/// until the window has drawn its sorted list.
@MainActor
func runPerformanceTests(_ driver: AppDriver) {
    print("Performance")
    let count = 100_000
    guard let folder = try? largeFolder(count: count) else {
        check(false, "the large test folder could be made")
        return
    }
    let small = FileManager.default.temporaryDirectory.appendingPathComponent("gubu-uitest-small-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: small, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: small) }
    FileManager.default.createFile(atPath: small.appendingPathComponent("one.txt").path, contents: Data())

    let resolved = folder.resolvingSymlinksInPath().path
    var shown: [Double] = []
    var built: [Double] = []
    for round in 0..<6 {
        driver.navigate(to: small)
        let mark = driver.mark
        driver.send("navigate", ["path": folder.path])
        guard let line = driver.waitForLine(after: mark, timeout: 60, { $0.hasPrefix("[timing] ") && $0.contains("items=\(count) ") && $0.hasSuffix(resolved) || $0.hasPrefix("[timing] ") && $0.contains("items=\(count) ") && $0.hasSuffix(folder.path) }),
              let time = timing(line) else {
            check(false, "round \(round): the large folder was listed")
            return
        }
        print(String(format: "  round %d: list ready after %.0f ms, drawn after %.0f ms", round, time.built, time.shown))
        // The first round reads the folder from disk; the promise is for the rest.
        if round > 0 {
            shown.append(time.shown)
            built.append(time.built)
        }
    }
    let report = driver.report()
    check(report?.active.count == count, "all \(count) files are listed (\(report?.active.count ?? -1))")
    check(report?.active.first.first == "file-0.txt" && report?.active.first.dropFirst().first == "file-1.txt",
          "the list is in the Finder's order (\(report?.active.first.prefix(3) ?? []))")
    check(report?.active.last.last == "file-\(count - 1).txt", "the last file comes last")

    let median = shown.sorted()[shown.count / 2]
    let worst = shown.max() ?? 0
    print(String(format: "  %d files: median %.0f ms, slowest %.0f ms until drawn", count, median, worst))
    check(median < 1000, String(format: "%d files open in under a second (median %.0f ms)", count, median))

    // Sorting and filtering the open folder.
    for (key, label) in [("size", "by size"), ("name", "by name")] {
        let mark = driver.mark
        let start = Date()
        driver.send("sort", ["key": key, "ascending": "true"])
        let sorted = driver.waitForReport(timeout: 30) { $0.active.sort == key }
        _ = mark
        let elapsed = Date().timeIntervalSince(start) * 1000
        print(String(format: "  sorting %@: %.0f ms", label, elapsed))
        check(sorted != nil && elapsed < 1000, String(format: "sorting %d files %@ takes under a second (%.0f ms)", count, label, elapsed))
    }
    let start = Date()
    driver.send("filter", ["query": "9999"])
    let filtered = driver.waitForReport(timeout: 30) { $0.active.filter == "9999" }
    let elapsed = Date().timeIntervalSince(start) * 1000
    print(String(format: "  filtering: %.0f ms", elapsed))
    // file-9999, file-19999 … file-99999, and file-99990 … file-99999.
    check(filtered?.active.count == 19, "filtering for 9999 leaves 19 files (\(filtered?.active.count ?? -1))")
    check(elapsed < 1000, String(format: "filtering %d files takes under a second (%.0f ms)", count, elapsed))
    driver.send("filter", ["query": ""])
    _ = driver.waitForReport(timeout: 30) { $0.active.filter.isEmpty }
}
