import Foundation

/// How the user left the sidebar's sections: which ones are collapsed.
/// Sections are named by the same stable keys `SidebarOrder` uses
/// ("locations", "tags", "stored-<id>" for Favorites, …), so the state
/// survives relaunches even though the rows are built anew each time.
public struct SidebarSections {
    private let defaults: UserDefaults
    public static let collapsedKey = "Gubu.sidebar.collapsed"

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
}
