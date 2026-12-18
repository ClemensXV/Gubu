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
        let terminalView = DroppableTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view = terminalView
        super.init()
        terminalView.session = self
        Self.installCommandMonitor()
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        view.caretColor = .gubuAccent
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
        announceEnd()
    }

    // MARK: - Commands (Safety Net)

    /// Called when Return is about to reach the shell or the program running
    /// in any Gubu terminal, with the line typed (as well as it is known).
    /// The keys stay held until the last argument is called, then they go
    /// on in order. Not called for text Gubu types itself (`cd`).
    public static var beforeCommand: ((TerminalSession, String, @escaping @MainActor @Sendable () -> Void) -> Void)?

    /// Posted once when a terminal session ends (closed or exited); the
    /// object is the session.
    public static let didEndNotification = Notification.Name("GubuTerminalSessionDidEnd")

    private var hasEnded = false

    private func announceEnd() {
        guard !hasEnded else { return }
        hasEnded = true
        NotificationCenter.default.post(name: Self.didEndNotification, object: self)
    }

    nonisolated(unsafe) private static var commandMonitor: Any?

    /// One key monitor for all terminals: Return in a terminal with the
    /// keyboard is held while `beforeCommand` works, and so are the keys
    /// typed after it.
    private static func installCommandMonitor() {
        guard commandMonitor == nil else { return }
        commandMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Monitors run on the main thread.
            nonisolated(unsafe) let event = event
            let isHeld = MainActor.assumeIsolated { () -> Bool in
                guard let terminal = focusedTerminal(event.window?.firstResponder) as? DroppableTerminalView,
                      terminal.session != nil else { return false }
                return terminal.handleKeyDown(event)
            }
            return isHeld ? nil : event
        }
    }

    /// The text of the line the cursor is on, without the prompt, for when
    /// the typed keys do not tell the command (history, a full-screen
    /// program redrawing its input box).
    func lineAtCursor() -> String {
        guard let snapshot = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: -1)),
              let row = snapshot.rows.first(where: { $0.absoluteRow == snapshot.cursorRow }) else { return "" }
        return Self.commandText(fromLine: row.text)
    }

    /// A screen line without its prompt and box borders.
    nonisolated static func commandText(fromLine line: String) -> String {
        let borders = CharacterSet(charactersIn: "│┃|╭╮╰╯─ \t")
        var text = line.trimmingCharacters(in: borders)
        // A prompt ends in one of these, followed by a space ("~/Photos % ").
        if let range = text.range(of: "[%$#>❯›➜] ", options: .regularExpression),
           text.distance(from: text.startIndex, to: range.lowerBound) < 80 {
            text = String(text[range.upperBound...])
        }
        return text.trimmingCharacters(in: borders)
    }

    /// The view has the keyboard, or a view inside it does.
    public static func ownsFocus(_ responder: NSResponder?) -> Bool {
        focusedTerminal(responder) != nil
    }

    /// The terminal that has the keyboard, if any.
    fileprivate static func focusedTerminal(_ responder: NSResponder?) -> TerminalView? {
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

    #if DEBUG
    /// Test runs: types `command` and presses Return, through the same path
    /// as the keyboard (Safety Net holds the Return).
    public func testRun(_ command: String) {
        (view as? DroppableTerminalView)?.testRun(command)
    }
    #endif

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
            announceEnd()
        }
    }
}


/// Files and folders dropped on a terminal are typed in as quoted paths,
/// separated by spaces, as in Terminal.
final class DroppableTerminalView: LocalProcessTerminalView {
    weak var session: TerminalSession?

    /// What was typed since the last Return, and whether only plain
    /// characters and Delete were used (arrows, history, completion make it
    /// unreliable; the screen line is used then).
    private var typed = ""
    private var typedIsExact = true

    /// Input held while `TerminalSession.beforeCommand` works; nil while
    /// nothing is held.
    private enum HeldInput {
        case key(NSEvent)
        case paste(Any)
    }
    private var held: [HeldInput]?
    /// Counts holds, so a late release of an earlier one does nothing.
    private var holdNumber = 0

    /// A key in this terminal. True when it is held back (Return, or any key
    /// after a held Return); it is sent on later, in order.
    func handleKeyDown(_ event: NSEvent) -> Bool {
        // ⌘ keys are menu commands (⌘V, ⌘Z …), not typing.
        if event.modifierFlags.contains(.command) { return false }
        if held != nil {
            held?.append(.key(event))
            return true
        }
        if isCommandReturn(event) {
            hold(.key(event))
            return true
        }
        noteTyped(event)
        return false
    }

    /// Return or Enter, without Shift or Option (a new line inside a
    /// program's input box, not a command), and not ending a composition.
    private func isCommandReturn(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76 else { return false }
        if !event.modifierFlags.intersection([.shift, .option, .control]).isEmpty { return false }
        return !hasMarkedText()
    }

    private func noteTyped(_ event: NSEvent) {
        let flags = event.modifierFlags
        if flags.contains(.control) {
            // ⌃C and ⌃U throw the line away; other control keys edit it.
            if let key = event.charactersIgnoringModifiers?.lowercased(), key == "c" || key == "u" {
                typed = ""
                typedIsExact = true
            } else {
                typedIsExact = false
            }
            return
        }
        switch event.keyCode {
        case 51: // Delete
            if !typed.isEmpty { typed.removeLast() }
        case 48, 53, 117, 115, 119, 116, 121, 123, 124, 125, 126: // Tab, Esc, ⌦, Home, End, Page keys, arrows
            typedIsExact = false
        default:
            guard let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
                typedIsExact = false
                return
            }
            typed += characters
        }
    }

    private func hold(_ first: HeldInput) {
        guard let session, let hook = TerminalSession.beforeCommand else {
            deliver(first)
            return
        }
        let command = typedIsExact && !typed.trimmingCharacters(in: .whitespaces).isEmpty
            ? typed.trimmingCharacters(in: .whitespaces)
            : session.lineAtCursor()
        typed = ""
        typedIsExact = true
        held = [first]
        holdNumber += 1
        let number = holdNumber
        hook(session, command) { [weak self] in
            guard let self, self.holdNumber == number, self.held != nil else { return }
            self.release()
        }
    }

    /// Sends the held Return and what came after it, until the next Return,
    /// which is held again.
    private func release() {
        guard var queue = held, !queue.isEmpty else {
            held = nil
            return
        }
        held = nil
        deliver(queue.removeFirst())
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if case .key(let event) = next, isCommandReturn(event) {
                hold(next)
                held?.append(contentsOf: queue)
                return
            }
            if case .key(let event) = next { noteTyped(event) }
            deliver(next)
        }
    }

    private func deliver(_ input: HeldInput) {
        switch input {
        case .key(let event): keyDown(with: event)
        case .paste(let sender): super.paste(sender)
        }
    }

    #if DEBUG
    func testRun(_ command: String) {
        send(txt: command)
        typed = command
        typedIsExact = true
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        ) else { return }
        if !handleKeyDown(event) { keyDown(with: event) }
    }
    #endif

    /// Pasted text with a line break runs a command, just like Return.
    override func paste(_ sender: Any) {
        if held != nil {
            held?.append(.paste(sender))
            return
        }
        if let text = NSPasteboard.general.string(forType: .string), text.contains(where: \.isNewline) {
            typed = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            typedIsExact = true
            hold(.paste(sender))
            return
        }
        typedIsExact = false
        super.paste(sender)
    }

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
