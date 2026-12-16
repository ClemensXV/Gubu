import Foundation

/// JSON and XML made readable for the preview: indented, in the file's own
/// order (keys are not sorted).
public enum StructuredText {
    public enum Kind: Sendable { case json, xml }

    public static func kind(for url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "json", "geojson", "jsonc", "webmanifest", "har": return .json
        case "xml", "plist", "svg", "xsd", "xsl", "xslt", "rss", "atom", "xhtml", "gpx", "kml", "csproj", "storyboard", "xib": return .xml
        default: return nil
        }
    }

    public static func format(_ text: String, as kind: Kind) -> String? {
        switch kind {
        case .json: return json(text)
        case .xml: return xml(text)
        }
    }

    /// Re-indents JSON with two spaces; nil when it isn't valid JSON.
    public static func json(_ text: String) -> String? {
        guard let data = text.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else { return nil }
        var out = ""
        out.reserveCapacity(text.utf8.count + text.utf8.count / 4)
        var depth = 0
        var inString = false
        var escaped = false
        var chars = Array(text)
        var index = 0
        func newline() { out.append("\n"); out.append(String(repeating: "  ", count: depth)) }
        while index < chars.count {
            let char = chars[index]
            defer { index += 1 }
            if inString {
                out.append(char)
                if escaped { escaped = false } else if char == "\\" { escaped = true } else if char == "\"" { inString = false }
                continue
            }
            switch char {
            case "\"":
                inString = true
                out.append(char)
            case "{", "[":
                // Keep empty containers on one line.
                var next = index + 1
                while next < chars.count, chars[next].isWhitespace { next += 1 }
                let closer: Character = char == "{" ? "}" : "]"
                if next < chars.count, chars[next] == closer {
                    out.append(char); out.append(closer)
                    index = next
                } else {
                    out.append(char)
                    depth += 1
                    newline()
                }
            case "}", "]":
                depth = max(depth - 1, 0)
                newline()
                out.append(char)
            case ",":
                out.append(char)
                newline()
            case ":":
                out.append(": ")
            case _ where char.isWhitespace:
                break
            default:
                out.append(char)
            }
        }
        chars = []
        return out
    }

    /// Re-indents XML; nil when it isn't well-formed.
    public static func xml(_ text: String) -> String? {
        guard let document = try? XMLDocument(xmlString: text, options: [.nodePreserveCDATA, .nodePreserveEmptyElements]) else { return nil }
        return document.xmlString(options: [.nodePrettyPrint, .nodePreserveCDATA, .nodePreserveEmptyElements])
    }
}
