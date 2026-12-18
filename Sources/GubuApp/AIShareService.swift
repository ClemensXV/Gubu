import AppKit
import GubuCore
import GubuUI

/// Gubu as an MCP server: an AI tool such as Claude Code can see what the
/// window shows and steer it, while the user has “Share with AI” on.
///
/// The server listens on 127.0.0.1 only, on a remembered port, and wants a
/// random token that Gubu makes once (Window ▸ Copy Claude Code Setup
/// Command puts both into the command for the terminal). It runs once the
/// feature has been used, also while sharing is off; then every tool call
/// gets “sharing is off” and nothing about the window. Sharing is per
/// window, off at every launch.
@MainActor
final class AIShareService {
    static let shared = AIShareService()

    static let didChange = Notification.Name("GubuAIShareDidChange")

    private static let portKey = "Gubu.ai.port"
    private static let tokenKey = "Gubu.ai.token"
    private static let setUpKey = "Gubu.ai.setUp"
    static let defaultPort: UInt16 = 52_480
    /// Ports tried after the remembered one when it is taken.
    private static let portAttempts: UInt16 = 20

    private let defaults = UserDefaults.standard
    private(set) var port: UInt16
    private(set) var token: String
    private let server: MCPServer
    private let listener: MCPListener
    private(set) var state: MCPListener.State = .stopped
    private var attempt: UInt16 = 0

    private struct Entry {
        weak var controller: MainWindowController?
        var sharing: Bool
    }
    private var windows: [Entry] = []

    private init() {
        let storedPort = defaults.integer(forKey: Self.portKey)
        port = (1024...65_535).contains(storedPort) ? UInt16(storedPort) : Self.defaultPort
        if let stored = defaults.string(forKey: Self.tokenKey), stored.count >= 32 {
            token = stored
        } else {
            token = MCPServer.makeToken()
            defaults.set(token, forKey: Self.tokenKey)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        server = MCPServer(token: token, host: AppMCPHost(), version: version)
        listener = MCPListener(server: server)
        listener.onStateChange = { state in
            MainActor.assumeIsolated { AIShareService.shared.listenerChanged(state) }
        }
    }

    // MARK: - Windows

    func register(_ controller: MainWindowController) {
        windows.removeAll { $0.controller == nil || $0.controller === controller }
        windows.append(Entry(controller: controller, sharing: false))
        // Once set up, the endpoint is there from launch, so Claude Code
        // connects even before sharing is turned on.
        if defaults.bool(forKey: Self.setUpKey) { ensureRunning() }
    }

    func isSharing(_ controller: MainWindowController) -> Bool {
        windows.first { $0.controller === controller }?.sharing ?? false
    }

    func setSharing(_ sharing: Bool, for controller: MainWindowController) {
        windows.removeAll { $0.controller == nil }
        if let index = windows.firstIndex(where: { $0.controller === controller }) {
            windows[index].sharing = sharing
        } else {
            windows.append(Entry(controller: controller, sharing: sharing))
        }
        if sharing {
            markSetUp()
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// The window the AI sees: the frontmost one that shares.
    private var sharingController: MainWindowController? {
        let sharing = windows.filter(\.sharing).compactMap(\.controller)
        guard sharing.count > 1 else { return sharing.first }
        for window in NSApp.orderedWindows {
            if let controller = sharing.first(where: { $0.window === window }) { return controller }
        }
        return sharing.first
    }

    func perform(_ command: GubuMCPCommand) -> MCPToolOutcome {
        guard let controller = sharingController else { return .sharingOff }
        return controller.performAICommand(command)
    }

    // MARK: - Server

    var isRunning: Bool {
        if case .ready = state { return true }
        return false
    }

    var endpoint: String { "http://127.0.0.1:\(port)\(MCPServer.endpointPath)" }

    /// The command that adds Gubu to Claude Code for every folder; an older
    /// entry (another port or token) is replaced.
    var setupCommand: String {
        "claude mcp remove --scope user gubu >/dev/null 2>&1; "
            + "claude mcp add --scope user --transport http gubu \(endpoint) --header \"Authorization: Bearer \(token)\""
    }

    private func markSetUp() {
        defaults.set(true, forKey: Self.setUpKey)
        ensureRunning()
    }

    func ensureRunning() {
        switch state {
        case .ready, .starting: return
        case .failed, .stopped: break
        }
        attempt = 0
        start()
    }

    private func start() {
        state = .starting
        do {
            try listener.start(port: port)
        } catch {
            listenerChanged(.failed(error.localizedDescription))
        }
    }

    private func listenerChanged(_ newState: MCPListener.State) {
        if case .failed = newState, attempt < Self.portAttempts, port < 65_535 {
            // Taken by another program: the next port, remembered once it
            // works. The setup command has to be copied again then.
            attempt += 1
            port += 1
            start()
            return
        }
        state = newState
        if case .ready(let actual) = newState {
            port = actual
            defaults.set(Int(actual), forKey: Self.portKey)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Copies the setup command and starts the server if needed.
    func copySetupCommand() {
        markSetUp()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(setupCommand, forType: .string)
    }

    /// A new token; Claude Code needs the setup command again.
    func resetToken() {
        token = MCPServer.makeToken()
        defaults.set(token, forKey: Self.tokenKey)
        let server = self.server
        let token = self.token
        Task { await server.setToken(token) }
    }
}

/// Hands the server's tool calls to the main actor, where the windows live.
private struct AppMCPHost: GubuMCPHost {
    func perform(_ command: GubuMCPCommand) async -> MCPToolOutcome {
        await MainActor.run { AIShareService.shared.perform(command) }
    }
}
