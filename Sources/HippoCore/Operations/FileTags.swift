import Foundation

/// A Finder tag: a name and one of Finder's colors.
public struct FileTag: Hashable, Sendable {
    /// Finder's color numbers: 0 none, 1 gray, 2 green, 3 purple, 4 blue,
    /// 5 yellow, 6 red, 7 orange.
    public let name: String
    public let color: Int

    public init(name: String, color: Int) {
        self.name = name
        self.color = (0...7).contains(color) ? color : 0
    }
}

/// Reads and writes Finder tags the way Finder stores them: the
/// `com.apple.metadata:_kMDItemUserTags` extended attribute, a binary
/// property list of "Name\nColor" strings. Spotlight indexes it, and Finder
/// shows the same tags and colors.
public enum FileTags {
    static let attribute = "com.apple.metadata:_kMDItemUserTags"

    /// The seven color tags Finder offers, in Finder's menu order, with their
    /// English names (Finder shows them translated but stores what it was given).
    public static let standard: [FileTag] = [
        FileTag(name: "Red", color: 6),
        FileTag(name: "Orange", color: 7),
        FileTag(name: "Yellow", color: 5),
        FileTag(name: "Green", color: 2),
        FileTag(name: "Blue", color: 4),
        FileTag(name: "Purple", color: 3),
        FileTag(name: "Gray", color: 1)
    ]

    public static func tags(of url: URL) -> [FileTag] {
        guard let data = readAttribute(url),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else {
            return []
        }
        return list.map(parse)
    }

    public static func setTags(_ tags: [FileTag], on url: URL) throws {
        var seen = Set<String>()
        let unique = tags.filter { seen.insert($0.name.lowercased()).inserted }
        if unique.isEmpty {
            let result = url.path.withCString { removexattr($0, attribute, XATTR_NOFOLLOW) }
            if result != 0, errno != ENOATTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return
        }
        let strings = unique.map { $0.color == 0 ? $0.name : "\($0.name)\n\($0.color)" }
        let data = try PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0)
        let result = data.withUnsafeBytes { buffer in
            url.path.withCString { setxattr($0, attribute, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW) }
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Adds the tag to every file that lacks it, or removes it from all of
    /// them when they all have it already (like Finder's tag menu).
    public static func toggle(_ tag: FileTag, on urls: [URL]) throws {
        let current = urls.map { tags(of: $0) }
        let allHave = current.allSatisfy { list in list.contains { $0.name.caseInsensitiveCompare(tag.name) == .orderedSame } }
        for (url, list) in zip(urls, current) {
            var updated = list.filter { $0.name.caseInsensitiveCompare(tag.name) != .orderedSame }
            if !allHave { updated.append(tag) }
            try setTags(updated, on: url)
        }
    }

    /// Adds the tag to every file that lacks it; files that have it keep it
    /// (dropping files on a tag in the sidebar, as in Finder).
    public static func add(_ tag: FileTag, to urls: [URL]) throws {
        for url in urls {
            let list = tags(of: url)
            guard !list.contains(where: { $0.name.caseInsensitiveCompare(tag.name) == .orderedSame }) else { continue }
            try setTags(list + [tag], on: url)
        }
    }

    public static func removeAll(from urls: [URL]) throws {
        for url in urls { try setTags([], on: url) }
    }

    /// Every tag used on these files.
    public static func union(of urls: [URL]) -> [FileTag] {
        var seen = Set<String>()
        return urls.flatMap { tags(of: $0) }.filter { seen.insert($0.name.lowercased()).inserted }
    }

    public static func parse(_ string: String) -> FileTag {
        let parts = string.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let name = String(parts.first ?? "")
        let color = parts.count > 1 ? Int(parts[1]) ?? 0 : (standard.first { $0.name == name }?.color ?? 0)
        return FileTag(name: name, color: color)
    }

    private static func readAttribute(_ url: URL) -> Data? {
        url.path.withCString { path -> Data? in
            let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return nil }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
            return read == size ? data : nil
        }
    }

    /// Files carrying a tag, found through Spotlight.
    public static func files(taggedWith name: String) throws -> [URL] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        process.arguments = ["-0", "kMDItemUserTags == \"\(escaped)\"c"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }.map { URL(fileURLWithPath: $0) }
    }
}
