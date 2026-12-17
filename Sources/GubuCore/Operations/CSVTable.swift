import Foundation

/// A delimited text table (CSV, TSV, …) for the preview: rows of fields,
/// with the separator worked out from the text itself.
public struct CSVTable: Equatable, Sendable {
    public let rows: [[String]]
    public let delimiter: Character

    /// The widest row, so short rows can be padded.
    public var columnCount: Int { rows.map(\.count).max() ?? 0 }

    /// Name of the separator for the status line.
    public var delimiterName: String {
        switch delimiter {
        case ";": return NSLocalizedString("semicolon", comment: "CSV separator name")
        case ",": return NSLocalizedString("comma", comment: "CSV separator name")
        case "\t": return NSLocalizedString("tab", comment: "CSV separator name")
        case "|": return NSLocalizedString("pipe", comment: "CSV separator name")
        default: return String(delimiter)
        }
    }

    public static let extensions: Set<String> = ["csv", "tsv", "tab", "psv"]

    public static func isTable(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Parses text with the given separator, or the one that fits best.
    public init(text: String, delimiter: Character? = nil, maxRows: Int = 10_000) {
        let chosen = delimiter ?? Self.detectDelimiter(in: text)
        self.delimiter = chosen
        self.rows = Self.parse(text, delimiter: chosen, maxRows: maxRows)
    }

    /// The candidate that splits the first lines into the same number of
    /// fields most often, preferring more fields; comma when nothing fits.
    public static func detectDelimiter(in text: String) -> Character {
        let sample = String(text.prefix(64_000))
        var best: (delimiter: Character, score: Int) = (",", 0)
        for candidate: Character in [";", ",", "\t", "|"] {
            let counts = parse(sample, delimiter: candidate, maxRows: 30).map(\.count)
            guard let first = counts.first, first > 1 else { continue }
            // Rows agreeing with the most common width, weighted by the width.
            var frequency: [Int: Int] = [:]
            counts.forEach { frequency[$0, default: 0] += 1 }
            guard let (width, agreeing) = frequency.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }),
                  width > 1 else { continue }
            let score = agreeing * 100 + width
            if score > best.score { best = (candidate, score) }
        }
        return best.delimiter
    }

    /// RFC 4180 style: quoted fields may hold separators, line breaks and
    /// doubled quotes. Blank lines are skipped.
    static func parse(_ text: String, delimiter: Character, maxRows: Int) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var fieldStarted = false
        var iterator = text.makeIterator()
        var pending: Character? = nil

        func endRow() {
            row.append(field)
            if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
            row = []
            field = ""
            fieldStarted = false
        }

        while rows.count < maxRows, let char = pending ?? iterator.next() {
            pending = nil
            if inQuotes {
                if char == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { field.append("\"") } else { inQuotes = false; pending = next }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(char)
                }
                continue
            }
            switch char {
            case "\"" where !fieldStarted:
                inQuotes = true
                fieldStarted = true
            case delimiter:
                row.append(field)
                field = ""
                fieldStarted = false
            case "\n", "\r\n", "\r":
                endRow()
            default:
                field.append(char)
                fieldStarted = true
            }
        }
        if rows.count < maxRows, !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}
