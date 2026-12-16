import AppKit
import HippoCore

/// Opens folders and runs commands in the terminal chosen in Settings.
@MainActor
public enum TerminalOpener {
    /// Known terminals that are installed, Apple's Terminal always first.
    public static func installed() -> [TerminalApp] {
        TerminalSupport.known.filter { applicationURL(for: $0) != nil }
    }

    /// The chosen terminal, or Apple's Terminal when it is not installed.
    public static var current: TerminalApp {
        if let chosen = TerminalSupport.app(bundleID: TerminalSettings.shared.bundleID),
           applicationURL(for: chosen) != nil {
            return chosen
        }
        return TerminalSupport.appleTerminal
    }

    static func applicationURL(for app: TerminalApp) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
    }

    /// The user's login shell, for keeping the window open after a script.
    private static var shell: String {
        ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    }

    // MARK: - Folders

    public static func openFolder(_ folder: URL, report: @escaping @MainActor @Sendable (Error) -> Void) {
        let app = current
        guard let appURL = applicationURL(for: app) else { return }
        let path = folder.path
        switch app.kind {
        case .iTerm where TerminalSettings.shared.opensTabs:
            runInITerm("cd " + TerminalSupport.shellQuote(path) + " && clear", report: report)
        case .kitty:
            launch(appURL, arguments: ["--directory", path], report: report)
        case .wezTerm:
            launch(appURL, arguments: ["start", "--cwd", path], report: report)
        case .alacritty:
            launch(appURL, arguments: ["--working-directory", path], report: report)
        case .terminal, .iTerm, .ghostty, .warp:
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([folder], withApplicationAt: appURL, configuration: configuration) { _, error in
                if let error { Task { @MainActor in report(error) } }
            }
        }
    }

    // MARK: - Commands

    /// Runs a shell command in a new terminal window (or iTerm tab). The
    /// shell stays open afterwards, so the output can be read.
    public static func run(_ command: String, in folder: URL, report: @escaping @MainActor @Sendable (Error) -> Void) {
        let app = current.canRunCommands ? current : TerminalSupport.appleTerminal
        guard let appURL = applicationURL(for: app) else { return }
        let keepOpen = command + "; exec " + TerminalSupport.shellQuote(shell) + " -l"
        let shellArguments = [shell, "-lc", keepOpen]
        switch app.kind {
        case .iTerm:
            runInITerm(command, report: report)
        case .ghostty:
            launch(appURL, arguments: ["--working-directory=" + folder.path, "-e"] + shellArguments, report: report)
        case .kitty:
            launch(appURL, arguments: ["--directory", folder.path] + shellArguments, report: report)
        case .wezTerm:
            launch(appURL, arguments: ["start", "--cwd", folder.path, "--"] + shellArguments, report: report)
        case .alacritty:
            launch(appURL, arguments: ["--working-directory", folder.path, "-e"] + shellArguments, report: report)
        case .terminal, .warp:
            // Terminal runs a .command file it is handed, with no permission
            // needed; the file is a throwaway in Hippo's temporary folder.
            do {
                let script = try temporaryCommandFile(command + "\nexec " + TerminalSupport.shellQuote(shell) + " -l\n")
                NSWorkspace.shared.open([script], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    if let error { Task { @MainActor in report(error) } }
                }
            } catch {
                report(error)
            }
        }
    }

    private static func temporaryCommandFile(_ body: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Hippo-Terminal", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Old runs are not needed once Terminal has read them.
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            if let created = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate,
               created < Date().addingTimeInterval(-3600) {
                try? FileManager.default.removeItem(at: old)
            }
        }
        let file = folder.appendingPathComponent("run-\(UUID().uuidString.prefix(8)).command")
        try ("#!/bin/sh\nclear\n" + body).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    private static func launch(_ appURL: URL, arguments: [String], report: @escaping @MainActor @Sendable (Error) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            if let error { Task { @MainActor in report(error) } }
        }
    }

    /// Types a command into iTerm: a new tab of the front window when tabs
    /// are on, otherwise a new window. macOS asks once whether Hippo may
    /// control iTerm.
    private static func runInITerm(_ command: String, report: @escaping @MainActor @Sendable (Error) -> Void) {
        let text = TerminalSupport.appleScriptString(command)
        let source: String
        if TerminalSettings.shared.opensTabs {
            source = """
            tell application id "com.googlecode.iterm2"
                activate
                if (count of windows) is 0 then
                    set theWindow to (create window with default profile)
                else
                    set theWindow to current window
                    tell theWindow to create tab with default profile
                end if
                tell current session of theWindow to write text \(text)
            end tell
            """
        } else {
            source = """
            tell application id "com.googlecode.iterm2"
                activate
                set theWindow to (create window with default profile)
                tell current session of theWindow to write text \(text)
            end tell
            """
        }
        var errorInfo: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let number = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
            let message = number == -1743
                ? NSLocalizedString("Hippo may not control iTerm. Allow it in System Settings › Privacy & Security › Automation.", comment: "Terminal error")
                : (errorInfo[NSAppleScript.errorMessage] as? String ?? NSLocalizedString("iTerm did not respond.", comment: "Terminal error"))
            report(NSError(domain: "dev.hippo.terminal", code: number, userInfo: [NSLocalizedDescriptionKey: message]))
        }
    }
}
