import Foundation
import GubuCore

/// A window stand-in: records commands and answers like the app does.
private final class FakeMCPHost: GubuMCPHost, @unchecked Sendable {
    var sharing = false
    var performed: [GubuMCPCommand] = []

    func perform(_ command: GubuMCPCommand) async -> MCPToolOutcome {
        guard sharing else { return .sharingOff }
        performed.append(command)
        switch command {
        case .getState:
            return .result(["activePane": "left", "panes": ["left": ["path": "/tmp"]]])
        case .openFolder(let path, _) where path == "/nope":
            return .failure("There is no folder at /nope.")
        default:
            return .result(["ok": true])
        }
    }
}

private let token = "abc123"

private func post(_ server: MCPServer, _ body: String, headers: [String: String] = [:]) async -> MCPHTTPResponse {
    var all = ["Host": "127.0.0.1:7777", "Authorization": "Bearer \(token)", "Content-Type": "application/json",
               "Accept": "application/json, text/event-stream"]
    for (key, value) in headers { all[key] = value }
    return await server.handle(MCPHTTPRequest(method: "POST", path: "/mcp", headers: all.filter { !$0.value.isEmpty }, body: Data(body.utf8)))
}

private func json(_ response: MCPHTTPResponse) -> JSONValue {
    (try? JSONValue.parse(response.body)) ?? .null
}

private func rpc(_ id: Int, _ method: String, _ params: String = "{}") -> String {
    #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#
}

@MainActor
func runMCPServerTests() async {
    // MARK: HTTP parsing
    let raw = "POST /mcp?x=1 HTTP/1.1\r\nHost: 127.0.0.1:1\r\nContent-Length: 4\r\nAuthorization: Bearer t\r\n\r\nabcd"
    if case .complete(let request) = MCPHTTPParser.parse(Data(raw.utf8)) {
        check(request.method == "POST" && request.path == "/mcp", "mcp http: method and path without the query")
        check(request.header("authorization") == "Bearer t" && request.header("HOST") == "127.0.0.1:1", "mcp http: headers in any case")
        check(request.body == Data("abcd".utf8), "mcp http: body by Content-Length")
    } else {
        check(false, "mcp http: a whole request parses")
    }
    check(MCPHTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc".utf8)) == .incomplete, "mcp http: waits for the rest of the body")
    check(MCPHTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nHost: x".utf8)) == .incomplete, "mcp http: waits for the end of the header")
    if case .invalid(let status, _) = MCPHTTPParser.parse(Data("garbage\r\n\r\n".utf8)) {
        check(status == 400, "mcp http: a broken request line is a 400")
    } else { check(false, "mcp http: a broken request line is refused") }
    if case .invalid(let status, _) = MCPHTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8)) {
        check(status == 413, "mcp http: a huge body is a 413")
    } else { check(false, "mcp http: a huge body is refused") }
    if case .invalid(let status, _) = MCPHTTPParser.parse(Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) {
        check(status == 501, "mcp http: chunked bodies are refused")
    } else { check(false, "mcp http: chunked bodies are refused") }
    let wire = String(decoding: MCPHTTPResponse.json(["a": 1]).serialized(), as: UTF8.self)
    check(wire.hasPrefix("HTTP/1.1 200 OK\r\n") && wire.contains("Content-Length: 7\r\n") && wire.hasSuffix("\r\n\r\n{\"a\":1}"), "mcp http: response on the wire")

    // MARK: Paths
    check(GubuMCPTools.normalizePath("~/Documents", home: "/Users/me") == "/Users/me/Documents", "mcp: ~ is the home folder")
    check(GubuMCPTools.normalizePath("/a/b/../c/./d/", home: "/") == "/a/c/d", "mcp: paths are standardized")
    check(GubuMCPTools.normalizePath("relative/path") == nil, "mcp: relative paths are refused")
    check(GubuMCPTools.normalizePath("file:///tmp/x") == "/tmp/x", "mcp: file URLs are read as paths")

    // MARK: Security
    let host = FakeMCPHost()
    let server = MCPServer(token: token, host: host, version: "9.9")
    let ping = rpc(1, "ping")
    expect(await post(server, ping, headers: ["Authorization": ""]).status == 401, "mcp: no token, no answer (401)")
    expect(await post(server, ping, headers: ["Authorization": "Bearer wrong"]).status == 401, "mcp: wrong token, 401")
    expect(await post(server, ping, headers: ["Authorization": "Bearer abc1234"]).status == 401, "mcp: longer token, 401")
    expect(await post(server, ping, headers: ["Authorization": "Bearer abc12"]).status == 401, "mcp: shorter token, 401")
    expect(await post(server, ping, headers: ["Authorization": "bearer abc123"]).status == 200, "mcp: the scheme is case-insensitive")
    expect(await post(server, ping, headers: ["Host": "evil.example:7777"]).status == 403, "mcp: another Host is refused (DNS rebinding)")
    expect(await post(server, ping, headers: ["Host": "localhost:7777"]).status == 200, "mcp: localhost is fine")
    expect(await post(server, ping, headers: ["Origin": "https://evil.example"]).status == 403, "mcp: requests from web pages are refused")
    expect(await post(server, ping, headers: ["Origin": "http://localhost:3000"]).status == 200, "mcp: a local origin is fine")
    let wrongPath = await server.handle(MCPHTTPRequest(method: "POST", path: "/other", headers: ["Host": "127.0.0.1", "Authorization": "Bearer \(token)"], body: Data(ping.utf8)))
    check(wrongPath.status == 404, "mcp: only /mcp is served")
    let get = await server.handle(MCPHTTPRequest(method: "GET", path: "/mcp", headers: ["Host": "127.0.0.1", "Authorization": "Bearer \(token)"]))
    check(get.status == 405 && get.header("Allow") == "POST", "mcp: GET (event stream) is 405 with Allow: POST")
    expect(await post(server, ping, headers: ["Content-Type": "text/plain"]).status == 415, "mcp: only JSON bodies")
    expect(await post(server, ping, headers: ["MCP-Protocol-Version": "1999-01-01"]).status == 400, "mcp: unknown protocol version header is a 400")
    expect(await post(server, ping, headers: ["MCP-Protocol-Version": "2025-06-18"]).status == 200, "mcp: known protocol version header")
    await server.setToken("new")
    expect(await post(server, ping).status == 401, "mcp: an old token stops working after a reset")
    await server.setToken(token)

    // MARK: JSON-RPC basics
    let parseError = await post(server, "{nope")
    check(parseError.status == 400 && json(parseError)["error"]?["code"] == -32700, "mcp: broken JSON is a parse error")
    let noVersion = json(await post(server, #"{"id":1,"method":"ping"}"#))
    check(noVersion["error"]?["code"] == -32600 && noVersion["id"] == 1, "mcp: jsonrpc 2.0 is required")
    let unknown = json(await post(server, rpc(5, "resources/list")))
    check(unknown["error"]?["code"] == -32601 && unknown["id"] == 5, "mcp: unknown method is -32601")
    let notification = await post(server, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    check(notification.status == 202 && notification.body.isEmpty, "mcp: notifications get 202 without a body")
    let clientResponse = await post(server, #"{"jsonrpc":"2.0","id":3,"result":{}}"#)
    check(clientResponse.status == 202, "mcp: responses from the client get 202")
    let stringID = json(await post(server, #"{"jsonrpc":"2.0","id":"x-1","method":"ping"}"#))
    check(stringID["id"] == "x-1" && stringID["result"] == [:], "mcp: string ids are echoed; ping answers {}")
    let batch = json(await post(server, "[\(rpc(1, "ping")),{\"jsonrpc\":\"2.0\",\"method\":\"notifications/x\"},\(rpc(2, "ping"))]"))
    check(batch.arrayValue?.count == 2, "mcp: a batch answers each request, not notifications")
    let badParams = json(await post(server, #"{"jsonrpc":"2.0","id":4,"method":"tools/list","params":[1]}"#))
    check(badParams["error"]?["code"] == -32602, "mcp: params must be an object")

    // MARK: initialize
    let initialize = json(await post(server, rpc(1, "initialize", #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}"#)))
    check(initialize["result"]?["protocolVersion"] == "2025-06-18", "mcp: initialize keeps a supported version")
    check(initialize["result"]?["capabilities"]?["tools"] != nil, "mcp: initialize offers tools")
    check(initialize["result"]?["serverInfo"]?["name"] == "gubu" && initialize["result"]?["serverInfo"]?["version"] == "9.9", "mcp: initialize names the server")
    check(initialize["result"]?["instructions"]?.stringValue?.contains("Share with AI") == true, "mcp: instructions tell how sharing works")
    let future = json(await post(server, rpc(1, "initialize", #"{"protocolVersion":"2099-01-01"}"#)))
    check(future["result"]?["protocolVersion"]?.stringValue == MCPServer.supportedProtocolVersions[0], "mcp: an unknown version gets the newest supported")
    let old = json(await post(server, rpc(1, "initialize", #"{"protocolVersion":"2024-11-05"}"#)))
    check(old["result"]?["protocolVersion"] == "2024-11-05", "mcp: the oldest version still works")

    // MARK: tools/list
    let list = json(await post(server, rpc(2, "tools/list")))
    let tools = list["result"]?["tools"]?.arrayValue ?? []
    let names = tools.compactMap { $0["name"]?.stringValue }
    check(names == ["get_state", "open_folder", "select_items", "show_in_preview", "reveal_item", "refresh"], "mcp: the tool list, got \(names)")
    check(tools.allSatisfy { $0["inputSchema"]?["type"] == "object" && $0["description"]?.stringValue?.isEmpty == false }, "mcp: every tool has an object schema and a description")
    check(tools.allSatisfy { $0["annotations"]?["destructiveHint"] == false }, "mcp: no tool is destructive")
    check(!names.contains { $0.contains("delete") || $0.contains("rename") || $0.contains("move") || $0.contains("write") }, "mcp: no file-changing tools")
    check(tools.first { $0["name"] == "get_state" }?["annotations"]?["readOnlyHint"] == true, "mcp: get_state is read-only")

    // MARK: tools/call while sharing is off
    let off = json(await post(server, rpc(3, "tools/call", #"{"name":"get_state","arguments":{}}"#)))
    check(off["result"]?["isError"] == true, "mcp: sharing off is a tool error")
    check(off["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("Sharing is off") == true, "mcp: sharing off says so")
    check(off["result"]?["structuredContent"] == nil, "mcp: sharing off gives no state")
    let offSteer = json(await post(server, rpc(3, "tools/call", #"{"name":"open_folder","arguments":{"path":"/tmp"}}"#)))
    check(offSteer["result"]?["isError"] == true && host.performed.isEmpty, "mcp: nothing is steered while sharing is off")

    // MARK: tools/call while sharing is on
    host.sharing = true
    let state = json(await post(server, rpc(4, "tools/call", #"{"name":"get_state"}"#)))
    check(state["result"]?["isError"] == false, "mcp: get_state works while sharing")
    check(state["result"]?["structuredContent"]?["activePane"] == "left", "mcp: the state comes as structured content")
    check(state["result"]?["content"]?.arrayValue?.first?["type"] == "text", "mcp: and as text")
    _ = await post(server, rpc(5, "tools/call", #"{"name":"open_folder","arguments":{"path":"~/Desktop","pane":"right"}}"#))
    check(host.performed.last == .openFolder(path: NSHomeDirectory() + "/Desktop", pane: .right), "mcp: open_folder with ~ and a pane")
    _ = await post(server, rpc(6, "tools/call", #"{"name":"select_items","arguments":{"paths":["/tmp/a","/tmp/b"]}}"#))
    check(host.performed.last == .selectItems(paths: ["/tmp/a", "/tmp/b"], pane: .active), "mcp: select_items defaults to the active pane")
    _ = await post(server, rpc(7, "tools/call", #"{"name":"reveal_item","arguments":{"path":"/tmp/a"}}"#))
    check(host.performed.last == .revealItem(path: "/tmp/a", pane: .other), "mcp: reveal_item defaults to the other pane")
    _ = await post(server, rpc(8, "tools/call", #"{"name":"refresh"}"#))
    check(host.performed.last == .refresh(pane: .both), "mcp: refresh defaults to both panes")
    _ = await post(server, rpc(9, "tools/call", #"{"name":"show_in_preview","arguments":{"path":"/tmp/a.txt","pane":"OTHER"}}"#))
    check(host.performed.last == .showInPreview(path: "/tmp/a.txt", pane: .other), "mcp: pane names in any case")
    let failure = json(await post(server, rpc(11, "tools/call", #"{"name":"open_folder","arguments":{"path":"/nope"}}"#)))
    check(failure["result"]?["isError"] == true && failure["result"]?["content"]?.arrayValue?.first?["text"] == "There is no folder at /nope.", "mcp: the host's failure reaches the AI")

    // MARK: tools/call errors
    let count = host.performed.count
    let unknownTool = json(await post(server, rpc(12, "tools/call", #"{"name":"delete_everything"}"#)))
    check(unknownTool["error"]?["code"] == -32602, "mcp: unknown tool is -32602")
    let noName = json(await post(server, rpc(13, "tools/call", #"{"arguments":{}}"#)))
    check(noName["error"]?["code"] == -32602, "mcp: tools/call needs a name")
    let relative = json(await post(server, rpc(14, "tools/call", #"{"name":"open_folder","arguments":{"path":"Documents"}}"#)))
    check(relative["result"]?["isError"] == true, "mcp: a relative path is a tool error")
    let missing = json(await post(server, rpc(15, "tools/call", #"{"name":"open_folder","arguments":{}}"#)))
    check(missing["result"]?["isError"] == true, "mcp: a missing path is a tool error")
    let badPane = json(await post(server, rpc(16, "tools/call", #"{"name":"open_folder","arguments":{"path":"/tmp","pane":"middle"}}"#)))
    check(badPane["result"]?["isError"] == true, "mcp: an unknown pane is a tool error")
    let bothForOpen = json(await post(server, rpc(17, "tools/call", #"{"name":"open_folder","arguments":{"path":"/tmp","pane":"both"}}"#)))
    check(bothForOpen["result"]?["isError"] == true, "mcp: both is only for refresh")
    let extra = json(await post(server, rpc(18, "tools/call", #"{"name":"refresh","arguments":{"force":true}}"#)))
    check(extra["result"]?["isError"] == true, "mcp: unknown arguments are refused")
    let emptyPaths = json(await post(server, rpc(19, "tools/call", #"{"name":"select_items","arguments":{"paths":[]}}"#)))
    check(emptyPaths["result"]?["isError"] == true, "mcp: select_items needs paths")
    check(host.performed.count == count, "mcp: refused calls reach no window")

    // MARK: Over the wire
    await runMCPListenerTest(server: server)
}

/// Starts the listener on a free port and talks to it with URLSession.
@MainActor
private func runMCPListenerTest(server: MCPServer) async {
    let listener = MCPListener(server: server)
    let ready = ValueBox<UInt16?>(nil)
    listener.onStateChange = { state in
        if case .ready(let port) = state { ready.value = port }
    }
    var port: UInt16 = 0
    for candidate in UInt16(47_900)..<UInt16(47_950) {
        do {
            try listener.start(port: candidate)
        } catch { continue }
        for _ in 0..<50 where ready.value == nil {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        if let value = ready.value { port = value; break }
    }
    guard port != 0 else {
        check(false, "mcp wire: the listener starts on a loopback port")
        return
    }
    func send(_ body: String, auth: String? = "Bearer \(token)") async -> (Int, JSONValue) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let auth { request.setValue(auth, forHTTPHeaderField: "Authorization") }
        request.httpBody = Data(body.utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return (0, .null) }
        return (http.statusCode, (try? JSONValue.parse(data)) ?? .null)
    }
    let (status, answer) = await send(rpc(1, "initialize", #"{"protocolVersion":"2025-06-18"}"#))
    check(status == 200 && answer["result"]?["serverInfo"]?["name"] == "gubu", "mcp wire: initialize over HTTP, got \(status)")
    let (unauthorized, _) = await send(rpc(2, "ping"), auth: nil)
    check(unauthorized == 401, "mcp wire: no token over HTTP is 401")
    let (listed, tools) = await send(rpc(3, "tools/list"))
    check(listed == 200 && tools["result"]?["tools"]?.arrayValue?.count == 6, "mcp wire: tools/list over HTTP")
    let (called, state) = await send(rpc(4, "tools/call", #"{"name":"get_state"}"#))
    check(called == 200 && state["result"]?["structuredContent"]?["activePane"] == "left", "mcp wire: tools/call over HTTP")
    listener.stop()
}

/// `check` for conditions that await: autoclosures cannot.
@MainActor
private func expect(_ condition: Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) {
    check(condition, message, file: file, line: line)
}
