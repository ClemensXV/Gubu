import Foundation

/// The folders the user opened most recently, newest first, across all tabs
/// and launches (Go › Recent Folders).
public struct RecentFolders {
    public static let storageKey = "Hippo.recentFolders"
    public static let limit = 20
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var paths: [String] {
        defaults.stringArray(forKey: Self.storageKey) ?? []
    }

    /// Puts `path` first. The home folder and "/" are left out: they are
    /// one key away anyway and would crowd the list.
    public func add(_ path: String, home: String = NSHomeDirectory()) {
        let path = (path as NSString).standardizingPath
        guard path != "/", path != home else { return }
        var list = paths.filter { $0 != path }
        list.insert(path, at: 0)
        defaults.set(Array(list.prefix(Self.limit)), forKey: Self.storageKey)
    }

    /// The stored folders that still exist.
    public func existing(fileManager: FileManager = .default) -> [String] {
        paths.filter { path in
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    public func clear() {
        defaults.removeObject(forKey: Self.storageKey)
    }
}
