import Foundation

/// How the user left the sidebar's sections: which ones are collapsed and
/// which ones are not shown at all.
/// Sections are named by the same stable keys `SidebarOrder` uses
/// ("locations", "tags", "stored-<id>" for Favorites, …), so the state
/// survives relaunches even though the rows are built anew each time.
public struct SidebarSections {
    private let defaults: UserDefaults
    public static let collapsedKey = "Gubu.sidebar.collapsed"
    public static let hiddenKey = "Gubu.sidebar.hidden"
    /// Recents, at the top of Favorites, is hidden and shown like a section.
    public static let recentsKey = "recents"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The sections whose items are hidden under their title.
    public var collapsed: Set<String> {
        Set(defaults.stringArray(forKey: Self.collapsedKey) ?? [])
    }

    public func isCollapsed(_ section: String) -> Bool {
        collapsed.contains(section)
    }

    public func setCollapsed(_ isCollapsed: Bool, _ section: String) {
        var keys = collapsed
        if isCollapsed { keys.insert(section) } else { keys.remove(section) }
        // Sorted, so the stored list does not change with the set's order.
        defaults.set(keys.sorted(), forKey: Self.collapsedKey)
    }

    /// The sections the user chose not to show.
    public var hidden: Set<String> {
        Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
    }

    public func isHidden(_ section: String) -> Bool {
        hidden.contains(section)
    }

    public func setHidden(_ isHidden: Bool, _ section: String) {
        var keys = hidden
        if isHidden { keys.insert(section) } else { keys.remove(section) }
        defaults.set(keys.sorted(), forKey: Self.hiddenKey)
    }

    /// Whether `section` may be hidden while `shown` are on screen: never
    /// the last one, or the sidebar would have no title left to right-click
    /// for bringing the others back.
    public static func canHide(_ section: String, shown: [String]) -> Bool {
        shown.contains { $0 != section }
    }
}
