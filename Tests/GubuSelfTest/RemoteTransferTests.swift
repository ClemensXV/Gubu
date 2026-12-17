import Foundation
import GubuCore

/// Moves bytes between a local folder standing in for a server and the
/// disk; names in `failing` fail.
final class FakeRemoteTransfer: RemoteFileTransferring, @unchecked Sendable {
    var failing: Set<String> = []
    private(set) var uploads: [URL] = []
    func download(_ remote: URL, to local: URL) async throws {
        if failing.contains(remote.lastPathComponent) { throw FileProviderError.ioFailure(remote, underlying: "refused") }
        try FileManager.default.copyItem(at: remote, to: local)
    }
    func upload(_ local: URL, to remote: URL) async throws {
        if failing.contains(local.lastPathComponent) { throw FileProviderError.ioFailure(remote, underlying: "refused") }
        uploads.append(remote)
        try FileManager.default.copyItem(at: local, to: remote)
    }
}

@MainActor
final class NoticeCollector: OperationNoticing {
    private(set) var notices: [OperationNotice] = []
    func tell(_ notice: OperationNotice) { notices.append(notice) }
}

@MainActor
func runRemoteTransferTests() async {
    let fm = FileManager.default
    func write(_ url: URL, _ text: String) {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }
    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func names(_ folder: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    guard let root = try? makeRoot() else { check(false, "a scratch folder for server transfers"); return }
    defer { try? fm.removeItem(at: root) }

    // MARK: Upload

    do {
        let local = root.appendingPathComponent("local", isDirectory: true)
        let server = root.appendingPathComponent("server", isDirectory: true)
        write(local.appendingPathComponent("a.txt"), "new a")
        write(local.appendingPathComponent("Folder/inner/deep.txt"), "deep")
        write(local.appendingPathComponent("Folder/top.txt"), "top")
        write(local.appendingPathComponent("bad.txt"), "bad")
        write(server.appendingPathComponent("a.txt"), "server a")
        write(server.appendingPathComponent("a copy.txt"), "server a copy")
        write(server.appendingPathComponent("Folder/old.txt"), "old")
        let provider = FakeProvider(trashFolder: root.appendingPathComponent("unused-trash"))
        let transfer = FakeRemoteTransfer()
        transfer.failing = ["bad.txt"]
        let notices = NoticeCollector()
        let log = ActivityLog()
        let sources = ["a.txt", "Folder", "bad.txt"].map { local.appendingPathComponent($0) }
        let upload = RemoteUpload(sources: sources, to: server, provider: provider, transfer: transfer, questions: notices, activity: log)
        upload.begin()
        check(log.entries.first?.title.contains("3") == true && log.entries.first?.detail == server.absoluteString, "an upload shows in Activity with the server folder")
        await upload.run()
        check(read(server.appendingPathComponent("a.txt")) == "server a" && read(server.appendingPathComponent("a copy 2.txt")) == "new a",
              "an upload never replaces a server item; it takes the next free “copy” name")
        check(names(server.appendingPathComponent("Folder")) == ["old.txt"] && read(server.appendingPathComponent("Folder copy/inner/deep.txt")) == "deep" && read(server.appendingPathComponent("Folder copy/top.txt")) == "top",
              "an uploaded folder with a taken name goes in whole under a “copy” name, at every depth")
        if case .uploadFailed(let count, let name, _)? = notices.notices.first {
            check(count == 1 && name == "bad.txt", "a failed upload names the item")
        } else {
            check(false, "a failed upload tells the user")
        }
        check(log.entries.first?.status == .failed && log.entries.first?.message?.hasPrefix("bad.txt: ") == true, "a partly failed upload ends as failed in Activity")
    }

    // MARK: Download

    do {
        let server = root.appendingPathComponent("server2", isDirectory: true)
        let local = root.appendingPathComponent("local2", isDirectory: true)
        write(server.appendingPathComponent("a.txt"), "server a")
        write(server.appendingPathComponent("Folder/inner/deep.txt"), "deep")
        write(server.appendingPathComponent("Folder/.hidden"), "hidden")
        write(server.appendingPathComponent("bad.txt"), "bad")
        write(local.appendingPathComponent("a.txt"), "local a")
        let provider = FakeProvider(trashFolder: root.appendingPathComponent("unused-trash2"))
        let transfer = FakeRemoteTransfer()
        transfer.failing = ["bad.txt"]
        let notices = NoticeCollector()
        let log = ActivityLog()
        let listed = (try? await provider.list(server, options: ListOptions(showHidden: true))) ?? []
        let items = ["a.txt", "Folder", "bad.txt"].compactMap { name in listed.first { $0.name == name } }
        let download = RemoteDownload(items: items, to: local, provider: provider, transfer: transfer, questions: notices, activity: log)
        var records: [FileOperationRecord] = []
        download.onRecord = { records.append($0) }
        download.begin()
        await download.run()
        check(read(local.appendingPathComponent("a.txt")) == "local a" && read(local.appendingPathComponent("a copy.txt")) == "server a",
              "a download never replaces a local item; it takes a “copy” name")
        check(read(local.appendingPathComponent("Folder/inner/deep.txt")) == "deep" && read(local.appendingPathComponent("Folder/.hidden")) == "hidden",
              "a downloaded folder comes with everything inside, hidden items too")
        check(records.first?.kind == .copy && records.first?.pairs.map(\.target.lastPathComponent) == ["a copy.txt", "Folder"], "downloaded items can be undone; failed ones are not in the record")
        if case .downloadFailed(let count, let name, _)? = notices.notices.first {
            check(count == 1 && name == "bad.txt", "a failed download names the item")
        } else {
            check(false, "a failed download tells the user")
        }
        check(log.entries.first?.status == .failed && log.entries.first?.detail == local.path, "a partly failed download ends as failed in Activity")
    }
}
