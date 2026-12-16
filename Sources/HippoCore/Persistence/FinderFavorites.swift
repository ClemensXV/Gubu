import Foundation

/// Reads the folders in the Finder sidebar's Favorites section, for a one-time
/// import into Hippo's own favorites.
///
/// macOS keeps that list in a keyed archive under
/// `~/Library/Application Support/com.apple.sharedfilelist/`. There is no
/// public API for it any more and the folder is protected, so reading it needs
/// Full Disk Access. The format is undocumented: an `items` array whose entries
/// carry a `Bookmark` (bookmark data for the item). If Apple changes it, the
/// import reports that it found nothing instead of guessing.
public enum FinderFavorites {
    public enum ImportError: Error, Equatable {
        /// The protected folder could not be read: Full Disk Access is missing.
        case permissionDenied
        /// No favorites file was found.
        case notFound
        /// The file exists but is not in the expected format.
        case unreadable
    }

    /// Candidate files, newest format first.
    public static var candidateFiles: [URL] {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.sharedfilelist", isDirectory: true)
        return ["sfl3", "sfl2"].map {
            base.appendingPathComponent("com.apple.LSSharedFileList.FavoriteItems.\($0)")
        }
    }

    /// Folders in the Finder's Favorites, in sidebar order.
    public static func load() throws -> [URL] {
        var sawPermissionError = false
        for file in candidateFiles {
            do {
                let data = try Data(contentsOf: file)
                return try folderURLs(fromArchive: data)
            } catch let error as ImportError {
                throw error
            } catch {
                let nsError = error as NSError
                if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError {
                    sawPermissionError = true
                } else if let posix = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
                          posix.domain == NSPOSIXErrorDomain,
                          posix.code == Int(EPERM) || posix.code == Int(EACCES) {
                    sawPermissionError = true
                }
            }
        }
        throw sawPermissionError ? ImportError.permissionDenied : ImportError.notFound
    }

    /// Decodes the keyed archive and resolves each item's bookmark. Items that
    /// are not existing local folders (AirDrop, Recents, network places,
    /// missing folders) are skipped.
    public static func folderURLs(fromArchive data: Data) throws -> [URL] {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            throw ImportError.unreadable
        }
        unarchiver.requiresSecureCoding = false
        defer { unarchiver.finishDecoding() }
        guard let root = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSDictionary,
              let items = root["items"] as? [NSDictionary] else {
            throw ImportError.unreadable
        }

        var urls: [URL] = []
        for item in items {
            guard let bookmark = item["Bookmark"] as? Data else { continue }
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), url.isFileURL else { continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let standardized = url.standardizedFileURL
            if !urls.contains(standardized) {
                urls.append(standardized)
            }
        }
        return urls
    }

    /// Adds folders that are not in the tree yet to the Favorites group
    /// (created if missing). Returns the new tree and how many were added.
    public static func merge(_ urls: [URL], into favorites: [Favorite]) -> (favorites: [Favorite], added: Int) {
        var known = Set<String>()
        func collect(_ list: [Favorite]) {
            for favorite in list {
                if let path = favorite.path { known.insert(normalized(path)) }
                collect(favorite.children ?? [])
            }
        }
        collect(favorites)

        let newEntries = urls.compactMap { url -> Favorite? in
            let path = normalized(url.path)
            guard known.insert(path).inserted else { return nil }
            return Favorite(name: FileManager.default.displayName(atPath: path), path: path, symbol: "folder")
        }
        guard !newEntries.isEmpty else { return (favorites, 0) }

        var result = favorites
        if let index = result.firstIndex(where: { $0.kind == .group && $0.name == "Favorites" })
            ?? result.firstIndex(where: { $0.kind == .group }) {
            result[index].children = (result[index].children ?? []) + newEntries
        } else {
            result.insert(Favorite(kind: .group, name: "Favorites", symbol: "star", children: newEntries), at: 0)
        }
        return (result, newEntries.count)
    }

    private static func normalized(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        return standardized.count > 1 && standardized.hasSuffix("/") ? String(standardized.dropLast()) : standardized
    }
}
