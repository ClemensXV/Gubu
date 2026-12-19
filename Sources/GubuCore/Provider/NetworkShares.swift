import Foundation
import NetFS
import Network

/// SMB shares: Gubu leaves connecting to macOS (NetFS), the same machinery
/// the Finder uses. macOS asks for the password, offers the keychain, shows
/// its share picker when no share is given, and mounts the share under
/// /Volumes, where Gubu browses it like any local folder.
public enum NetworkShares {
    public enum MountError: Error, Equatable {
        case cancelled
        case failed(code: Int32)
    }

    /// Accepts what people type into a Connect dialog and returns an `smb://`
    /// URL: `smb://server/share`, `server/share`, `server`, or the Windows
    /// form `\\server\share`. Returns nil for anything without a host.
    public static func smbURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\\\\") {
            text = String(text.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
        }
        if let range = text.range(of: "://") {
            guard text[..<range.lowerBound].lowercased() == "smb" else { return nil }
            text = String(text[range.upperBound...])
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !text.isEmpty else { return nil }

        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        let host = String(parts[0])
        guard !host.isEmpty, !host.contains(" ") else { return nil }
        var components = URLComponents()
        components.scheme = "smb"
        // The host part may carry user@ and :port.
        let authority = host.split(separator: "@", maxSplits: 1).map(String.init)
        let hostAndPort: String
        if authority.count == 2 {
            components.user = authority[0]
            hostAndPort = authority[1]
        } else {
            hostAndPort = authority[0]
        }
        let hostParts = hostAndPort.split(separator: ":", maxSplits: 1).map(String.init)
        components.host = hostParts[0]
        if hostParts.count == 2, let port = Int(hostParts[1]) {
            components.port = port
        }
        if parts.count == 2 {
            components.path = "/" + parts[1]
        }
        return components.url
    }

    /// URL for a server found by Bonjour: the service name resolves through
    /// mDNS, so no IP address or host name is needed.
    public static func smbURL(forBonjourService name: String) -> URL? {
        // URLComponents refuses spaces in a host, but Bonjour names have them;
        // percent-encode the name the way the Finder's network URLs do.
        guard let host = "\(name)._smb._tcp.local".addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) else {
            return nil
        }
        return URL(string: "smb://\(host)")
    }

    /// Mounts an SMB URL with macOS's own UI (password prompt, keychain,
    /// share picker). Reports the mount point, or nil when the share was
    /// already mounted elsewhere.
    public static func mount(_ url: URL, completion: @escaping @MainActor (Result<URL?, MountError>) -> Void) {
        let openOptions = NSMutableDictionary()
        openOptions[kNAUIOptionKey as String] = kNAUIOptionAllowUI
        var requestID: AsyncRequestID?
        let status = NetFSMountURLAsync(
            url as CFURL,
            nil,
            nil,
            nil,
            openOptions as CFMutableDictionary,
            nil,
            &requestID,
            DispatchQueue.main
        ) { status, _, mountpoints in
            let paths = (mountpoints as? [String]) ?? []
            let result = outcome(status: status, mountPaths: paths)
            MainActor.assumeIsolated { completion(result) }
        }
        if status != 0 {
            let result = outcome(status: status, mountPaths: [])
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(result) }
            }
        }
    }

    static func outcome(status: Int32, mountPaths: [String]) -> Result<URL?, MountError> {
        switch status {
        case 0:
            return .success(mountPaths.first.map { URL(fileURLWithPath: $0, isDirectory: true) })
        case EEXIST:
            return .success(nil)
        case ECANCELED, -128: // -128 is userCanceledErr
            return .failure(.cancelled)
        default:
            return .failure(.failed(code: status))
        }
    }
}

/// A file server announced on the local network.
public struct NetworkServer: Hashable, Sendable {
    public let name: String
    public let url: URL

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

/// Watches the local network for SMB servers (Macs with file sharing, NAS,
/// Windows PCs with Bonjour) via Bonjour `_smb._tcp`.
@MainActor
public final class NetworkServerBrowser {
    public private(set) var servers: [NetworkServer] = []
    public var onChange: (([NetworkServer]) -> Void)?

    private var browser: NWBrowser?

    public init() {}

    public func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: "local."), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }
            MainActor.assumeIsolated { self?.update(names: names) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    private func update(names: [String]) {
        let localName = Host.current().localizedName
        let found = Set(names)
            .filter { $0 != localName }
            .compactMap { name in NetworkShares.smbURL(forBonjourService: name).map { NetworkServer(name: name, url: $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard found != servers else { return }
        servers = found
        onChange?(found)
    }
}
