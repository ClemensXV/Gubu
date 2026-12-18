import Foundation

/// Reads a whole directory with `getattrlistbulk(2)`: names and the common
/// attributes of every entry come back in a few system calls, instead of
/// several calls per file. This is what makes a 100 000-file folder open
/// quickly.
enum BulkDirectoryReader {
    /// One directory entry as the file system reports it.
    struct Entry {
        var name: String
        /// `VREG`, `VDIR`, `VLNK`, … (`vtype`).
        var type: UInt32
        var created: Date?
        var modified: Date?
        var added: Date?
        /// Finder flags from the entry's FinderInfo (`kIsAlias`, …).
        var finderFlags: UInt16
        /// Permission bits (`st_mode & 0o7777`); nil when not reported.
        var mode: UInt32?
        /// BSD flags (`UF_HIDDEN`, …).
        var flags: UInt32
        var device: Int32?
        /// Logical size of the data fork; nil for directories.
        var dataLength: Int64?
        /// False only when the file system says the entry has no extended
        /// attributes at all (APFS does); then there are no tags to read.
        var mayHaveExtendedAttributes = true

        var isDirectory: Bool { type == UInt32(VDIR.rawValue) }
        var isSymlink: Bool { type == UInt32(VLNK.rawValue) }
        var isRegular: Bool { type == UInt32(VREG.rawValue) }
    }

    static let finderIsAlias: UInt16 = 0x8000
    static let finderIsInvisible: UInt16 = 0x4000
    static let finderHasBundle: UInt16 = 0x2000

    struct Unsupported: Error {}

    /// Every entry of `path`, in the file system's order. Throws
    /// `Unsupported` when the volume cannot answer in bulk (some network
    /// file systems); the caller then reads the folder the slow way.
    /// Other failures are thrown as `POSIXError`.
    /// `resolvedPath` is the folder's real path, links in it followed, as
    /// the system names it; `device` the volume it is on.
    struct Listing {
        var entries: [Entry]
        var resolvedPath: String
        var device: dev_t
    }

    static func entries(atPath path: String) throws -> Listing {
        do {
            return try entries(atPath: path, extended: true)
        } catch is Unsupported {
            // Without the extended flags, which only some volumes know.
            return try entries(atPath: path, extended: false)
        }
    }

    private static func entries(atPath path: String, extended: Bool) throws -> Listing {
        let fd = open(path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }

        var info = stat()
        var resolved = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fstat(fd, &info) == 0, fcntl(fd, F_GETPATH, &resolved) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_DEVID)
            | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_CRTIME)
            | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FNDRINFO)
            | attrgroup_t(ATTR_CMN_ACCESSMASK)
            | attrgroup_t(ATTR_CMN_FLAGS)
            | attrgroup_t(ATTR_CMN_ADDEDTIME)
        list.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        if extended {
            list.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        }
        let options = extended ? UInt64(FSOPT_ATTR_CMN_EXTENDED) : 0

        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var result: [Entry] = []
        while true {
            let count = getattrlistbulk(fd, &list, buffer, bufferSize, options)
            if count == 0 { break }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                if code == ENOTSUP || code == EINVAL { throw Unsupported() }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            result.reserveCapacity(result.count + Int(count))
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(record.loadUnaligned(as: UInt32.self))
                if let entry = parse(record, extended: extended) {
                    result.append(entry)
                }
                record += length
            }
        }
        return Listing(entries: result, resolvedPath: resolved.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }, device: info.st_dev)
    }

    /// Reads one record. Attributes are packed in the order of their bits,
    /// and only those named in the returned set are present.
    private static func parse(_ record: UnsafeRawPointer, extended: Bool) -> Entry? {
        var cursor = record + MemoryLayout<UInt32>.size
        let returned = cursor.loadUnaligned(as: attribute_set_t.self)
        cursor += MemoryLayout<attribute_set_t>.size
        let common = returned.commonattr

        func has(_ bit: Int32) -> Bool { common & attrgroup_t(bit) != 0 }
        func time() -> Date {
            let spec = cursor.loadUnaligned(as: timespec.self)
            cursor += MemoryLayout<timespec>.size
            // The same arithmetic Foundation uses, so both ways of listing
            // give the same date to the last bit.
            return Date(timeIntervalSinceReferenceDate: TimeInterval(spec.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate + 1.0e-9 * TimeInterval(spec.tv_nsec))
        }

        if common & attrgroup_t(ATTR_CMN_ERROR) != 0 {
            let code = cursor.loadUnaligned(as: UInt32.self)
            cursor += MemoryLayout<UInt32>.size
            // The entry's attributes could not be read; its name still can.
            _ = code
        }

        guard has(ATTR_CMN_NAME) else { return nil }
        let reference = cursor.loadUnaligned(as: attrreference_t.self)
        let nameStart = cursor + Int(reference.attr_dataoffset)
        let name = String(cString: nameStart.assumingMemoryBound(to: CChar.self))
        cursor += MemoryLayout<attrreference_t>.size

        var entry = Entry(name: name, type: 0, finderFlags: 0, flags: 0)

        if has(ATTR_CMN_DEVID) {
            entry.device = cursor.loadUnaligned(as: Int32.self)
            cursor += MemoryLayout<Int32>.size
        }
        if has(ATTR_CMN_OBJTYPE) {
            entry.type = cursor.loadUnaligned(as: UInt32.self)
            cursor += MemoryLayout<UInt32>.size
        }
        if has(ATTR_CMN_CRTIME) { entry.created = time() }
        if has(ATTR_CMN_MODTIME) { entry.modified = time() }
        if has(ATTR_CMN_FNDRINFO) {
            // Finder flags sit at byte 8 of both FileInfo and FolderInfo,
            // big-endian.
            let high = UInt16((cursor + 8).load(as: UInt8.self))
            let low = UInt16((cursor + 9).load(as: UInt8.self))
            entry.finderFlags = high << 8 | low
            cursor += 32
        }
        if has(ATTR_CMN_ACCESSMASK) {
            entry.mode = cursor.loadUnaligned(as: UInt32.self)
            cursor += MemoryLayout<UInt32>.size
        }
        if has(ATTR_CMN_FLAGS) {
            entry.flags = cursor.loadUnaligned(as: UInt32.self)
            cursor += MemoryLayout<UInt32>.size
        }
        if has(ATTR_CMN_ADDEDTIME) { entry.added = time() }
        if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
            entry.dataLength = cursor.loadUnaligned(as: Int64.self)
            cursor += MemoryLayout<Int64>.size
        }
        if extended, returned.forkattr & attrgroup_t(ATTR_CMNEXT_EXT_FLAGS) != 0 {
            let flags = cursor.loadUnaligned(as: UInt64.self)
            entry.mayHaveExtendedAttributes = flags & UInt64(EF_NO_XATTRS) == 0
        }
        return entry
    }
}
