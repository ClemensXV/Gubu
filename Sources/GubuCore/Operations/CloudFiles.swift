import Foundation

/// Downloading cloud files and removing their local copies, for iCloud
/// Drive and the folders file-provider clients keep (OneDrive, Google
/// Drive, Dropbox under ~/Library/CloudStorage), as Finder's Download Now
/// and Remove Download do. The sync client does the work in the background.
public enum CloudFiles {
    /// Whether `url` lies in iCloud Drive or a CloudStorage folder.
    public static func isInCloudFolder(_ url: URL, home: String = NSHomeDirectory()) -> Bool {
        let path = url.standardizedFileURL.path
        let roots = [
            home + "/Library/Mobile Documents/",
            home + "/Library/CloudStorage/"
        ]
        return roots.contains { path.hasPrefix($0) }
    }

    /// Whether the system syncs `url` with a cloud service.
    public static func isCloudItem(_ url: URL) -> Bool {
        guard isInCloudFolder(url) else { return false }
        return (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
    }

    /// Whether only a placeholder of `url` is on this Mac.
    public static func isCloudOnly(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true else { return false }
        return values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    /// Asks the sync client to download the items (folders with everything
    /// in them). Returns the items it refused, with the reason.
    public static func download(_ urls: [URL]) -> [(URL, Error)] {
        var failures: [(URL, Error)] = []
        for url in urls {
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    // Folders: ask for every item inside too; some clients
                    // only fetch the folder's own listing otherwise.
                    let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
                    while let child = enumerator?.nextObject() as? URL {
                        try? FileManager.default.startDownloadingUbiquitousItem(at: child)
                    }
                }
            } catch {
                failures.append((url, error))
            }
        }
        return failures
    }

    /// Removes the local copies; the items stay in the cloud and show as
    /// cloud-only. Returns the items that could not be evicted, such as
    /// files still syncing or open in an app.
    public static func removeDownloads(_ urls: [URL]) -> [(URL, Error)] {
        var failures: [(URL, Error)] = []
        for url in urls {
            do {
                try FileManager.default.evictUbiquitousItem(at: url)
            } catch {
                failures.append((url, error))
            }
        }
        return failures
    }
}
