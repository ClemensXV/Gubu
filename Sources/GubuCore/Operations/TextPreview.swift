import Foundation

/// Reads a file for the text viewer: decides whether it is text, decodes it
/// and collects the numbers shown in the viewer's status line.
public enum TextPreview {
    /// Files above this size are not loaded as text.
    public static let maximumSize = 16 * 1024 * 1024

    public struct Document: Equatable, Sendable {
        public let text: String
        public let encodingName: String
        public let byteCount: Int
        public let lineCount: Int
        public let characterCount: Int
        public let wordCount: Int
        public let isMarkdown: Bool
    }

    public enum Result: Equatable, Sendable {
        case text(Document)
        case binary(byteCount: Int)
        case tooLarge(byteCount: Int)
    }

    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx"]

    public static func isMarkdown(_ url: URL) -> Bool {
        markdownExtensions.contains(url.pathExtension.lowercased())
    }

    public static func load(_ url: URL) throws -> Result {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > maximumSize { return .tooLarge(byteCount: size) }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return document(from: data, markdown: isMarkdown(url))
    }

    public static func document(from data: Data, markdown: Bool) -> Result {
        guard let (text, encoding) = decode(data) else { return .binary(byteCount: data.count) }
        return .text(Document(
            text: text,
            encodingName: encoding,
            byteCount: data.count,
            lineCount: lineCount(of: text),
            characterCount: text.count,
            wordCount: wordCount(of: text),
            isMarkdown: markdown
        ))
    }

    /// UTF-8 (with or without BOM), UTF-16 with BOM, or Latin-1. Data with a
    /// NUL byte and no UTF-16 BOM counts as binary.
    static func decode(_ data: Data) -> (String, String)? {
        if data.isEmpty { return ("", "UTF-8") }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16).map { ($0, "UTF-16") }
        }
        if data.contains(0) { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let text = String(data: data.dropFirst(3), encoding: .utf8) {
            return (text, "UTF-8")
        }
        if let text = String(data: data, encoding: .utf8) { return (text, "UTF-8") }
        return String(data: data, encoding: .isoLatin1).map { ($0, "ISO Latin 1") }
    }

    /// Lines as an editor numbers them: empty text has one line, and a final
    /// line break starts a new, empty line.
    public static func lineCount(of text: String) -> Int {
        var count = 1
        var previousWasCR = false
        for unit in text.utf8 {
            if unit == 0x0A {
                if !previousWasCR { count += 1 }
                previousWasCR = false
            } else if unit == 0x0D {
                count += 1
                previousWasCR = true
            } else {
                previousWasCR = false
            }
        }
        return count
    }

    public static func wordCount(of text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }
}
