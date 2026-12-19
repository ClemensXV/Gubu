import Foundation

/// An SMB share macOS has mounted, with the server it came from.
public struct MountedShare: Equatable, Sendable {
    public let host: String
    public let share: String
    public let path: String
    public let name: String

    public init(host: String, share: String, path: String, name: String) {
        self.host = host
        self.share = share
        self.path = path
        self.name = name
    }

    /// The SMB shares mounted now, but not the hidden ones (Time Machine).
    public static func current() -> [MountedShare] {
        let keys: [URLResourceKey] = [.volumeURLForRemountingKey, .volumeNameKey, .volumeIsBrowsableKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { volume in
            guard let values = try? volume.resourceValues(forKeys: Set(keys)),
                  values.volumeIsBrowsable ?? true,
                  let share = smbShare(remountURL: values.volumeURLForRemounting) else { return nil }
            return MountedShare(host: share.host, share: share.share, path: volume.path, name: values.volumeName ?? volume.lastPathComponent)
        }
    }

    /// The server and share of an SMB volume's remount URL; nil for other volumes.
    public static func smbShare(remountURL: URL?) -> (host: String, share: String)? {
        guard let url = remountURL, url.scheme?.lowercased() == "smb", let host = url.host, !host.isEmpty else { return nil }
        let decoded = host.removingPercentEncoding ?? host
        return (decoded, url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }
}

/// The Network section of the sidebar: each file server once, with its
/// saved and mounted shares under it, and the saved SFTP, FTP and WebDAV
/// servers as rows of their own.
public enum NetworkSidebar {
    public enum Share: Equatable, Sendable {
        /// A share the user saved; `mountPath` while it is mounted.
        case saved(RemoteBookmark, mountPath: String?)
        /// A share that is mounted but not saved.
        case mounted(MountedShare)

        public var isMounted: Bool {
            switch self {
            case .saved(_, let path): return path != nil
            case .mounted: return true
            }
        }
    }

    public struct Server: Equatable, Sendable {
        public let name: String
        public let hostKey: String
        /// Where a click connects: macOS then offers the server's shares.
        public let url: URL
        /// The saved bookmark of the server itself (one without a share).
        public let bookmark: RemoteBookmark?
        public let shares: [Share]
    }

    public enum Row: Equatable, Sendable {
        case server(Server)
        case saved(RemoteBookmark)
    }

    public static func rows(saved: [RemoteBookmark], discovered: [NetworkServer], mounted: [MountedShare]) -> [Row] {
        // Hosts in order of first appearance: saved, then found, then mounted.
        var hosts: [String] = []
        var rows: [Row?] = []
        var rowIndex: [String: Int] = [:]
        func note(_ host: String) {
            let key = hostKey(host)
            guard rowIndex[key] == nil else { return }
            rowIndex[key] = rows.count
            rows.append(nil)
            hosts.append(key)
        }
        for bookmark in saved {
            if bookmark.proto == .smb {
                note(bookmark.host)
            } else {
                rows.append(.saved(bookmark))
            }
        }
        discovered.forEach { note($0.name) }
        mounted.forEach { note($0.host) }

        for key in hosts {
            let bookmarks = saved.filter { $0.proto == .smb && hostKey($0.host) == key }
            let found = discovered.first { hostKey($0.name) == key }
            let mounts = mounted.filter { hostKey($0.host) == key }
            let serverBookmark = bookmarks.first { shareName($0).isEmpty }

            var shares: [Share] = []
            var used = Set<String>()
            for bookmark in bookmarks where !shareName(bookmark).isEmpty {
                let share = shareName(bookmark).lowercased()
                let mount = mounts.first { $0.share.lowercased() == share }
                if let mount { used.insert(mount.path) }
                shares.append(.saved(bookmark, mountPath: mount?.path))
            }
            let others = mounts.filter { !used.contains($0.path) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            shares += others.map(Share.mounted)

            let user = (serverBookmark ?? bookmarks.first)?.username ?? ""
            let host = bookmarks.first?.host ?? mounts.first?.host ?? key
            let address = "smb://" + (user.isEmpty ? "" : user + "@") + host
            guard let url = (serverBookmark == nil ? found?.url : nil) ?? NetworkShares.smbURL(from: address) ?? found?.url else { continue }
            let server = Server(name: found?.name ?? displayHost(host), hostKey: key, url: url, bookmark: serverBookmark, shares: shares)
            rows[rowIndex[key]!] = .server(server)
        }
        return rows.compactMap { $0 }
    }

    /// The rows when mounted shares show under Locations instead: each
    /// server keeps only its saved shares.
    public static func withoutMountedShares(_ rows: [Row]) -> [Row] {
        rows.map { row in
            guard case .server(let server) = row else { return row }
            let saved = server.shares.filter { if case .saved = $0 { return true } else { return false } }
            return .server(Server(name: server.name, hostKey: server.hostKey, url: server.url, bookmark: server.bookmark, shares: saved))
        }
    }

    /// The share of a saved SMB server, without slashes; empty for the
    /// server itself.
    public static func shareName(_ bookmark: RemoteBookmark) -> String {
        bookmark.path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    /// A host name compared without case and without its .local suffix.
    public static func hostKey(_ host: String) -> String {
        var key = host.lowercased()
        // A trailing dot first: "nas._smb._tcp.local." is "nas" too.
        if key.hasSuffix(".") { key.removeLast() }
        for suffix in ["._smb._tcp.local", ".local"] where key.hasSuffix(suffix) {
            key = String(key.dropLast(suffix.count))
            break
        }
        return key
    }

    static func displayHost(_ host: String) -> String {
        var name = host
        for suffix in ["._smb._tcp.local.", "._smb._tcp.local", ".local.", ".local"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
            break
        }
        return name
    }
}
