import Foundation

/// Sorting and grouping helpers shared by every browser mode.
public enum FileItemOrdering {

    /// Name filter used by in-folder search: ignores case and accents, or
    /// with `caseSensitive` matches upper and lower case exactly.
    public static func filtered(_ items: [FileItem], by query: String, caseSensitive: Bool = false) -> [FileItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        if caseSensitive {
            return items.filter { $0.name.range(of: trimmed, options: [.diacriticInsensitive, .widthInsensitive]) != nil }
        }
        return items.filter { $0.name.localizedStandardContains(trimmed) }
    }

    /// Sorts a listing according to `descriptor`.
    ///
    /// Comparison is localized and case-insensitive for names, directories
    /// optionally float to the top, and ties fall back to name so the result
    /// is stable across refreshes.
    public static func sorted(_ items: [FileItem], by descriptor: SortDescriptor) -> [FileItem] {
        guard items.count > 1 else { return items }
        // Positions are sorted, not the items themselves: moving a number is
        // far cheaper than moving an item, and the names are prepared once.
        let context = SortContext(items: items, descriptor: descriptor)
        let inOrder: @Sendable (Int, Int) -> Bool = { context.precedes($0, $1) }
        let positions = Array(0..<items.count)
        let order = items.count >= parallelThreshold
            ? sortedInParallel(positions, by: inOrder)
            : positions.sorted(by: inOrder)
        return order.map { items[$0] }
    }

    /// Listings this long are sorted on all cores.
    static let parallelThreshold = 8192

    /// Compares two names as `localizedStandardCompare` does (the Finder's
    /// order: case and width ignored, digits as numbers), with the user's
    /// locale fetched once instead of at every comparison. Looking it up
    /// each time is what kept sorting from using more than one core.
    struct NameComparer: @unchecked Sendable {
        private let locale: CFLocale = CFLocaleCopyCurrent()
        private static let flags: CFStringCompareFlags = [
            .compareCaseInsensitive, .compareNonliteral, .compareNumerically,
            .compareWidthInsensitive, .compareForcedOrdering, .compareLocalized
        ]

        func compare(_ lhs: NSString, _ rhs: NSString) -> ComparisonResult {
            let result = CFStringCompareWithOptionsAndLocale(
                lhs, rhs, CFRange(location: 0, length: lhs.length), Self.flags, locale
            )
            return ComparisonResult(rawValue: result.rawValue) ?? .orderedSame
        }
    }

    /// Everything a sort needs, prepared once per listing.
    private struct SortContext: @unchecked Sendable {
        let items: [FileItem]
        let descriptor: SortDescriptor
        let names: [NSString]
        /// Kinds by position, only when sorting by kind.
        let kinds: [NSString]
        let comparer = NameComparer()

        init(items: [FileItem], descriptor: SortDescriptor) {
            self.items = items
            self.descriptor = descriptor
            names = items.map { $0.name as NSString }
            if descriptor.key == .kind {
                // Worked out once per type, not once per comparison.
                var known: [KindKey: NSString] = [:]
                kinds = items.map { item in
                    let key = KindKey(item)
                    if let kind = known[key] { return kind }
                    let kind = item.kind as NSString
                    known[key] = kind
                    return kind
                }
            } else {
                kinds = []
            }
        }

        func precedes(_ l: Int, _ r: Int) -> Bool {
            let lhs = items[l]
            let rhs = items[r]
            if descriptor.foldersFirst, lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }

            var name: ComparisonResult?
            let primary: ComparisonResult
            switch descriptor.key {
            case .name:
                primary = comparer.compare(names[l], names[r])
                name = primary
            case .kind:
                let result = comparer.compare(kinds[l], kinds[r])
                if result == .orderedSame {
                    primary = comparer.compare(names[l], names[r])
                    name = primary
                } else {
                    primary = result
                }
            case .size:
                let left = lhs.size ?? 0
                let right = rhs.size ?? 0
                primary = left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
            case .modified:
                primary = compareDates(lhs.modified, rhs.modified)
            case .created:
                primary = compareDates(lhs.created, rhs.created)
            case .added:
                primary = compareDates(lhs.added, rhs.added)
            }
            if primary != .orderedSame {
                return descriptor.ascending ? primary == .orderedAscending
                                            : primary == .orderedDescending
            }

            // Stable tie-breaker on name.
            let tie = name ?? comparer.compare(names[l], names[r])
            if tie != .orderedSame {
                return tie == .orderedAscending
            }
            return lhs.url.path < rhs.url.path
        }
    }

    /// What decides an item's kind.
    private struct KindKey: Hashable {
        var isDirectory: Bool
        var isPackage: Bool
        var isSymlink: Bool
        var type: String?
        var fileExtension: String

        init(_ item: FileItem) {
            isDirectory = item.isDirectory
            isPackage = item.isPackage
            isSymlink = item.isSymlink
            type = item.contentTypeIdentifier
            // The extension only names the kind of files without a known type.
            fileExtension = item.isDirectory || item.isSymlink ? "" : item.url.pathExtension
        }
    }

    /// Merge sort over all cores: the positions are cut into runs that are
    /// sorted at the same time, then merged pair by pair. The order is total
    /// (ties end at the path), so the result equals a plain sort.
    private static func sortedInParallel(
        _ positions: [Int],
        by inOrder: @escaping @Sendable (Int, Int) -> Bool
    ) -> [Int] {
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        var runCount = 1
        while runCount < cores, positions.count / (runCount * 2) >= 1024 { runCount *= 2 }
        guard runCount > 1 else { return positions.sorted(by: inOrder) }

        let runLength = (positions.count + runCount - 1) / runCount
        var runs: [[Int]] = (0..<runCount).map { index in
            let start = min(index * runLength, positions.count)
            let end = min(start + runLength, positions.count)
            return Array(positions[start..<end])
        }

        func eachInParallel(_ count: Int, _ body: @Sendable (Int, UnsafeMutablePointer<[Int]>) -> Void) {
            runs.withUnsafeMutableBufferPointer { buffer in
                // Each iteration touches only its own runs.
                nonisolated(unsafe) let base = buffer.baseAddress!
                DispatchQueue.concurrentPerform(iterations: count) { index in
                    body(index, base)
                }
            }
        }

        eachInParallel(runs.count) { index, base in
            base[index].sort(by: inOrder)
        }
        while runs.count > 1 {
            let pairs = runs.count / 2
            eachInParallel(pairs) { index, base in
                base[index * 2] = merged(base[index * 2], base[index * 2 + 1], by: inOrder)
                base[index * 2 + 1] = []
            }
            runs = stride(from: 0, to: runs.count, by: 2).map { runs[$0] }
        }
        return runs[0]
    }

    private static func merged(_ left: [Int], _ right: [Int], by inOrder: (Int, Int) -> Bool) -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(left.count + right.count)
        var l = 0
        var r = 0
        while l < left.count, r < right.count {
            // Taking from the left on ties keeps the sort stable.
            if inOrder(right[r], left[l]) {
                result.append(right[r])
                r += 1
            } else {
                result.append(left[l])
                l += 1
            }
        }
        result.append(contentsOf: left[l...])
        result.append(contentsOf: right[r...])
        return result
    }

    private static func compareDates(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case (let l?, let r?):
            if l == r { return .orderedSame }
            return l < r ? .orderedAscending : .orderedDescending
        }
    }

    /// Groups an already-sorted listing.
    public static func grouped(_ items: [FileItem], by key: GroupKey) -> [(title: String, items: [FileItem])] {
        guard key != .none else {
            return items.isEmpty ? [] : [("", items)]
        }

        var buckets: [String: [FileItem]] = [:]
        for item in items {
            let title: String
            switch key {
            case .kind:
                title = item.kind
            case .name, .none:
                let first = item.name.first.map(String.init) ?? "#"
                title = first.uppercased()
            }
            buckets[title, default: []].append(item)
        }

        return buckets.keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { ($0, buckets[$0] ?? []) }
    }
}
