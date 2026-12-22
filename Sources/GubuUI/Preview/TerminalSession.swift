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
        view = DroppableTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        super.init()
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        view.caretColor = .gubuAccent
        // ⌥ types what the keyboard layout has there, as in Terminal: on a
        // German one [ ] | { } and @ need it. With ⌫ and the like it stays
        // the Meta key (⌥⌫ deletes a word).
        view.optionAsMetaKey = false
        view.optionAsMetaKeyForFunctionalKeys = true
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
        environment.append("TERM_PROGRAM=Gubu")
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

    /// Test runs: types text into the shell.
    public func testType(_ text: String) { view.send(txt: text) }

    /// Types a `cd` to the folder into the shell.
    public func changeDirectory(to url: URL) {
        view.send(txt: "cd \(Self.shellQuoted(url.path))\r")
    }

    /// A path in single quotes, safe to type into the shell.
    nonisolated static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Ends the shell when its tab is closed.
    public func terminate() {
        onExit = nil
        view.terminate()
    }

    /// The view has the keyboard, or a view inside it does.
    public static func ownsFocus(_ responder: NSResponder?) -> Bool {
        focusedTerminal(responder) != nil
    }

    /// The terminal that has the keyboard, if any.
    private static func focusedTerminal(_ responder: NSResponder?) -> TerminalView? {
        var view = responder as? NSView
        while let current = view {
            if let terminal = current as? TerminalView { return terminal }
            view = current.superview
        }
        return nil
    }

    /// Copies the terminal's selected text, as ⌘C does in Terminal.
    /// False when no terminal has the keyboard.
    @discardableResult
    public static func copy(from responder: NSResponder?, sender: Any?) -> Bool {
        guard let terminal = focusedTerminal(responder) else { return false }
        terminal.copy(sender as Any)
        return true
    }

    /// Types the clipboard's text into the terminal, as ⌘V does in Terminal.
    /// False when no terminal has the keyboard.
    @discardableResult
    public static func paste(into responder: NSResponder?, sender: Any?) -> Bool {
        guard let terminal = focusedTerminal(responder) else { return false }
        terminal.paste(sender as Any)
        return true
    }

    /// The pasteboard holds text the terminal can paste.
    public static var canPaste: Bool {
        NSPasteboard.general.string(forType: .string) != nil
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


/// Files and folders dropped on a terminal are typed in as quoted paths,
/// separated by spaces, as in Terminal.
final class DroppableTerminalView: LocalProcessTerminalView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(sender)
        guard !urls.isEmpty else { return false }
        let text = urls.map { TerminalSession.shellQuoted($0.path) }.joined(separator: " ") + " "
        send(txt: text)
        window?.makeFirstResponder(self)
        return true
    }
}
