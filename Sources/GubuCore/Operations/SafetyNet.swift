import Foundation
import CoreServices

/// Safety Net: a folder tree kept as an APFS clone before each command typed
/// into a Gubu terminal, so the command can be taken back with Undo.
///
/// A clone shares its data blocks with the original, so taking one costs
/// almost nothing and only the parts a command later changes take up space.
/// Clones only work within one APFS volume, which is why Safety Net is only
/// offered for folders on local APFS volumes.
///
/// This type holds the file-system work: whether a folder can be protected,
/// taking and deleting clones, telling whether a folder changed since a
/// clone, and putting a folder back to a clone. The app decides when.
public enum SafetyNet {
    /// The most files and folders a protected folder may hold, subfolders
    /// included. Larger trees take too long to clone and to compare on each
    /// Enter.
    public static let itemLimit = 20_000

    /// Below this much free space on a volume, the oldest snapshots on it
    /// are deleted.
    public static let lowSpaceThreshold: Int64 = 5 * 1_024 * 1_024 * 1_024

    /// Why a folder cannot be protected.
    public enum Refusal: Error, Equatable, LocalizedError {
        case notAFolder
        /// A network volume (SMB, AFP, NFS, WebDAV, SFTP).
        case notLocal
        /// iCloud Drive or a File Provider folder (Dropbox, OneDrive …).
        case cloud
        /// A local volume with another file system; the name is the
        /// file system's ("hfs", "exfat" …).
        case notAPFS(String)
        /// More than `itemLimit` items.
        case tooManyItems(Int)
        /// No place for the snapshots on the folder's volume.
        case noSnapshotPlace

        public var errorDescription: String? {
            switch self {
            case .notAFolder:
                return NSLocalizedString("Safety Net only protects folders on this Mac.", comment: "Safety Net refusal")
            case .notLocal:
                return NSLocalizedString("The folder is on a network or server volume. Safety Net keeps its snapshots as APFS clones on the same disk, which only works for folders on this Mac.", comment: "Safety Net refusal")
            case .cloud:
                return NSLocalizedString("The folder is synced by a cloud service (iCloud Drive, Dropbox, OneDrive …). Putting it back to a snapshot would fight with the sync, so Safety Net is not offered there.", comment: "Safety Net refusal")
            case .notAPFS(let type):
                return String(format: NSLocalizedString("The folder is on a volume formatted as %@. Safety Net keeps its snapshots as APFS clones, which need a volume formatted as APFS.", comment: "Safety Net refusal; %@ is a file system name such as hfs or exfat"), type)
            case .tooManyItems(let limit):
                return String(format: NSLocalizedString("The folder holds more than %@ files and folders, subfolders included. Taking a snapshot before every command would make the terminal wait too long. Protect a smaller folder instead.", comment: "Safety Net refusal; %@ is a formatted number"), NumberFormatter.localizedString(from: NSNumber(value: limit), number: .decimal))
            case .noSnapshotPlace:
                return NSLocalizedString("Gubu found no place on the folder's volume to keep its snapshots.", comment: "Safety Net refusal")
            }
        }
    }

    // MARK: - Whether a folder can be protected

    /// The quick checks (where the folder is, its file system), without
    /// counting its items. Cheap enough for every navigation.
    public static func volumeRefusal(for folder: URL) -> Refusal? {
        var isDirectory: ObjCBool = false
        guard folder.isFileURL,
              FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return .notAFolder }
        if CloudFiles.isInCloudFolder(folder) || CloudFiles.isInCloudFolder(folder.resolvingSymlinksInPath()) {
            return .cloud
        }
        let values = try? folder.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey])
        if values?.isUbiquitousItem == true { return .cloud }
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { return .notAFolder }
        let type = withUnsafeBytes(of: info.f_fstypename) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let local = (values?.volumeIsLocal ?? true) && (info.f_flags & UInt32(MNT_LOCAL)) != 0
        return fileSystemRefusal(type: type, isLocal: local)
    }

    /// The file-system rule on its own: local APFS only.
    public static func fileSystemRefusal(type: String, isLocal: Bool) -> Refusal? {
        guard isLocal else { return .notLocal }
        return type.lowercased() == "apfs" ? nil : .notAPFS(type)
    }

    /// Every check, item count included. Walks the tree (stops after
    /// `limit` items), so not for the main thread with big folders.
    public static func refusal(for folder: URL, limit: Int = itemLimit) -> Refusal? {
        if let refusal = volumeRefusal(for: folder) { return refusal }
        if itemCount(of: folder, upTo: limit) > limit { return .tooManyItems(limit) }
        return nil
    }

    /// How many files and folders are below `folder`, counting no further
    /// than `limit + 1`.
    public static func itemCount(of folder: URL, upTo limit: Int) -> Int {
        var count = 0
        let path = strdup(folder.path)
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOSTAT | FTS_NOCHDIR, nil) else { return 0 }
        defer { fts_close(fts) }
        while let entry = fts_read(fts) {
            let info = Int32(entry.pointee.fts_info)
            // Folders are counted once, on the way in; the root not at all.
            if info == FTS_DP || entry.pointee.fts_level == 0 { continue }
            count += 1
            if count > limit { break }
        }
        return count
    }

    // MARK: - Comparing

    /// What is compared of one item: enough to see a rename, an edit, a new
    /// or a deleted file, without reading contents.
    struct Entry: Equatable {
        var kind: mode_t
        var mode: mode_t
        var size: off_t
        var modified: timespec
        var link: String?

        static func == (lhs: Entry, rhs: Entry) -> Bool {
            lhs.kind == rhs.kind && lhs.mode == rhs.mode && lhs.size == rhs.size
                && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
                && lhs.link == rhs.link
        }
    }

    /// Every item below `root` by relative path. Git's own folder is left
    /// out: Git rewrites its index on every `git status` (Gubu's included),
    /// which is not a change anyone wants to undo on its own.
    static func manifest(of root: URL) -> [String: Entry] {
        var result: [String: Entry] = [:]
        let rootPath = root.path
        let path = strdup(rootPath)
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return result }
        defer { fts_close(fts) }
        let prefix = rootPath.hasSuffix("/") ? rootPath.count : rootPath.count + 1
        while let entry = fts_read(fts) {
            let info = Int32(entry.pointee.fts_info)
            if info == FTS_DP || entry.pointee.fts_level == 0 { continue }
            let full = String(cString: entry.pointee.fts_path)
            if (full as NSString).lastPathComponent == ".git" {
                fts_set(fts, entry, FTS_SKIP)
                result[String(full.dropFirst(prefix))] = Entry(kind: S_IFDIR, mode: 0, size: 0, modified: timespec(), link: nil)
                continue
            }
            guard let stat = entry.pointee.fts_statp?.pointee else { continue }
            let kind = stat.st_mode & S_IFMT
            var item = Entry(kind: kind, mode: stat.st_mode & 0o7777, size: 0, modified: timespec(), link: nil)
            switch kind {
            case S_IFREG:
                item.size = stat.st_size
                item.modified = stat.st_mtimespec
            case S_IFLNK:
                item.link = try? FileManager.default.destinationOfSymbolicLink(atPath: full)
            default:
                break
            }
            result[String(full.dropFirst(prefix))] = item
        }
        return result
    }

    /// Whether `folder` differs from the snapshot tree `snapshot`: an item
    /// added, deleted, renamed, edited or with other permissions. Changes
    /// inside `.git` folders alone do not count.
    public static func differs(_ folder: URL, from snapshot: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: folder.path) else { return true }
        return manifest(of: folder) != manifest(of: snapshot)
    }

    // MARK: - Putting a folder back

    /// Makes `folder` the same as the snapshot tree `snapshot`: items that
    /// are not in the snapshot are deleted, missing or changed ones are
    /// cloned back from it. Folders that are in both stay the same folders
    /// (a shell standing in one keeps standing in it); unchanged files are
    /// left alone.
    public static func restore(_ folder: URL, from snapshot: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if !fm.fileExists(atPath: folder.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try sync(from: snapshot.path, to: folder.path)
        var info = stat()
        if lstat(snapshot.path, &info) == 0 { chmod(folder.path, info.st_mode & 0o7777) }
    }

    private static func sync(from source: String, to destination: String) throws {
        let fm = FileManager.default
        let wanted = try fm.contentsOfDirectory(atPath: source)
        let wantedSet = Set(wanted)
        for name in (try? fm.contentsOfDirectory(atPath: destination)) ?? [] where !wantedSet.contains(name) {
            try fm.removeItem(atPath: destination + "/" + name)
        }
        for name in wanted {
            let from = source + "/" + name
            let to = destination + "/" + name
            var old = stat()
            guard lstat(from, &old) == 0 else { continue }
            var now = stat()
            if lstat(to, &now) == 0 {
                let oldKind = old.st_mode & S_IFMT
                let nowKind = now.st_mode & S_IFMT
                if oldKind == S_IFDIR, nowKind == S_IFDIR {
                    // Write access first, so the folder's contents can change.
                    if now.st_mode & S_IWUSR == 0 { chmod(to, (now.st_mode | S_IWUSR | S_IXUSR) & 0o7777) }
                    try sync(from: from, to: to)
                    if (old.st_mode & 0o7777) != (now.st_mode & 0o7777) || now.st_mode & S_IWUSR == 0 {
                        chmod(to, old.st_mode & 0o7777)
                    }
                    continue
                }
                if oldKind == S_IFREG, nowKind == S_IFREG,
                   old.st_size == now.st_size, old.st_mode == now.st_mode,
                   old.st_mtimespec.tv_sec == now.st_mtimespec.tv_sec,
                   old.st_mtimespec.tv_nsec == now.st_mtimespec.tv_nsec,
                   old.st_birthtimespec.tv_sec == now.st_birthtimespec.tv_sec,
                   old.st_birthtimespec.tv_nsec == now.st_birthtimespec.tv_nsec {
                    continue
                }
                if oldKind == S_IFLNK, nowKind == S_IFLNK,
                   (try? fm.destinationOfSymbolicLink(atPath: from)) == (try? fm.destinationOfSymbolicLink(atPath: to)) {
                    continue
                }
                try fm.removeItem(atPath: to)
            }
            guard clonefile(from, to, UInt32(CLONE_NOFOLLOW)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    // MARK: - Disk space

    /// Free space on the volume of `url`, as the system offers it for
    /// important files.
    public static func availableSpace(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// The event number FSEvents is at now; a watcher started from it sees
    /// every change made after this moment.
    public static var currentEventID: UInt64 { FSEventsGetCurrentEventId() }
}

/// One clone of a folder tree, kept on the same volume in a folder of its
/// own outside the protected folder. Each one is noted in the user
/// defaults until it is deleted, so what a crash leaves behind is removed at
/// the next start (`deleteLeftovers`).
public final class SafetyNetSnapshot: @unchecked Sendable {
    /// The folder that was cloned.
    public let folder: URL
    /// The folder of our own that holds the clone.
    public let container: URL
    /// The cloned tree.
    public var tree: URL { container.appendingPathComponent("tree", isDirectory: true) }
    public let created = Date()

    private static let registryKey = "Gubu.safetyNet.snapshots"
    private static let registryLock = NSLock()

    private init(folder: URL, container: URL) {
        self.folder = folder
        self.container = container
    }

    /// Clones `folder` (its whole tree) into a new place on its volume.
    public static func take(of folder: URL) throws -> SafetyNetSnapshot {
        let fm = FileManager.default
        let container: URL
        do {
            container = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        } catch {
            throw SafetyNet.Refusal.noSnapshotPlace
        }
        // The clone must stay on the folder's volume, and never inside it.
        let volumes = try? [folder, container].map { try $0.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
        let inside = container.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
        guard let volumes, volumes[0] != nil, volumes[0] == volumes[1], !inside else {
            try? fm.removeItem(at: container)
            throw SafetyNet.Refusal.noSnapshotPlace
        }
        let snapshot = SafetyNetSnapshot(folder: folder, container: container)
        register(container.path, add: true)
        guard clonefile(folder.path, snapshot.tree.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
            let code = errno
            snapshot.delete()
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return snapshot
    }

    /// Removes the clone. Safe to call more than once.
    public func delete() {
        try? FileManager.default.removeItem(at: container)
        Self.register(container.path, add: false)
    }

    /// Removes every snapshot a previous run left behind.
    public static func deleteLeftovers() {
        for path in claimLeftovers() { try? FileManager.default.removeItem(atPath: path) }
    }

    /// The folders of every snapshot noted so far, taken off the list, to be
    /// deleted by the caller (at start, off the main thread).
    public static func claimLeftovers() -> [String] {
        registryLock.lock()
        defer { registryLock.unlock() }
        let paths = UserDefaults.standard.stringArray(forKey: registryKey) ?? []
        UserDefaults.standard.removeObject(forKey: registryKey)
        return paths
    }

    private static func register(_ path: String, add: Bool) {
        registryLock.lock()
        defer { registryLock.unlock() }
        var paths = UserDefaults.standard.stringArray(forKey: registryKey) ?? []
        if add { paths.append(path) } else { paths.removeAll { $0 == path } }
        UserDefaults.standard.set(paths, forKey: registryKey)
    }
}

/// Tells once that something changed below a folder after a given moment
/// (an FSEvents event number). Changes inside `.git` folders are ignored.
/// The callback runs on a background queue.
public final class SafetyNetChangeWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "dev.gubu.safetynet.events", qos: .utility)
    private let onChange: @Sendable () -> Void

    public init(folder: URL, since eventID: UInt64, onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, count, eventPaths, eventFlags, _ in
                guard let info, count > 0 else { return }
                let watcher = Unmanaged<SafetyNetChangeWatcher>.fromOpaque(info).takeUnretainedValue()
                let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
                let historyDone = FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)
                for index in 0..<min(count, paths.count) where eventFlags[index] & historyDone == 0 {
                    if !SafetyNetChangeWatcher.isGitInternal(paths[index]) {
                        watcher.onChange()
                        return
                    }
                }
            },
            &context,
            [folder.standardizedFileURL.resolvingSymlinksInPath().path] as CFArray,
            FSEventStreamEventId(eventID),
            0.3,
            FSEventStreamCreateFlags(flags)
        ) else { return }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit { stop() }

    /// Stops watching; no callback comes after this returns.
    public func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // Wait for a callback that may be running right now.
        queue.sync {}
    }

    static func isGitInternal(_ path: String) -> Bool {
        path.contains("/.git/") || path.hasSuffix("/.git")
    }
}
