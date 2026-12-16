import Foundation

/// A terminal app Hippo knows how to hand a folder or a command to.
public struct TerminalApp: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case terminal, iTerm, ghostty, warp, kitty, wezTerm, alacritty
    }

    public let bundleID: String
    public let name: String
    public let kind: Kind

    /// Whether Hippo can start a command in it. Warp takes no command from
    /// outside, so scripts for it run in Apple's Terminal.
    public var canRunCommands: Bool { kind != .warp }

    /// Whether new tabs can be asked for (iTerm's scripting).
    public var supportsTabs: Bool { kind == .iTerm }
}

public enum TerminalSupport {
    public static let appleTerminal = TerminalApp(bundleID: "com.apple.Terminal", name: "Terminal", kind: .terminal)

    /// Terminals in the order the Settings list shows them.
    public static let known: [TerminalApp] = [
        appleTerminal,
        TerminalApp(bundleID: "com.googlecode.iterm2", name: "iTerm", kind: .iTerm),
        TerminalApp(bundleID: "com.mitchellh.ghostty", name: "Ghostty", kind: .ghostty),
        TerminalApp(bundleID: "dev.warp.Warp-Stable", name: "Warp", kind: .warp),
        TerminalApp(bundleID: "net.kovidgoyal.kitty", name: "kitty", kind: .kitty),
        TerminalApp(bundleID: "com.github.wez.wezterm", name: "WezTerm", kind: .wezTerm),
        TerminalApp(bundleID: "org.alacritty", name: "Alacritty", kind: .alacritty)
    ]

    public static func app(bundleID: String) -> TerminalApp? {
        known.first { $0.bundleID == bundleID }
    }

    /// Quotes a word for the shell: 'it'\''s' stays one word.
    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Interpreters for scripts that are not marked executable.
    private static let interpreters: [String: String] = [
        "sh": "sh", "bash": "bash", "zsh": "zsh", "command": "zsh", "fish": "fish",
        "py": "python3", "rb": "ruby", "pl": "perl", "php": "php",
        "js": "node", "mjs": "node", "swift": "swift", "lua": "lua", "r": "Rscript"
    ]

    /// Whether a file can be run in a terminal: a known script type, or any
    /// regular file marked executable.
    public static func isRunnable(_ url: URL, isExecutable: Bool) -> Bool {
        interpreters[url.pathExtension.lowercased()] != nil || isExecutable
    }

    /// The command that runs a file from its own folder. An executable file
    /// starts by itself (its #! line picks the interpreter); others get the
    /// interpreter their extension stands for.
    public static func runCommand(for url: URL, isExecutable: Bool) -> String? {
        let folder = url.deletingLastPathComponent().path
        let name = url.lastPathComponent
        let start: String
        if isExecutable {
            start = shellQuote("./" + name)
        } else if let interpreter = interpreters[url.pathExtension.lowercased()] {
            start = interpreter + " " + shellQuote(name)
        } else {
            return nil
        }
        return "cd " + shellQuote(folder) + " && " + start
    }

    /// Escapes text for an AppleScript string literal.
    public static func appleScriptString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// The terminal settings: which app, tabs in iTerm, and asking before a
/// script runs.
public final class TerminalSettings: @unchecked Sendable {
    public static let shared = TerminalSettings()

    private let defaults: UserDefaults
    private let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "Hippo.terminal") {
        self.defaults = defaults
        self.prefix = prefix
    }

    /// The chosen terminal's bundle ID; Apple's Terminal when none is set.
    public var bundleID: String {
        get { defaults.string(forKey: prefix + ".bundleID") ?? TerminalSupport.appleTerminal.bundleID }
        set { defaults.set(newValue, forKey: prefix + ".bundleID") }
    }

    /// Open folders in a new tab of the frontmost window (iTerm only).
    public var opensTabs: Bool {
        get { defaults.object(forKey: prefix + ".tabs") as? Bool ?? false }
        set { defaults.set(newValue, forKey: prefix + ".tabs") }
    }

    /// Ask before running a script.
    public var confirmsRun: Bool {
        get { defaults.object(forKey: prefix + ".confirmRun") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + ".confirmRun") }
    }
}
