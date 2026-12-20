import Foundation

/// Point size of the text in the file lists, changed with Command-Plus,
/// Command-Minus or by pinching, and reset with Command-0. One size
/// applies to all panes.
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

    /// The size during a pinch: the size it started at, scaled by the
    /// gesture's magnification so far (1 is unchanged), to whole points.
    public static func afterPinch(from start: Int, scale: Double) -> Int {
        guard scale.isFinite, scale > 0 else { return clamped(start) }
        return clamped(Int((Double(start) * scale).rounded()))
    }
}

public extension Notification.Name {
    /// Posted by `ListTextSizeStore` when the list text size changes, so
    /// every pane in every window follows at once.
    static let gubuListTextSizeDidChange = Notification.Name("Gubu.listTextSizeDidChange")
}

/// Remembers the list text size in `UserDefaults`.
@MainActor
public final class ListTextSizeStore {
    public static let shared = ListTextSizeStore()

    public private(set) var current: Int

    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = "Gubu.listTextSize") {
        self.defaults = defaults
        self.storageKey = storageKey
        let stored = defaults.integer(forKey: storageKey)
        current = stored == 0 ? ListTextSize.standard : ListTextSize.clamped(stored)
    }

    /// Stores the size and tells the windows, unless it is unchanged (a
    /// pinch keeps sending events between whole points and at the limits).
    public func set(_ size: Int) {
        let new = ListTextSize.clamped(size)
        guard new != current else { return }
        current = new
        if current == ListTextSize.standard {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(current, forKey: storageKey)
        }
        NotificationCenter.default.post(name: .gubuListTextSizeDidChange, object: self)
    }
}
