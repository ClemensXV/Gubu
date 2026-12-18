import CoreServices
import Foundation

/// The files used last, as Finder's Recents lists them: documents, pictures,
/// music, archives and the like that Spotlight saw opened, newest first.
public enum RecentFiles {
    /// Finder's own query for Recents (its "myDocuments" saved search):
    /// anything with a last-used date that is content, an Office document or
    /// an archive. Folders, apps and system files are none of these.
    public static let query = #"(kMDItemLastUsedDate = "*") && ((kMDItemContentTypeTree = public.content) || (kMDItemContentTypeTree = "com.microsoft.*"cdw) || (kMDItemContentTypeTree = public.archive))"#

    /// How many files the list shows at most.
    public static let limit = 200

    public struct Entry: Equatable, Sendable {
        public let path: String
        public let lastUsed: Date

        public init(path: String, lastUsed: Date) {
            self.path = path
            self.lastUsed = lastUsed
        }
    }

    /// The user's recent files in the home folder, newest first. Empty when
    /// Spotlight is off or finds nothing: Recents is then an empty list, not
    /// an error. Blocks while Spotlight answers; never on the main thread.
    public static func find(limit: Int = limit) -> [Entry] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let mdQuery = MDQueryCreate(kCFAllocatorDefault, query as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(mdQuery, [home] as CFArray, 0)
        guard MDQueryExecute(mdQuery, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var entries: [Entry] = []
        for index in 0..<MDQueryGetResultCount(mdQuery) {
            guard let raw = MDQueryGetResultAtIndex(mdQuery, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  let used = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date else { continue }
            entries.append(Entry(path: path, lastUsed: used))
        }
        return newestFirst(entries, home: home, limit: limit)
    }

    /// Keeps the user's own files (`isUserFile`), each once, the most
    /// recently used first, at most `limit` of them.
    public static func newestFirst(_ entries: [Entry], home: String, limit: Int = limit) -> [Entry] {
        var newest: [String: Entry] = [:]
        for entry in entries where isUserFile(entry.path, home: home) {
            if let known = newest[entry.path], known.lastUsed >= entry.lastUsed { continue }
            newest[entry.path] = entry
        }
        let sorted = newest.values.sorted {
            $0.lastUsed != $1.lastUsed ? $0.lastUsed > $1.lastUsed : $0.path < $1.path
        }
        return Array(sorted.prefix(max(limit, 0)))
    }

    /// A file of the user's, as Finder's "user files only" means it: inside
    /// the home folder, not hidden and not in its Library, except for the
    /// cloud drives that live there (iCloud Drive, File Provider clouds).
    public static func isUserFile(_ path: String, home: String) -> Bool {
        let base = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard path.hasPrefix(base + "/") else { return false }
        let relative = path.dropFirst(base.count + 1)
        let components = relative.split(separator: "/")
        guard !components.contains(where: { $0.hasPrefix(".") }) else { return false }
        if components.first == "Library" {
            return components.count > 2 && (components[1] == "Mobile Documents" || components[1] == "CloudStorage")
        }
        return true
    }
}
