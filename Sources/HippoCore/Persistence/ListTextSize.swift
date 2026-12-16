import Foundation

/// Point size of the text in the file lists, changed with Command-Plus,
/// Command-Minus and reset with Command-0. One size applies to all panes.
public enum ListTextSize {
    /// Matches `NSFont.systemFontSize`, the size the lists always used.
    public static let standard = 13
    public static let minimum = 9
    public static let maximum = 24

    public static func clamped(_ size: Int) -> Int {
        min(max(size, minimum), maximum)
    }

    public static func bigger(than size: Int) -> Int {
        clamped(size + 1)
    }

    public static func smaller(than size: Int) -> Int {
        clamped(size - 1)
    }
}

/// Remembers the list text size in `UserDefaults`.
@MainActor
public final class ListTextSizeStore {
    public static let shared = ListTextSizeStore()

    public private(set) var current: Int

    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = "Hippo.listTextSize") {
        self.defaults = defaults
        self.storageKey = storageKey
        let stored = defaults.integer(forKey: storageKey)
        current = stored == 0 ? ListTextSize.standard : ListTextSize.clamped(stored)
    }

    public func set(_ size: Int) {
        current = ListTextSize.clamped(size)
        if current == ListTextSize.standard {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(current, forKey: storageKey)
        }
    }
}
