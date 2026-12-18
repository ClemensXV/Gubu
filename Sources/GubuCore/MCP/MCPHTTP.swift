import Foundation

/// One HTTP/1.1 request, as far as the MCP endpoint needs it.
public struct MCPHTTPRequest: Sendable, Equatable {
    public var method: String
    /// The path without the query.
    public var path: String
    /// Header names in lower case.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        self.body = body
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

/// One HTTP response. The connection closes after it.
public struct MCPHTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [(String, String)]
    public var body: Data

    public init(status: Int, headers: [(String, String)] = [], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func == (lhs: MCPHTTPResponse, rhs: MCPHTTPResponse) -> Bool {
        lhs.status == rhs.status && lhs.body == rhs.body
            && lhs.headers.map { $0.0 + ":" + $0.1 } == rhs.headers.map { $0.0 + ":" + $0.1 }
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    public static func json(_ value: JSONValue, status: Int = 200) -> MCPHTTPResponse {
        MCPHTTPResponse(status: status, headers: [("Content-Type", "application/json")], body: value.encoded())
    }

    public static func text(_ text: String, status: Int, headers: [(String, String)] = []) -> MCPHTTPResponse {
        MCPHTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")] + headers, body: Data(text.utf8))
    }

    /// The bytes on the wire.
    public func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 501: return "Not Implemented"
        default: return "Error"
        }
    }
}

/// Reads a request from the bytes received so far.
public enum MCPHTTPParser {
    /// Requests bigger than this are refused; MCP messages are small.
    public static let maximumSize = 1 << 20

    public enum Result: Equatable {
        /// More bytes are needed.
        case incomplete
        case complete(MCPHTTPRequest)
        /// The bytes are no request this endpoint takes; answer with this.
        case invalid(status: Int, message: String)
    }

    public static func parse(_ data: Data) -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let headEnd = data.range(of: separator) else {
            return data.count > 64 * 1024 ? .invalid(status: 413, message: "Header too large") : .incomplete
        }
        guard let head = String(data: data[data.startIndex..<headEnd.lowerBound], encoding: .utf8) else {
            return .invalid(status: 400, message: "Header is not UTF-8")
        }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            return .invalid(status: 400, message: "Malformed request line")
        }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .invalid(status: 400, message: "Malformed header")
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        if let encoding = headers["transfer-encoding"], encoding.lowercased() != "identity" {
            return .invalid(status: 501, message: "Chunked requests are not supported; send Content-Length")
        }
        let length: Int
        if let text = headers["content-length"] {
            guard let value = Int(text), value >= 0 else { return .invalid(status: 400, message: "Bad Content-Length") }
            length = value
        } else {
            length = 0
        }
        guard length <= maximumSize else { return .invalid(status: 413, message: "Request too large") }
        let bodyStart = headEnd.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<(bodyStart + length)]
        var target = String(requestLine[1])
        if let query = target.firstIndex(of: "?") { target = String(target[..<query]) }
        return .complete(MCPHTTPRequest(method: String(requestLine[0]), path: target, headers: headers, body: Data(body)))
    }
}
