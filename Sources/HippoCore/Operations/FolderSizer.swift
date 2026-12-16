import Foundation

/// Recursive folder sizes, calculated off the main thread.
public enum FolderSizer {
    /// Total logical size of every regular file below `folder`.
    /// Symbolic links are not followed and unreadable entries are skipped.
    public static func size(of folder: URL, cancel: CancelFlag? = nil) async -> Int64? {
        await Task.detached(priority: .utility) {
            sizeSync(of: folder, cancel: cancel)
        }.value
    }

    /// Set from any thread to stop a running calculation early.
    public final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        public init() {}
        public var isCancelled: Bool { lock.withLock { cancelled } }
        public func cancel() { lock.withLock { cancelled = true } }
    }

    /// Whether folder sizes are calculated by themselves when a folder opens.
    public static let automaticKey = "Hippo.folderSizes.automatic"
    public static var isAutomatic: Bool {
        get { UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: automaticKey) }
    }

    /// Whether automatic sizes also run in network and cloud folders (off by
    /// default: walking them is slow and can download cloud files).
    public static let remoteAutomaticKey = "Hippo.folderSizes.automaticRemote"
    public static var isAutomaticForRemote: Bool {
        get { UserDefaults.standard.bool(forKey: remoteAutomaticKey) }
        set { UserDefaults.standard.set(newValue, forKey: remoteAutomaticKey) }
    }

    /// True for folders on a network volume (SMB, AFP, NFS, WebDAV) and for
    /// cloud folders (iCloud Drive, and File Provider ones like OneDrive,
    /// Dropbox or Google Drive under ~/Library/CloudStorage).
    public static func isNetworkOrCloud(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for cloud in ["/Library/CloudStorage/", "/Library/Mobile Documents/"] {
            if path.hasPrefix(home + cloud) || path + "/" == home + cloud { return true }
        }
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey])
        if values?.volumeIsLocal == false { return true }
        if values?.isUbiquitousItem == true { return true }
        return false
    }

    static func sizeSync(of folder: URL, cancel: CancelFlag? = nil) -> Int64? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return nil
        }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            if cancel?.isCancelled == true { return nil }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true {
                if values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
