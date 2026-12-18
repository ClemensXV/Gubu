import Foundation

/// Local-disk provider built on `FileManager`.
///
/// Listing reads a fixed, small set of resource keys in a single call so the
/// cost per directory stays flat. Heavy work happens off the main actor
/// because the methods are `async` and the type is `Sendable`.
public struct LocalFileProvider: FileProvider {
    public let identifier = "local"
    public let displayName: String

    /// `FileManager.default` is not `Sendable`, so it is fetched on demand
    /// rather than stored.
    private var manager: FileManager { .default }

    public init(displayName: String = "Macintosh HD") {
        self.displayName = displayName
    }

    private static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isHiddenKey,
        .isPackageKey,
        .isAliasFileKey,
        .fileSizeKey,
        .totalFileAllocatedSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .addedToDirectoryDateKey,
        .typeIdentifierKey,
        .fileResourceIdentifierKey,
        .volumeIdentifierKey,
        .tagNamesKey
    ]

    private static let permissionBits: [UInt16: Character] = [
        0o400: "r", 0o200: "w", 0o100: "x",
        0o040: "r", 0o020: "w", 0o010: "x",
        0o004: "r", 0o002: "w", 0o001: "x"
    ]

    public func list(_ directory: URL, options: ListOptions) async throws -> [FileItem] {
        var isDir: ObjCBool = false
        guard manager.fileExists(atPath: directory.path, isDirectory: &isDir) else {
            throw FileProviderError.notFound(directory)
        }
        guard isDir.boolValue else {
            throw FileProviderError.notADirectory(directory)
        }

        if let fast = Self.bulkList(directory, showHidden: options.showHidden) {
            return fast
        }

        let entries: [URL]
        do {
            entries = try manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Self.resourceKeys,
                options: options.showHidden ? [] : [.skipsHiddenFiles]
            )
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain,
               error.code == NSFileReadNoPermissionError {
                throw FileProviderError.permissionDenied(directory)
            }
            throw FileProviderError.ioFailure(directory, underlying: error.localizedDescription)
        }

        return entries.compactMap { Self.makeItem(from: $0) }
    }

    /// The listing as `list` returned it before the bulk reader: one metadata
    /// lookup per file. Kept for volumes that cannot answer in bulk, and so
    /// tests can check that both ways agree.
    public func listOneByOne(_ directory: URL, options: ListOptions) throws -> [FileItem] {
        try manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Self.resourceKeys,
            options: options.showHidden ? [] : [.skipsHiddenFiles]
        ).compactMap { Self.makeItem(from: $0) }
    }

    // MARK: - Bulk listing

    /// What all entries of one kind share: files with the same extension have
    /// the same type, so the system is asked once per extension instead of
    /// once per file.
    private struct EntryClass: Hashable {
        var isDirectory: Bool
        var fileExtension: String
        /// Folders: the Finder's bundle bit. Files: any execute bit.
        var marked: Bool
    }

    private struct ClassTraits: Sendable {
        var typeIdentifier: String?
        var isPackage: Bool
    }

    private final class ClassCache: @unchecked Sendable {
        private let lock = NSLock()
        private var traits: [EntryClass: ClassTraits] = [:]

        static func lookUp(_ url: URL) -> ClassTraits? {
            guard let values = try? url.resourceValues(forKeys: [.typeIdentifierKey, .isPackageKey]) else {
                return nil
            }
            return ClassTraits(typeIdentifier: values.typeIdentifier, isPackage: values.isPackage ?? false)
        }

        func traits(for key: EntryClass, example url: URL) -> ClassTraits? {
            lock.lock()
            if let known = traits[key] {
                lock.unlock()
                return known
            }
            lock.unlock()
            guard let found = Self.lookUp(url) else { return nil }
            lock.lock()
            traits[key] = found
            lock.unlock()
            return found
        }
    }

    /// Reads the folder in bulk and builds the items on all cores. Nil when
    /// the volume cannot answer in bulk or the folder cannot be opened; the
    /// caller then lists the slow way, which also reports the error.
    private static func bulkList(_ directory: URL, showHidden: Bool) -> [FileItem]? {
        // A folder reached through a link of its own is left to the plain
        // listing, which has always decided what happens then.
        var own = stat()
        guard lstat(directory.path, &own) == 0, own.st_mode & S_IFMT == S_IFDIR,
              let listing = try? BulkDirectoryReader.entries(atPath: directory.path) else { return nil }
        let entries = listing.entries
        let device = listing.device
        // Items are named by the folder's real path, as the system lists them.
        let directoryPath = listing.resolvedPath
        let prefix = directoryPath.hasSuffix("/") ? directoryPath : directoryPath + "/"
        // Folders of the system volume can stand for folders of the data
        // volume (/Applications, /usr/local, …); what the bulk read says about
        // them describes the wrong one, so they are looked up one by one.
        var root = stat()
        let onSystemVolume = stat("/", &root) == 0 && root.st_dev == device
        let inCloud = CloudFiles.isInCloudFolder(directory)
        // Per listing, so types that change while the app runs (an app is
        // installed) are picked up by the next one.
        let cache = ClassCache()

        let chunkSize = 2048
        let chunkCount = (entries.count + chunkSize - 1) / chunkSize
        guard chunkCount > 0 else { return [] }
        let chunks = UnsafeMutablePointer<[FileItem]>.allocate(capacity: chunkCount)
        chunks.initialize(repeating: [], count: chunkCount)
        defer {
            chunks.deinitialize(count: chunkCount)
            chunks.deallocate()
        }
        // Each iteration writes only its own slot.
        nonisolated(unsafe) let slots = chunks

        entries.withUnsafeBufferPointer { all in
            nonisolated(unsafe) let all = all
            DispatchQueue.concurrentPerform(iterations: chunkCount) { index in
                let start = index * chunkSize
                let end = min(start + chunkSize, all.count)
                var items: [FileItem] = []
                items.reserveCapacity(end - start)
                for position in start..<end {
                    if let item = makeItem(from: all[position], prefix: prefix, device: device,
                                           inCloud: inCloud, showHidden: showHidden,
                                           foldersOneByOne: onSystemVolume, cache: cache) {
                        items.append(item)
                    }
                }
                slots[index] = items
            }
        }

        var result: [FileItem] = []
        result.reserveCapacity(entries.count)
        for index in 0..<chunkCount {
            result.append(contentsOf: chunks[index])
        }
        return result
    }

    private static func makeItem(
        from entry: BulkDirectoryReader.Entry,
        prefix: String,
        device: dev_t,
        inCloud: Bool,
        showHidden: Bool,
        foldersOneByOne: Bool,
        cache: ClassCache
    ) -> FileItem? {
        let name = entry.name
        let isHidden = name.hasPrefix(".")
            || entry.flags & UInt32(UF_HIDDEN) != 0
            || entry.finderFlags & BulkDirectoryReader.finderIsInvisible != 0
        if isHidden, !showHidden { return nil }

        let isDirectory = entry.isDirectory
        let path = prefix + name
        let url = URL(fileURLWithPath: path, isDirectory: isDirectory)

        // Links, aliases, mount points and special files are rare and have
        // rules of their own: they are looked up one by one.
        guard isDirectory ? !foldersOneByOne : entry.isRegular,
              entry.finderFlags & BulkDirectoryReader.finderIsAlias == 0,
              entry.device == device,
              let mode = entry.mode,
              let modified = entry.modified else {
            return makeItem(from: url)
        }

        let key = EntryClass(
            isDirectory: isDirectory,
            fileExtension: fileExtension(of: name),
            marked: isDirectory
                ? entry.finderFlags & BulkDirectoryReader.finderHasBundle != 0
                : mode & 0o111 != 0
        )
        // Names with a leading dot follow no rule the extension gives away
        // (.DS_Store has a type of its own, .gitconfig is plain data).
        guard let traits = name.hasPrefix(".") ? ClassCache.lookUp(url) : cache.traits(for: key, example: url) else {
            return makeItem(from: url)
        }

        return FileItem(
            url: url,
            name: name,
            isDirectory: isDirectory,
            isSymlink: false,
            isHidden: isHidden,
            isPackage: traits.isPackage,
            isAlias: false,
            size: isDirectory ? nil : entry.dataLength,
            modified: modified,
            created: entry.created,
            added: entry.added,
            contentTypeIdentifier: traits.typeIdentifier,
            permissions: String(mode & 0o777, radix: 8),
            owner: nil,
            tags: entry.mayHaveExtendedAttributes ? FileTags.tags(atPath: path) : [],
            isCloudOnly: inCloud && CloudFiles.isCloudOnly(url)
        )
    }

    /// Lowercased extension, empty for names like `.profile` or `Makefile`.
    private static func fileExtension(of name: String) -> String {
        guard let dot = name.utf8.lastIndex(of: UInt8(ascii: ".")),
              dot != name.utf8.startIndex else { return "" }
        let rest = name[name.utf8.index(after: dot)...]
        return rest.isEmpty ? "" : rest.lowercased()
    }

    public func metadata(for url: URL) async throws -> FileItem {
        guard let item = Self.makeItem(from: url) else {
            throw FileProviderError.notFound(url)
        }
        return item
    }

    /// Synchronous metadata snapshot for callers that already have a URL
    /// (search results, drag previews) and do not want a task hop per item.
    public func item(at url: URL) -> FileItem? {
        Self.makeItem(from: url)
    }

    public func createDirectory(at url: URL) async throws {
        do {
            try manager.createDirectory(at: url, withIntermediateDirectories: false)
        } catch let error as NSError {
            throw Self.map(error, url: url)
        }
    }

    public func move(_ source: URL, to destination: URL) async throws {
        do {
            try manager.moveItem(at: source, to: destination)
        } catch let error as NSError {
            throw Self.map(error, url: source)
        }
    }

    public func copy(_ source: URL, to destination: URL) async throws {
        do {
            try manager.copyItem(at: source, to: destination)
        } catch let error as NSError {
            throw Self.map(error, url: source)
        }
    }

    public func delete(_ url: URL) async throws {
        do {
            try manager.removeItem(at: url)
        } catch let error as NSError {
            throw Self.map(error, url: url)
        }
    }

    @discardableResult
    public func trash(_ url: URL) async throws -> URL {
        var resulting: NSURL?
        do {
            try manager.trashItem(at: url, resultingItemURL: &resulting)
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain, error.code == NSFeatureUnsupportedError {
                throw FileProviderError.noTrash(url)
            }
            throw Self.map(error, url: url)
        }
        return (resulting as URL?) ?? url
    }

    public func isDirectory(_ url: URL) async -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    /// False when the volume of `url` has no Trash, as far as the system
    /// can tell beforehand. `trash` still finds out for sure.
    public static func volumeHasTrash(for url: URL) -> Bool {
        (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)) != nil
    }

    // MARK: - Helpers

    private static func makeItem(from url: URL) -> FileItem? {
        guard let values = try? url.resourceValues(forKeys: Set(resourceKeys)) else {
            return nil
        }
        let isDirectory = values.isDirectory ?? false
        let isPackage = values.isPackage ?? false
        let size = values.fileSize.map(Int64.init)
        let permissions = Self.permissions(of: url)

        return FileItem(
            url: url,
            name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
            isDirectory: isDirectory,
            isSymlink: values.isSymbolicLink ?? false,
            isHidden: values.isHidden ?? false,
            isPackage: isPackage,
            isAlias: values.isAliasFile ?? false,
            size: isDirectory ? nil : size,
            modified: values.contentModificationDate,
            created: values.creationDate,
            added: values.addedToDirectoryDate,
            contentTypeIdentifier: values.typeIdentifier,
            permissions: permissions,
            owner: nil,
            // Only tagged files pay for reading the attribute (for the colors).
            tags: (values.tagNames ?? []).isEmpty ? [] : FileTags.tags(of: url),
            // Asked separately and only in cloud folders: for other files the
            // download status makes the whole lookup fail.
            isCloudOnly: CloudFiles.isInCloudFolder(url) && CloudFiles.isCloudOnly(url)
        )
    }

    /// Permission bits from `stat(2)`.
    ///
    /// Deliberately not `FileManager.attributesOfItem`: that enumerates every
    /// extended attribute with `getxattr`, which can block for seconds on
    /// dataless files (iCloud Drive, cloud-synced folders) and made a listing
    /// appear to hang. `stat` answers instantly and is what the mode column
    /// needs.
    private static func permissions(of url: URL) -> String? {
        var info = stat()
        guard url.path.withCString({ stat($0, &info) }) == 0 else { return nil }
        return String(info.st_mode & 0o777, radix: 8)
    }

    private static func map(_ error: NSError, url: URL) -> FileProviderError {
        switch error.code {
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
            return .notFound(url)
        case NSFileWriteFileExistsError:
            return .alreadyExists(url)
        case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
            return .permissionDenied(url)
        default:
            return .ioFailure(url, underlying: error.localizedDescription)
        }
    }
}
