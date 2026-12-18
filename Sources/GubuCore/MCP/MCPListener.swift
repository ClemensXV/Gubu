import Foundation
import Network

/// Serves an `MCPServer` over HTTP on 127.0.0.1 only. One request per
/// connection; the answer closes it.
public final class MCPListener: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case starting
        case ready(port: UInt16)
        case failed(String)
        case stopped
    }

    private let server: MCPServer
    private let queue = DispatchQueue(label: "dev.gubu.mcp")
    private var listener: NWListener?
    /// Called on the main queue when the state changes.
    public var onStateChange: (@Sendable (State) -> Void)?

    public init(server: MCPServer) {
        self.server = server
    }

    /// Listens on `port` of the loopback address. Call `start` and `stop`
    /// on the main queue.
    public func start(port: UInt16) throws {
        stop()
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.acceptLocalOnly = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw NWError.posix(.EINVAL) }
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            let mapped: State
            switch state {
            case .ready: mapped = .ready(port: listener.port?.rawValue ?? port)
            case .failed(let error): mapped = .failed(error.localizedDescription)
            case .cancelled: mapped = .stopped
            default: return
            }
            DispatchQueue.main.async {
                // A listener that was replaced in the meantime says nothing.
                guard let self, self.listener === listener else { return }
                self.onStateChange?(mapped)
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        // A client that never finishes its request is dropped.
        queue.asyncAfter(deadline: .now() + 30) { [weak connection] in connection?.cancel() }
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch MCPHTTPParser.parse(buffer) {
            case .complete(let request):
                let server = self.server
                Task {
                    let response = await server.handle(request)
                    self.send(response, on: connection)
                }
            case .invalid(let status, let message):
                self.send(.text(message, status: status), on: connection)
            case .incomplete:
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            }
        }
    }

    private func send(_ response: MCPHTTPResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
