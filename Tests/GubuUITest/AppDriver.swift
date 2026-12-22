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

    init(binary: URL, verbose: Bool) throws {
        self.verbose = verbose
        process.executableURL = binary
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
