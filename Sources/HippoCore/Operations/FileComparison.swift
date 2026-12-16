import Foundation

/// Line-by-line comparison of two files for the side-by-side Compare Files
/// window. Text is diffed with Swift's `CollectionDifference` (Myers);
/// files that are not text are compared byte for byte.
public enum FileComparison {
    /// Files above this size are not diffed line by line.
    public static let maximumTextSize = 8 * 1024 * 1024

    public enum RowKind: Equatable, Sendable {
        case same
        /// Present on both sides but different.
        case changed
        /// Only on the left.
        case removed
        /// Only on the right.
        case added
    }

    /// One aligned row: either side may be empty when the line exists only
    /// on the other side.
    public struct Row: Equatable, Sendable {
        public let kind: RowKind
        public let leftNumber: Int?
        public let leftText: String?
        public let rightNumber: Int?
        public let rightText: String?
    }

    public struct Summary: Equatable, Sendable {
        public var changed = 0
        public var removed = 0
        public var added = 0
        public var isIdentical: Bool { changed == 0 && removed == 0 && added == 0 }
    }

    public enum Result: Equatable, Sendable {
        case text(rows: [Row], summary: Summary)
        /// Not text, or too large to diff line by line.
        case binary(identical: Bool, leftSize: Int, rightSize: Int)
    }

    public static func compare(left: URL, right: URL) throws -> Result {
        let leftData = try Data(contentsOf: left, options: .mappedIfSafe)
        let rightData = try Data(contentsOf: right, options: .mappedIfSafe)
        guard leftData.count <= maximumTextSize, rightData.count <= maximumTextSize,
              let leftText = decodeText(leftData),
              let rightText = decodeText(rightData) else {
            return .binary(identical: leftData == rightData, leftSize: leftData.count, rightSize: rightData.count)
        }
        let rows = rows(left: lines(of: leftText), right: lines(of: rightText))
        return .text(rows: rows, summary: summarize(rows))
    }

    /// Text if the data is UTF-8 (or Latin-1 without control bytes) and
    /// contains no NUL byte, which marks binary files.
    static func decodeText(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        if data.contains(0) { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    /// Splits on any line ending; a final newline does not add an empty line.
    public static func lines(of text: String) -> [String] {
        var result: [String] = []
        text.enumerateLines { line, _ in result.append(line) }
        return result
    }

    /// Aligns two line lists. A run of removals directly followed by a run of
    /// insertions is paired up as changed lines, the way side-by-side diff
    /// tools show an edited block.
    public static func rows(left: [String], right: [String]) -> [Row] {
        let difference = right.difference(from: left)
        var removedOffsets = Set<Int>()
        var insertedOffsets = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removedOffsets.insert(offset)
            case .insert(let offset, _, _): insertedOffsets.insert(offset)
            }
        }

        var rows: [Row] = []
        var leftIndex = 0
        var rightIndex = 0
        while leftIndex < left.count || rightIndex < right.count {
            var removed: [Int] = []
            while leftIndex < left.count, removedOffsets.contains(leftIndex) {
                removed.append(leftIndex)
                leftIndex += 1
            }
            var inserted: [Int] = []
            while rightIndex < right.count, insertedOffsets.contains(rightIndex) {
                inserted.append(rightIndex)
                rightIndex += 1
            }

            if removed.isEmpty, inserted.isEmpty {
                // Unchanged line on both sides.
                guard leftIndex < left.count, rightIndex < right.count else { break }
                rows.append(Row(kind: .same, leftNumber: leftIndex + 1, leftText: left[leftIndex],
                                rightNumber: rightIndex + 1, rightText: right[rightIndex]))
                leftIndex += 1
                rightIndex += 1
                continue
            }

            let paired = min(removed.count, inserted.count)
            for index in 0..<paired {
                let l = removed[index]
                let r = inserted[index]
                rows.append(Row(kind: .changed, leftNumber: l + 1, leftText: left[l], rightNumber: r + 1, rightText: right[r]))
            }
            for l in removed.dropFirst(paired) {
                rows.append(Row(kind: .removed, leftNumber: l + 1, leftText: left[l], rightNumber: nil, rightText: nil))
            }
            for r in inserted.dropFirst(paired) {
                rows.append(Row(kind: .added, leftNumber: nil, leftText: nil, rightNumber: r + 1, rightText: right[r]))
            }
        }
        return rows
    }

    /// The part of a changed line that actually differs, found by trimming
    /// the common prefix and suffix (the approach of git's diff-highlight,
    /// which diff-so-fancy uses). Returns character offsets into each line;
    /// an empty range means that side only lost or gained text.
    public static func changedSpans(old: String, new: String) -> (old: Range<Int>, new: Range<Int>) {
        let oldChars = Array(old)
        let newChars = Array(new)
        var prefix = 0
        while prefix < oldChars.count, prefix < newChars.count, oldChars[prefix] == newChars[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < oldChars.count - prefix, suffix < newChars.count - prefix,
              oldChars[oldChars.count - 1 - suffix] == newChars[newChars.count - 1 - suffix] {
            suffix += 1
        }
        return (prefix..<(oldChars.count - suffix), prefix..<(newChars.count - suffix))
    }

    public static func summarize(_ rows: [Row]) -> Summary {
        var summary = Summary()
        for row in rows {
            switch row.kind {
            case .same: break
            case .changed: summary.changed += 1
            case .removed: summary.removed += 1
            case .added: summary.added += 1
            }
        }
        return summary
    }
}
