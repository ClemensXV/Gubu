import Foundation

/// Gubu's MCP endpoint, the protocol part: Streamable HTTP with JSON
/// answers (no event streams), JSON-RPC 2.0, the `initialize`, `ping`,
/// `tools/list` and `tools/call` methods.
///
/// It checks the bearer token and that requests come from this Mac's own
/// address (Host and Origin headers, against DNS rebinding) before it reads
/// a message. Everything about the window comes from the host, which
/// answers `sharingOff` while the user has not turned sharing on.
public actor MCPServer {
    /// Newest first; the first is offered to clients that ask for another.
    public static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static let endpointPath = "/mcp"

    private var token: String
    private let host: GubuMCPHost
    private let version: String

    public init(token: String, host: GubuMCPHost, version: String) {
        self.token = token
        self.host = host
        self.version = version
    }

    public func setToken(_ token: String) {
        self.token = token
    }

    // MARK: - HTTP

    public func handle(_ request: MCPHTTPRequest) async -> MCPHTTPResponse {
        guard Self.isLocalHost(request.header("host")) else {
            return .text("Only requests to 127.0.0.1 or localhost are answered.", status: 403)
        }
        if let origin = request.header("origin"), !Self.isLocalOrigin(origin) {
            return .text("Requests from web pages are not answered.", status: 403)
        }
        guard request.path == Self.endpointPath else {
            return .text("Not found. Gubu's MCP endpoint is \(Self.endpointPath).", status: 404)
        }
        guard Self.isAuthorized(request.header("authorization"), token: token) else {
            return .text("Missing or wrong token. Copy the setup command again from Gubu (Window ▸ Copy Claude Code Setup Command).",
                         status: 401, headers: [("WWW-Authenticate", "Bearer")])
        }
        switch request.method {
        case "POST":
            break
        case "GET", "DELETE":
            // No server-sent events and no sessions to end.
            return MCPHTTPResponse(status: 405, headers: [("Allow", "POST")])
        default:
            return MCPHTTPResponse(status: 405, headers: [("Allow", "POST")])
        }
        if let type = request.header("content-type"), !type.lowercased().hasPrefix("application/json") {
            return .text("Send JSON (Content-Type: application/json).", status: 415)
        }
        if let version = request.header("mcp-protocol-version"), !Self.supportedProtocolVersions.contains(version) {
            return .json(Self.error(id: .null, code: -32600, message: "Unsupported MCP-Protocol-Version \(version). Supported: \(Self.supportedProtocolVersions.joined(separator: ", "))."), status: 400)
        }

        let message: JSONValue
        do {
            message = try JSONValue.parse(request.body)
        } catch {
            return .json(Self.error(id: .null, code: -32700, message: "Parse error: the body is not JSON."), status: 400)
        }

        if case .array(let batch) = message {
            guard !batch.isEmpty else {
                return .json(Self.error(id: .null, code: -32600, message: "Invalid Request: empty batch."), status: 400)
            }
            var answers: [JSONValue] = []
            for entry in batch {
                if let answer = await respond(to: entry) { answers.append(answer) }
            }
            return answers.isEmpty ? MCPHTTPResponse(status: 202) : .json(.array(answers))
        }
        guard let answer = await respond(to: message) else {
            // Notifications and responses get no answer.
            return MCPHTTPResponse(status: 202)
        }
        return .json(answer)
    }

    // MARK: - JSON-RPC

    /// The answer to one message, or nil for notifications and responses.
    public func respond(to message: JSONValue) async -> JSONValue? {
        guard let object = message.objectValue else {
            return Self.error(id: .null, code: -32600, message: "Invalid Request: not an object.")
        }
        let id = object["id"]
        guard object["jsonrpc"]?.stringValue == "2.0" else {
            return Self.error(id: id ?? .null, code: -32600, message: "Invalid Request: jsonrpc must be \"2.0\".")
        }
        guard let method = object["method"]?.stringValue else {
            // A response to a request of ours; we send none, so it is dropped.
            if object["result"] != nil || object["error"] != nil { return nil }
            return Self.error(id: id ?? .null, code: -32600, message: "Invalid Request: no method.")
        }
        guard let id else { return nil } // a notification
        switch id {
        case .string, .int: break
        default: return Self.error(id: .null, code: -32600, message: "Invalid Request: id must be a string or a number.")
        }
        let params = object["params"]
        if let params, params.objectValue == nil {
            return Self.error(id: id, code: -32602, message: "Invalid params: params must be an object.")
        }

        switch method {
        case "initialize":
            return Self.result(id: id, initializeResult(params: params))
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": .array(GubuMCPTools.definitions)])
        case "tools/call":
            return await callTool(id: id, params: params)
        default:
            return Self.error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func initializeResult(params: JSONValue?) -> JSONValue {
        let requested = params?["protocolVersion"]?.stringValue ?? ""
        let chosen = Self.supportedProtocolVersions.contains(requested) ? requested : Self.supportedProtocolVersions[0]
        return [
            "protocolVersion": .string(chosen),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "gubu", "title": "Gubu", "version": .string(version)],
            "instructions": .string(Self.instructions)
        ]
    }

    static let instructions = """
        Gubu is the user's dual-pane file manager on this Mac. With these tools you can see what its window shows (the folder and selection of the visible tab in the left and right pane, the file in the preview) and steer it: open folders, select items, show a file in the preview, reveal an item in the other pane, refresh. They never change files; change files with your own tools, then call refresh or show the result in Gubu. Gubu shares nothing until the user turns on “Share with AI” in its toolbar, and only the visible tabs.
        """

    private func callTool(id: JSONValue, params: JSONValue?) async -> JSONValue {
        guard let name = params?["name"]?.stringValue else {
            return Self.error(id: id, code: -32602, message: "Invalid params: name is required.")
        }
        let rawArguments = params?["arguments"] ?? .object([:])
        guard let arguments = rawArguments == .null ? [:] : rawArguments.objectValue else {
            return Self.toolResult(id: id, text: "“arguments” must be an object.", isError: true)
        }
        let command: GubuMCPCommand
        do {
            command = try GubuMCPTools.command(name: name, arguments: arguments)
        } catch GubuMCPTools.ArgumentError.unknownTool(let name) {
            return Self.error(id: id, code: -32602, message: "Unknown tool: \(name)")
        } catch GubuMCPTools.ArgumentError.invalid(let message) {
            return Self.toolResult(id: id, text: message, isError: true)
        } catch {
            return Self.toolResult(id: id, text: "\(error)", isError: true)
        }
        switch await host.perform(command) {
        case .sharingOff:
            return Self.toolResult(id: id, text: GubuMCPTools.sharingOffMessage, isError: true)
        case .failure(let message):
            return Self.toolResult(id: id, text: message, isError: true)
        case .result(let value):
            var result: [String: JSONValue] = [
                "content": [["type": "text", "text": .string(value.text(pretty: true))]],
                "isError": false
            ]
            if value.objectValue != nil { result["structuredContent"] = value }
            return Self.result(id: id, .object(result))
        }
    }

    // MARK: - Helpers

    static func result(id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: JSONValue, code: Int64, message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(message)]]
    }

    static func toolResult(id: JSONValue, text: String, isError: Bool) -> JSONValue {
        result(id: id, ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)])
    }

    /// The Host header names this Mac's own address.
    static func isLocalHost(_ value: String?) -> Bool {
        guard var host = value?.lowercased(), !host.isEmpty else { return false }
        if host.hasPrefix("[") {
            guard let end = host.firstIndex(of: "]") else { return false }
            host = String(host[host.index(after: host.startIndex)..<end])
        } else if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    static func isLocalOrigin(_ origin: String) -> Bool {
        guard let url = URL(string: origin), let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    /// Compares in constant time, so the answer's timing gives the token away
    /// no faster than guessing.
    static func isAuthorized(_ header: String?, token: String) -> Bool {
        guard !token.isEmpty, let header else { return false }
        let prefix = "bearer "
        guard header.count > prefix.count, header.lowercased().hasPrefix(prefix) else { return false }
        let given = Array(header.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces).utf8)
        let expected = Array(token.utf8)
        var difference = given.count ^ expected.count
        for index in 0..<expected.count {
            difference |= Int(expected[index] ^ (index < given.count ? given[index] : 0))
        }
        return difference == 0
    }

    /// A new random token: 32 bytes as hex.
    public static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }
}
