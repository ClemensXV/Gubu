import Foundation

/// The user's order of sidebar sections and of the items in the sections
/// Gubu builds itself (Locations, Cloud Drives, Network, Tags). Items are
/// identified by stable keys, such as a volume's path or a tag's name.
public struct SidebarOrder {
    private let defaults: UserDefaults
    public static let sectionsKey = "Gubu.sidebar.sections"
    private static let itemsPrefix = "Gubu.sidebar.items."

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var sections: [String] {
        get { defaults.stringArray(forKey: Self.sectionsKey) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Self.sectionsKey) }
    }

    public func items(in section: String) -> [String] {
        defaults.stringArray(forKey: Self.itemsPrefix + section) ?? []
    }

    public func setItems(_ keys: [String], in section: String) {
        defaults.set(keys, forKey: Self.itemsPrefix + section)
    }

    /// Puts `items` in the stored order. Items the order doesn't know yet
    /// (a newly mounted disk, say) keep their place after the known ones.
    public static func sorted<T>(_ items: [T], key: (T) -> String, order: [String]) -> [T] {
        guard !order.isEmpty else { return items }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted { lhs, rhs in
            let left = rank[key(lhs.element)] ?? Int.max
            let right = rank[key(rhs.element)] ?? Int.max
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
    }

    /// Moves a shown key, `from` and `to` counted among the `shown` ones as
    /// `moving` does, in the order of `all` keys: the ones not shown keep
    /// their places, so a hidden section comes back where it was.
    public static func moving(_ all: [String], shown: [String], from: Int, to: Int) -> [String] {
        let moved = moving(shown, from: from, to: to)
        let isShown = Set(shown)
        // Shown keys `all` does not know yet get places at the end.
        let places = all + shown.filter { !all.contains($0) }
        var next = moved.makeIterator()
        return places.map { isShown.contains($0) ? (next.next() ?? $0) : $0 }
    }

    /// Moves the key at `from` to the gap `to` (counted before the move).
    public static func moving(_ keys: [String], from: Int, to: Int) -> [String] {
        guard from >= 0, from < keys.count, to >= 0, to <= keys.count else { return keys }
        var result = keys
        let item = result.remove(at: from)
        result.insert(item, at: to > from ? to - 1 : to)
        return result
    }
}
