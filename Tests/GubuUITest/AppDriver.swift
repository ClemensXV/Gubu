import Foundation

/// Starts the app in its test mode and drives it through the test bridge:
/// commands go out as distributed notifications, answers come back as lines
/// on the app's standard error. Nothing here needs the Accessibility or
/// Automation permissions, and the app neither takes focus nor moves the
/// pointer.
final class AppDriver: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var lines: [String] = []
    private var partial = Data()
    private var reportCounter = 0
    let verbose: Bool

    // MARK: Confinement

    struct ConfinementFailed: Error, CustomStringConvertible {
        var description: String { "The test app could write outside the test folders, so it was not started." }
    }

    private static let sandbox = URL(fileURLWithPath: "/usr/bin/sandbox-exec")

    /// macOS lets the test app, and every program it starts, write only to
    /// temporary folders and to its own settings, and make no alert sound. A key pressed in the wrong
    /// folder once made it copy /Applications: whatever a test does by
    /// mistake, the files of the person using the Mac stay as they are.
    private static let confinement: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let own = [
            "Application Support/dev.gubu.uitest", "Caches/dev.gubu.uitest", "HTTPStorages/dev.gubu.uitest",
            "Saved Application State/dev.gubu.uitest.savedState", "WebKit/dev.gubu.uitest"
        ].map { "(subpath \"\(home)/Library/\($0)\")" }.joined(separator: " ")
        return """
        (version 1)
        (allow default)
        (deny file-write*)
        (deny mach-lookup (global-name "com.apple.audio.SystemSoundServer-OSX"))
        (allow file-write* (subpath "/private/var/folders") (subpath "/private/tmp") (subpath "/dev") \(own))
        """
    }()

    /// Tries it out before the app starts: a program confined like this must
    /// fail to make a file in the home folder and manage to in a temporary one.
    private static func confinementHolds() -> Bool {
        func canWrite(in folder: URL) -> Bool {
            let file = folder.appendingPathComponent(".gubu-uitest-\(UUID().uuidString)")
            let touch = Process()
            touch.executableURL = sandbox
            touch.arguments = ["-p", confinement, "/usr/bin/touch", file.path]
            touch.standardError = FileHandle.nullDevice
            guard (try? touch.run()) != nil else { return false }
            touch.waitUntilExit()
            let written = FileManager.default.fileExists(atPath: file.path)
            if written { try? FileManager.default.removeItem(at: file) }
            return written
        }
        return canWrite(in: FileManager.default.temporaryDirectory)
            && !canWrite(in: FileManager.default.homeDirectoryForCurrentUser)
            && !canWrite(in: URL(fileURLWithPath: "/Applications"))
    }

    init(binary: URL, verbose: Bool) throws {
        self.verbose = verbose
        guard Self.confinementHolds() else { throw ConfinementFailed() }
        // sandbox-exec becomes the app: same process, same output.
        process.executableURL = Self.sandbox
        process.arguments = ["-p", Self.confinement, binary.path]
        var environment = ProcessInfo.processInfo.environment
        environment["GUBU_TESTING"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.lock.lock()
            self.partial.append(data)
            while let newline = self.partial.firstIndex(of: 0x0A) {
                let line = String(decoding: self.partial[self.partial.startIndex..<newline], as: UTF8.self)
                self.partial.removeSubrange(self.partial.startIndex...newline)
                self.lines.append(line)
                if self.verbose { print("    app: \(line.prefix(300))") }
            }
            self.lock.unlock()
        }
        try process.run()
    }

    var isRunning: Bool { process.isRunning }

    /// How many lines the app has written so far; pass it to `waitForLine`
    /// to look only at what comes after a command.
    var mark: Int {
        lock.lock()
        defer { lock.unlock() }
        return lines.count
    }

    func send(_ command: String, _ arguments: [String: Any] = [:]) {
        var info = arguments
        info["command"] = command
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("dev.gubu.test"), object: nil, userInfo: info, deliverImmediately: true
        )
    }

    /// The first line after `mark` that `matches`, or nil after `timeout`.
    func waitForLine(after mark: Int, timeout: TimeInterval = 10, _ matches: (String) -> Bool) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        var next = mark
        while true {
            lock.lock()
            let snapshot = lines
            lock.unlock()
            while next < snapshot.count {
                if matches(snapshot[next]) { return snapshot[next] }
                next += 1
            }
            if Date() > deadline || !process.isRunning { return nil }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    /// What both panes show right now.
    func report(timeout: TimeInterval = 10) -> Report? {
        reportCounter += 1
        let id = "r\(reportCounter)"
        let start = mark
        send("report", ["id": id])
        guard let line = waitForLine(after: start, timeout: timeout, { $0.hasPrefix("[report] ") && $0.contains("\"id\":\"\(id)\"") }),
              let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst("[report] ".count).utf8)) as? [String: Any] else {
            return nil
        }
        return Report(object)
    }

    /// Asks again until `condition` holds; nil when it never does.
    func waitForReport(timeout: TimeInterval = 10, _ condition: (Report) -> Bool) -> Report? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, process.isRunning {
            if let report = report(timeout: 2), condition(report) { return report }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }

    /// Shows `directory` in the active pane and waits until it is listed.
    @discardableResult
    func navigate(to directory: URL, timeout: TimeInterval = 20) -> Report? {
        send("navigate", ["path": directory.path])
        let wanted = directory.resolvingSymlinksInPath().path
        return waitForReport(timeout: timeout) {
            !$0.active.loading && URL(fileURLWithPath: $0.active.directory).resolvingSymlinksInPath().path == wanted
        }
    }

    func quit() {
        guard process.isRunning else { return }
        send("quit")
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate() }
    }
}

struct PaneReport {
    var directory: String
    var loading: Bool
    var count: Int
    var total: Int
    var first: [String]
    var last: [String]
    var selected: [String]
    /// The file under the cursor.
    var cursor: String
    var sort: String
    var ascending: Bool
    var filter: String

    init(_ object: [String: Any]) {
        directory = object["directory"] as? String ?? ""
        loading = object["loading"] as? Bool ?? false
        count = object["count"] as? Int ?? -1
        total = object["total"] as? Int ?? -1
        first = object["first"] as? [String] ?? []
        last = object["last"] as? [String] ?? []
        selected = object["selected"] as? [String] ?? []
        cursor = object["cursor"] as? String ?? ""
        sort = object["sort"] as? String ?? ""
        ascending = object["ascending"] as? Bool ?? true
        filter = object["filter"] as? String ?? ""
    }
}

struct Report {
    var active: PaneReport
    var other: PaneReport
    var tabs: Int
    /// Every tab of the active side, results tabs too (`tabs` counts only
    /// the ones saved with the window).
    var openTabs: Int
    /// Every tab of the side without the cursor.
    var otherOpenTabs: Int

    init(_ object: [String: Any]) {
        active = PaneReport(object["active"] as? [String: Any] ?? [:])
        other = PaneReport(object["other"] as? [String: Any] ?? [:])
        tabs = object["tabs"] as? Int ?? -1
        openTabs = object["openTabs"] as? Int ?? -1
        otherOpenTabs = object["otherOpenTabs"] as? Int ?? -1
    }
}
