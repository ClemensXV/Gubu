import Foundation
import CoreGraphics

/// How the space inside a folder is used: each entry with the bytes it takes
/// on disk, children sorted largest first. Built by `SizeTree.scan` and drawn
/// as a treemap.
public final class SizeTree: @unchecked Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    /// Bytes on disk (allocated size), for a folder everything below it.
    public internal(set) var size: Int64
    /// Largest first. Only kept down to the scan's `keepDepth`; deeper folders
    /// carry just their total. Small leftovers are merged into one entry.
    public internal(set) var children: [SizeTree]
    /// Files and folders below this one (for a merged entry: how many it holds).
    public internal(set) var fileCount: Int
    public internal(set) var folderCount: Int
    /// An entry that stands for many small items ("312 smaller items").
    public let isMerged: Bool

    public init(url: URL, name: String, isDirectory: Bool, size: Int64, children: [SizeTree] = [],
                fileCount: Int = 0, folderCount: Int = 0, isMerged: Bool = false) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.children = children
        self.fileCount = fileCount
        self.folderCount = folderCount
        self.isMerged = isMerged
    }

    /// Progress of a running scan, reported now and then.
    public struct Progress: Sendable {
        public var items: Int
        public var bytes: Int64
    }

    /// Walks `folder` and everything below it. Symbolic links are not
    /// followed, other volumes mounted inside are skipped, and packages
    /// (apps, bundles) count as one item. Returns nil when cancelled or when
    /// `folder` is not a readable folder.
    public static func scan(
        _ folder: URL,
        keepDepth: Int = 6,
        cancel: FolderSizer.CancelFlag? = nil,
        progress: (@Sendable (Progress) -> Void)? = nil
    ) -> SizeTree? {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
            .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey, .volumeIdentifierKey
        ]
        guard let root = try? folder.resourceValues(forKeys: keys), root.isDirectory == true else { return nil }
        let volume = root.volumeIdentifier.map { "\($0)" }
        var state = ScanState(keys: keys, volume: volume, cancel: cancel, progress: progress)
        let tree = state.walk(folder, name: FileManager.default.displayName(atPath: folder.path), depth: 0, keepDepth: keepDepth, isPackage: false)
        if cancel?.isCancelled == true { return nil }
        progress?(Progress(items: state.items, bytes: tree.size))
        return tree
    }

    private struct ScanState {
        let keys: Set<URLResourceKey>
        let volume: String?
        let cancel: FolderSizer.CancelFlag?
        let progress: (@Sendable (Progress) -> Void)?
        var items = 0
        var bytes: Int64 = 0
        var lastReport = Date()

        init(keys: Set<URLResourceKey>, volume: String?, cancel: FolderSizer.CancelFlag?, progress: (@Sendable (Progress) -> Void)?) {
            self.keys = keys
            self.volume = volume
            self.cancel = cancel
            self.progress = progress
        }

        mutating func walk(_ folder: URL, name: String, depth: Int, keepDepth: Int, isPackage: Bool) -> SizeTree {
            let node = SizeTree(url: folder, name: name, isDirectory: true, size: 0)
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: []
            )) ?? []
            var children: [SizeTree] = []
            for url in contents {
                if cancel?.isCancelled == true { break }
                guard let values = try? url.resourceValues(forKeys: keys) else { continue }
                if values.isSymbolicLink == true { continue }
                items += 1
                if values.isDirectory == true {
                    if let volume, let other = values.volumeIdentifier.map({ "\($0)" }), other != volume { continue }
                    let package = isPackage || values.isPackage == true
                    let child = walk(url, name: url.lastPathComponent, depth: depth + 1, keepDepth: keepDepth, isPackage: package)
                    node.size += child.size
                    node.fileCount += child.fileCount
                    node.folderCount += child.folderCount + (package ? 0 : 1)
                    if package {
                        // An app or bundle is one item: no children, counted as a file.
                        node.fileCount += 1
                        children.append(SizeTree(url: url, name: child.name, isDirectory: false, size: child.size))
                    } else {
                        children.append(child)
                    }
                } else {
                    let size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
                    node.size += size
                    node.fileCount += 1
                    bytes += size
                    if depth < keepDepth, !isPackage {
                        children.append(SizeTree(url: url, name: url.lastPathComponent, isDirectory: false, size: size))
                    }
                }
                if items % 500 == 0, Date().timeIntervalSince(lastReport) > 0.25 {
                    lastReport = Date()
                    progress?(Progress(items: items, bytes: bytes))
                }
            }
            if depth < keepDepth, !isPackage {
                node.children = SizeTree.trimmed(children, parent: folder)
            }
            return node
        }
    }

    /// Largest first; below the 200 biggest, or anything under 0.1 % of the
    /// folder, goes into one merged entry so the map stays readable.
    static func trimmed(_ children: [SizeTree], parent: URL) -> [SizeTree] {
        let sorted = children.sorted { $0.size > $1.size }
        let total = sorted.reduce(Int64(0)) { $0 + $1.size }
        let floor = max(total / 1000, 1)
        var kept: [SizeTree] = []
        var rest: [SizeTree] = []
        for child in sorted {
            if kept.count < 200, child.size >= floor { kept.append(child) } else { rest.append(child) }
        }
        if rest.count == 1 {
            kept.append(rest[0])
        } else if !rest.isEmpty {
            let size = rest.reduce(Int64(0)) { $0 + $1.size }
            let files = rest.reduce(0) { $0 + ($1.isDirectory ? $1.fileCount : 1) }
            let name = String(format: NSLocalizedString("%d smaller items", comment: "Treemap: merged small entries"), rest.count)
            kept.append(SizeTree(url: parent, name: name, isDirectory: false, size: size, fileCount: files, isMerged: true))
        }
        return kept
    }
}

/// Squarified treemap layout (Bruls, Huizing, van Wijk): rectangles whose
/// areas follow the values and whose sides stay as close to square as the
/// values allow.
public enum TreemapLayout {
    /// One rectangle per value, in the order given (sorted largest first for
    /// the best result). Zero values get empty rectangles.
    public static func rects(for values: [Double], in bounds: CGRect) -> [CGRect] {
        var result = Array(repeating: CGRect.zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return result }
        let scale = Double(bounds.width * bounds.height) / total
        let areas = values.map { $0 * scale }
        var rect = bounds
        var index = 0
        while index < areas.count {
            guard areas[index] > 0 else { index += 1; continue }
            let side = Double(min(rect.width, rect.height))
            var row = [index]
            var rowSum = areas[index]
            var next = index + 1
            while next < areas.count, areas[next] > 0 {
                let candidateSum = rowSum + areas[next]
                if worst(row.map { areas[$0] } + [areas[next]], sum: candidateSum, side: side)
                    > worst(row.map { areas[$0] }, sum: rowSum, side: side) { break }
                row.append(next)
                rowSum = candidateSum
                next += 1
            }
            // Lay the row along the shorter side.
            if rect.width >= rect.height {
                let width = CGFloat(rowSum / Double(rect.height))
                var y = rect.minY
                for i in row {
                    let height = CGFloat(areas[i]) / width
                    result[i] = CGRect(x: rect.minX, y: y, width: width, height: height)
                    y += height
                }
                rect = CGRect(x: rect.minX + width, y: rect.minY, width: max(rect.width - width, 0), height: rect.height)
            } else {
                let height = CGFloat(rowSum / Double(rect.width))
                var x = rect.minX
                for i in row {
                    let width = CGFloat(areas[i]) / height
                    result[i] = CGRect(x: x, y: rect.minY, width: width, height: height)
                    x += width
                }
                rect = CGRect(x: rect.minX, y: rect.minY + height, width: rect.width, height: max(rect.height - height, 0))
            }
            index = next
        }
        return result
    }

    /// The worst aspect ratio in a row laid along `side`.
    private static func worst(_ row: [Double], sum: Double, side: Double) -> Double {
        guard let largest = row.max(), let smallest = row.min(), sum > 0, side > 0 else { return .infinity }
        let s2 = side * side, sum2 = sum * sum
        return max(s2 * largest / sum2, sum2 / (s2 * smallest))
    }
}
