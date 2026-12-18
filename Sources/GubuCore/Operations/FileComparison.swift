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

    /// Reads a file for merging: nil when it is not text or too large to
    /// diff line by line.
    public static func loadText(_ url: URL) throws -> TextFile? {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumTextSize, let decoded = decode(data) else { return nil }
        return TextFile(text: decoded.text, encoding: decoded.encoding, byteOrderMark: decoded.byteOrderMark)
    }

    /// Text if the data is UTF-8 (or Latin-1 without control bytes) and
    /// contains no NUL byte, which marks binary files.
    static func decodeText(_ data: Data) -> String? {
        decode(data)?.text
    }

    /// The text of a file with how it was stored, so it can be written back
    /// the same way. A UTF-8 byte order mark is kept apart from the text.
    static func decode(_ data: Data) -> (text: String, encoding: String.Encoding, byteOrderMark: Bool)? {
        if data.isEmpty { return ("", .utf8, false) }
        if data.contains(0) { return nil }
        let mark = data.starts(with: [0xEF, 0xBB, 0xBF])
        let body = mark ? data.dropFirst(3) : data[...]
        if let text = String(data: body, encoding: .utf8) { return (text, .utf8, mark) }
        if mark { return nil }
        return String(data: data, encoding: .isoLatin1).map { ($0, .isoLatin1, false) }
    }

    /// Splits on \n, \r\n and \r; a final newline does not add an empty line.
    public static func lines(of text: String) -> [String] {
        TextFile(text: text).lines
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

// MARK: - Merging

/// A text file as lines, with what is needed to write it back unchanged:
/// each line's own line ending, the encoding and a byte order mark.
public struct TextFile: Equatable, Sendable {
    public private(set) var lines: [String]
    /// The line ending after each line: "\n", "\r\n" or "\r", and "" for a
    /// last line without one.
    public private(set) var endings: [String]
    public let encoding: String.Encoding
    public let byteOrderMark: Bool

    public init(text: String, encoding: String.Encoding = .utf8, byteOrderMark: Bool = false) {
        self.encoding = encoding
        self.byteOrderMark = byteOrderMark
        var lines: [String] = []
        var endings: [String] = []
        // Line breaks are ASCII, so the UTF-8 view finds them quickly, and
        // every break is also a character boundary.
        let utf8 = text.utf8
        var start = utf8.startIndex
        var index = start
        while index < utf8.endIndex {
            let byte = utf8[index]
            guard byte == 0x0A || byte == 0x0D else {
                index = utf8.index(after: index)
                continue
            }
            var next = utf8.index(after: index)
            var ending = byte == 0x0A ? "\n" : "\r"
            if byte == 0x0D, next < utf8.endIndex, utf8[next] == 0x0A {
                ending = "\r\n"
                next = utf8.index(after: next)
            }
            lines.append(String(text[start..<index]))
            endings.append(ending)
            start = next
            index = next
        }
        if start < utf8.endIndex {
            lines.append(String(text[start...]))
            endings.append("")
        }
        self.lines = lines
        self.endings = endings
    }

    /// The same lines, to be written in another encoding (e.g. UTF-8 for
    /// a Latin-1 file that got characters Latin-1 can't store).
    public func converted(to encoding: String.Encoding) -> TextFile {
        var result = TextFile(text: "", encoding: encoding, byteOrderMark: false)
        result.lines = lines
        result.endings = endings
        return result
    }

    /// The text as it would be written, line endings included.
    public var text: String {
        var result = ""
        for (line, ending) in zip(lines, endings) {
            result += line
            result += ending
        }
        return result
    }

    /// The bytes to write: the text in the file's encoding.
    public func data() throws -> Data {
        guard let body = text.data(using: encoding) else {
            throw FileComparison.SaveError.notEncodable
        }
        return byteOrderMark ? Data([0xEF, 0xBB, 0xBF]) + body : body
    }

    /// The line ending most lines use; "\n" for a file without any.
    public var lineEnding: String {
        var counts: [String: Int] = [:]
        for ending in endings where !ending.isEmpty { counts[ending, default: 0] += 1 }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key ?? "\n"
    }

    /// The last line ends with a line break.
    public var endsWithNewline: Bool {
        !(endings.last?.isEmpty ?? true)
    }

    /// Replaces a range of lines. New lines get the file's usual line
    /// ending, and the file keeps whether it ends with a line break; an
    /// empty file takes that from `emptyEndsWithNewline` (the other file).
    public mutating func replaceLines(_ range: Range<Int>, with newLines: [String], emptyEndsWithNewline: Bool) {
        let finalBreak = lines.isEmpty ? emptyEndsWithNewline : endsWithNewline
        let ending = lineEnding
        lines.replaceSubrange(range, with: newLines)
        endings.replaceSubrange(range, with: Array(repeating: ending, count: newLines.count))
        // A line that was last without a break may no longer be last.
        for index in endings.indices.dropLast() where endings[index].isEmpty {
            endings[index] = ending
        }
        if let last = endings.indices.last {
            if !finalBreak {
                endings[last] = ""
            } else if endings[last].isEmpty {
                endings[last] = ending
            }
        }
    }
}

extension FileComparison {
    /// One block of differences: rows next to each other that are not the
    /// same, with the lines they cover in each file (0-based). A block that
    /// exists only on one side has an empty range on the other, placed where
    /// its lines would go.
    public struct Hunk: Equatable, Sendable {
        public let rows: Range<Int>
        public let left: Range<Int>
        public let right: Range<Int>
    }

    public static func hunks(in rows: [Row]) -> [Hunk] {
        var result: [Hunk] = []
        var leftLine = 0
        var rightLine = 0
        var index = 0
        while index < rows.count {
            if rows[index].kind == .same {
                leftLine += 1
                rightLine += 1
                index += 1
                continue
            }
            let startRow = index
            let startLeft = leftLine
            let startRight = rightLine
            while index < rows.count, rows[index].kind != .same {
                if rows[index].leftNumber != nil { leftLine += 1 }
                if rows[index].rightNumber != nil { rightLine += 1 }
                index += 1
            }
            result.append(Hunk(rows: startRow..<index, left: startLeft..<leftLine, right: startRight..<rightLine))
        }
        return result
    }

    public enum Side: Sendable {
        case left
        case right

        public var other: Side { self == .left ? .right : .left }
    }

    /// The target file after copying one block into it from the other file.
    public static func copying(_ hunk: Hunk, to target: Side, left: TextFile, right: TextFile) -> TextFile {
        switch target {
        case .right:
            var result = right
            result.replaceLines(hunk.right, with: Array(left.lines[hunk.left]), emptyEndsWithNewline: left.endsWithNewline)
            return result
        case .left:
            var result = left
            result.replaceLines(hunk.left, with: Array(right.lines[hunk.right]), emptyEndsWithNewline: right.endsWithNewline)
            return result
        }
    }

    public enum SaveError: LocalizedError, Equatable {
        /// The text has characters the file's encoding (Latin-1) can't hold.
        case notEncodable
        /// Another app changed the file since it was read.
        case changedOnDisk

        public var errorDescription: String? {
            switch self {
            case .notEncodable:
                return NSLocalizedString("The text contains characters that the file’s encoding can’t store.", comment: "Compare save error")
            case .changedOnDisk:
                return NSLocalizedString("The file was changed by another app after it was compared.", comment: "Compare save error")
            }
        }
    }

    /// The file can be written: it, its folder and its volume allow it.
    public static func isWritable(_ url: URL) -> Bool {
        let target = url.resolvingSymlinksInPath()
        let manager = FileManager.default
        if (try? target.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true { return false }
        return manager.isWritableFile(atPath: target.path)
            && manager.isWritableFile(atPath: target.deletingLastPathComponent().path)
    }

    public static func modificationDate(of url: URL) -> Date? {
        try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Writes a merged file atomically: into a temporary file on the same
    /// volume, which then replaces the original and takes over its
    /// permissions, dates of creation, tags and other metadata. A link is
    /// followed, so the file it points to changes, not the link. With an
    /// expected date, a file another app changed since is left alone.
    public static func save(_ file: TextFile, to url: URL, expectedModificationDate: Date? = nil) throws {
        try write(file.data(), to: url, expectedModificationDate: expectedModificationDate)
    }

    /// Replaces a file's contents atomically, keeping its metadata, as
    /// `save` does; also how a save is undone (the earlier bytes go back).
    /// With an expected date, a file another app changed since is left alone.
    public static func write(_ data: Data, to url: URL, expectedModificationDate: Date? = nil) throws {
        let target = url.resolvingSymlinksInPath()
        if let expectedModificationDate, let current = modificationDate(of: target),
           abs(current.timeIntervalSince(expectedModificationDate)) > 0.001 {
            throw SaveError.changedOnDisk
        }
        let manager = FileManager.default
        let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? manager.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent(target.lastPathComponent)
        try data.write(to: temporary)
        _ = try manager.replaceItemAt(target, withItemAt: temporary)
    }
}

/// Copying blocks between two compared files, line block by line block,
/// with undo and redo. Changes stay in memory until a side is saved.
public struct FileMerge: Sendable {
    public typealias Side = FileComparison.Side

    public private(set) var left: TextFile
    public private(set) var right: TextFile
    public private(set) var rows: [FileComparison.Row] = []
    public private(set) var hunks: [FileComparison.Hunk] = []
    private var savedLeft: TextFile
    private var savedRight: TextFile

    private struct Edit: Sendable {
        let side: Side
        let before: TextFile
        let after: TextFile
    }
    private var undoStack: [Edit] = []
    private var redoStack: [Edit] = []

    public init(left: TextFile, right: TextFile) {
        self.left = left
        self.right = right
        savedLeft = left
        savedRight = right
        recompute()
    }

    public var summary: FileComparison.Summary { FileComparison.summarize(rows) }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func file(_ side: Side) -> TextFile {
        side == .left ? left : right
    }

    /// The side differs from what was read or last saved.
    public func isModified(_ side: Side) -> Bool {
        side == .left ? left != savedLeft : right != savedRight
    }

    public var hasChanges: Bool { isModified(.left) || isModified(.right) }

    /// The side was written: its current text is the saved one now.
    public mutating func markSaved(_ side: Side) {
        if side == .left { savedLeft = left } else { savedRight = right }
    }

    /// What the file on disk holds now, after a save was undone or redone:
    /// the side counts as modified when its text differs from it.
    public mutating func setSaved(_ file: TextFile, on side: Side) {
        if side == .left { savedLeft = file } else { savedRight = file }
    }

    /// What was last read or saved for a side.
    public func savedFile(_ side: Side) -> TextFile {
        side == .left ? savedLeft : savedRight
    }

    /// Copies block `index` into `target` from the other side. False when
    /// there is no such block.
    @discardableResult
    public mutating func copyHunk(at index: Int, to target: Side) -> Bool {
        guard hunks.indices.contains(index) else { return false }
        let before = file(target)
        let after = FileComparison.copying(hunks[index], to: target, left: left, right: right)
        guard after != before else { return false }
        set(after, on: target)
        undoStack.append(Edit(side: target, before: before, after: after))
        redoStack.removeAll()
        return true
    }

    /// Takes back the last copied block; returns the side it changed.
    @discardableResult
    public mutating func undo() -> Side? {
        guard let edit = undoStack.popLast() else { return nil }
        set(edit.before, on: edit.side)
        redoStack.append(edit)
        return edit.side
    }

    @discardableResult
    public mutating func redo() -> Side? {
        guard let edit = redoStack.popLast() else { return nil }
        set(edit.after, on: edit.side)
        undoStack.append(edit)
        return edit.side
    }

    private mutating func set(_ file: TextFile, on side: Side) {
        if side == .left { left = file } else { right = file }
        recompute()
    }

    private mutating func recompute() {
        rows = FileComparison.rows(left: left.lines, right: right.lines)
        hunks = FileComparison.hunks(in: rows)
    }
}
