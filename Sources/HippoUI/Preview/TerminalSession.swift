import AppKit
import SwiftTerm

/// One terminal in a side's bottom area: the user's login shell in a
/// SwiftTerm view, started in a folder. It can move between the two sides.
@MainActor
public final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    public let view: LocalProcessTerminalView
    /// The folder the shell started in, then the one it reports (if it does).
    public private(set) var directory: URL
    /// What the shell calls itself, or else the folder name.
    public private(set) var title: String
    /// The shell ended (exit, Ctrl-D): the tab closes.
    public var onExit: ((TerminalSession) -> Void)?
    /// The title changed.
    public var onTitleChange: ((TerminalSession) -> Void)?

    public init(directory: URL) {
        self.directory = directory
        self.title = Self.folderTitle(directory)
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        super.init()
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        view.caretColor = .hippoAccent
        start()
    }

    private func start() {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        var environment = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        // Keep the user's own PATH, language and home, as Terminal does.
        let inherited = ProcessInfo.processInfo.environment
        for key in ["PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "SSH_AUTH_SOCK", "TMPDIR"] {
            if let value = inherited[key] { environment.append("\(key)=\(value)") }
        }
        environment.append("TERM_PROGRAM=Hippo")
        // A leading "-" in the name makes it a login shell, as in Terminal.
        let name = "-" + (shell as NSString).lastPathComponent
        view.startProcess(
            executable: shell,
            args: [],
            environment: environment,
            execName: name,
            currentDirectory: directory.path
        )
    }

    /// Types a `cd` to the folder into the shell.
    public func changeDirectory(to url: URL) {
        let quoted = "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        view.send(txt: "cd \(quoted)\r")
    }

    /// Ends the shell when its tab is closed.
    public func terminate() {
        onExit = nil
        view.terminate()
    }

    /// The view has the keyboard, or a view inside it does.
    public static func ownsFocus(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let current = view {
            if current is TerminalView { return true }
            view = current.superview
        }
        return false
    }

    private static func folderTitle(_ url: URL) -> String {
        let name = url.lastPathComponent
        return name.isEmpty ? "/" : name
    }

    // MARK: - LocalProcessTerminalViewDelegate

    nonisolated public func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    nonisolated public func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        MainActor.assumeIsolated {
            let trimmed = title.trimmingCharacters(in: .whitespaces)
            self.title = trimmed.isEmpty ? Self.folderTitle(directory) : trimmed
            onTitleChange?(self)
        }
    }

    nonisolated public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        MainActor.assumeIsolated {
            // Shells report "file://host/path".
            guard let directory, let url = URL(string: directory), url.isFileURL else { return }
            self.directory = url
        }
    }

    nonisolated public func processTerminated(source: TerminalView, exitCode: Int32?) {
        MainActor.assumeIsolated {
            onExit?(self)
        }
    }
}
