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

    /// Finder names its color tags in the language of the Mac that set them,
    /// so the same color is stored as "Red", "Rot", "Rouge", …. Names per
    /// color number, in Finder's languages; the system's own names are added
    /// at runtime by `colorNames(for:extra:)`.
    static let colorNamesByColor: [Int: [String]] = [
        6: ["Red", "Rot", "Rouge", "Rojo", "Rosso", "Rood", "Vermelho", "Röd", "Rød", "Punainen", "Czerwony", "Červená", "Piros", "Красный", "Kırmızı", "レッド", "红色", "紅色", "빨간색"],
        7: ["Orange", "Naranja", "Arancione", "Oranje", "Laranja", "Oransje", "Oranssi", "Pomarańczowy", "Oranžová", "Narancs", "Оранжевый", "Turuncu", "オレンジ", "橙色", "주황색"],
        5: ["Yellow", "Gelb", "Jaune", "Amarillo", "Giallo", "Geel", "Amarelo", "Gul", "Keltainen", "Żółty", "Žlutá", "Sárga", "Жёлтый", "Желтый", "Sarı", "イエロー", "黄色", "노란색"],
        2: ["Green", "Grün", "Vert", "Verde", "Groen", "Grön", "Grøn", "Grønn", "Vihreä", "Zielony", "Zelená", "Zöld", "Зелёный", "Зеленый", "Yeşil", "グリーン", "绿色", "綠色", "초록색"],
        4: ["Blue", "Blau", "Bleu", "Azul", "Blu", "Blauw", "Blå", "Sininen", "Niebieski", "Modrá", "Kék", "Синий", "Mavi", "ブルー", "蓝色", "藍色", "파란색"],
        3: ["Purple", "Lila", "Violet", "Morado", "Viola", "Paars", "Roxo", "Lilla", "Violetti", "Fioletowy", "Fialová", "Lila", "Фиолетовый", "Mor", "パープル", "紫色", "보라색"],
        1: ["Gray", "Grey", "Grau", "Gris", "Grigio", "Grijs", "Cinza", "Cinzento", "Grå", "Harmaa", "Szary", "Šedá", "Szürke", "Серый", "Gri", "グレイ", "グレー", "灰色", "회색"]
    ]

    /// Every name a color tag can be stored under: the known translations,
    /// plus names the system or Finder use right now (`extra`).
    public static func colorNames(for color: Int, extra: [String] = []) -> [String] {
        var seen = Set<String>()
        return ((colorNamesByColor[color] ?? []) + extra)
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Whether a tag is one of Finder's color tags, in any language.
    public static func isColorTag(_ tag: FileTag, extra: [Int: [String]] = [:]) -> Bool {
        let color = tag.color != 0 ? tag.color : (colorNamesByColor.first { $0.value.contains { $0.caseInsensitiveCompare(tag.name) == .orderedSame } }?.key ?? 0)
        guard color != 0 else { return false }
        return colorNames(for: color, extra: extra[color] ?? []).contains { $0.caseInsensitiveCompare(tag.name) == .orderedSame }
    }

    /// Every tag on files Spotlight knows about (at most `limit` files read),
    /// for listing the user's own tags.
    public static func tagsInUse(limit: Int = 20_000) -> [FileTag] {
        let urls = (try? spotlight(["-0", "kMDItemUserTags == *"])) ?? []
        var seen = Set<String>()
        var result: [FileTag] = []
        for url in urls.prefix(limit) {
            for tag in tags(of: url) where seen.insert(tag.name.lowercased()).inserted {
                result.append(tag)
            }
        }
        return result
    }

    public static func tags(of url: URL) -> [FileTag] {
        tags(atPath: url.path)
    }

    /// Tags of the file at `path`. Untagged files, nearly all of them, cost
    /// one cheap call: the names of a file's attributes are listed several
    /// times faster than the system answers "no such attribute".
    public static func tags(atPath path: String) -> [FileTag] {
        guard hasTagAttribute(path),
              let data = readAttribute(path),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else {
            return []
        }
        return list.map(parse)
    }

    private static let attributeBytes = Array(attribute.utf8)

    /// Whether the file's attribute names include the tags attribute. True
    /// as well when the names cannot be listed, so the attribute is then
    /// asked for directly.
    private static func hasTagAttribute(_ path: String) -> Bool {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4096) { buffer -> Bool in
            let length = listxattr(path, buffer.baseAddress, buffer.count, XATTR_NOFOLLOW)
            if length == 0 { return false }
            guard length > 0 else { return errno != ENOENT }
            // Names are packed one after another, each ending in a zero byte.
            var start = 0
            let wanted = attributeBytes
            while start < length {
                var end = start
                while end < length, buffer[end] != 0 { end += 1 }
                if end - start == wanted.count {
                    var same = true
                    for offset in 0..<wanted.count where UInt8(bitPattern: buffer[start + offset]) != wanted[offset] {
                        same = false
                        break
                    }
                    if same { return true }
                }
                start = end + 1
            }
            return false
        }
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
    /// Two tags are the same when their names match, or when both are the
    /// same color tag in different languages ("Purple" and "Lila").
    public static func same(_ a: FileTag, _ b: FileTag) -> Bool {
        if a.name.caseInsensitiveCompare(b.name) == .orderedSame { return true }
        guard isColorTag(a), isColorTag(b) else { return false }
        return colorNumber(of: a) == colorNumber(of: b)
    }

    private static func colorNumber(of tag: FileTag) -> Int {
        tag.color != 0 ? tag.color : (colorNamesByColor.first { $0.value.contains { $0.caseInsensitiveCompare(tag.name) == .orderedSame } }?.key ?? 0)
    }

    public static func toggle(_ tag: FileTag, on urls: [URL]) throws {
        let current = urls.map { tags(of: $0) }
        let allHave = current.allSatisfy { list in list.contains { same($0, tag) } }
        for (url, list) in zip(urls, current) {
            var updated = list.filter { !same($0, tag) }
            if !allHave { updated.append(tag) }
            try setTags(updated, on: url)
        }
    }

    /// Adds the tag to every file that lacks it; files that have it keep it
    /// (dropping files on a tag in the sidebar, as in Finder).
    public static func add(_ tag: FileTag, to urls: [URL]) throws {
        for url in urls {
            let list = tags(of: url)
            guard !list.contains(where: { same($0, tag) }) else { continue }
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

    private static func readAttribute(_ path: String) -> Data? {
        let size = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }

    /// Files carrying a tag, found through Spotlight.
    public static func files(taggedWith name: String) throws -> [URL] {
        try files(taggedWithAny: [name])
    }

    /// Files carrying any of these tag names (one color in several languages).
    public static func files(taggedWithAny names: [String]) throws -> [URL] {
        let terms = names.map { name -> String in
            let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "kMDItemUserTags == \"\(escaped)\"c"
        }
        guard !terms.isEmpty else { return [] }
        var seen = Set<String>()
        return try spotlight(["-0", terms.joined(separator: " || ")]).filter { seen.insert($0.path).inserted }
    }

    private static func spotlight(_ arguments: [String]) throws -> [URL] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }.map { URL(fileURLWithPath: $0) }
    }
}
