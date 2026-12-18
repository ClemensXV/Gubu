import Foundation

/// Side length in points of the file icons in the icon view, changed with
/// ⌥ and the scroll wheel or by pinching. One size applies to every pane;
/// it is not a per-folder view setting.
public enum IconSize {
    /// The size the icon view always had, so nothing changes for anyone
    /// who never zooms.
    public static let standard: Double = 60
    public static let minimum: Double = 32
    public static let maximum: Double = 256

    /// Factor for one step of ⌘+ / ⌘−: a few steps cover the range.
    public static let stepFactor: Double = 1.25

    public static func clamped(_ size: Double) -> Double {
        guard size.isFinite else { return standard }
        return min(max(size, minimum), maximum)
    }

    /// The size after a scroll of `deltaY` (up is positive and zooms in).
    /// The rate matches the preview's ⌥-scroll zoom: trackpads send many
    /// small precise deltas, a mouse wheel a few coarse lines.
    public static func afterScroll(_ size: Double, deltaY: Double, precise: Bool) -> Double {
        let exponent = precise ? deltaY * 0.01 : deltaY * 0.1
        return clamped(size * exp(exponent))
    }

    /// The size after a pinch, given the gesture's magnification delta, as
    /// the preview's PDF view applies it.
    public static func afterMagnification(_ size: Double, magnification: Double) -> Double {
        clamped(size * (1 + magnification))
    }

    /// One step bigger or smaller, for ⌘+ / ⌘−.
    public static func bigger(than size: Double) -> Double { clamped(size * stepFactor) }
    public static func smaller(than size: Double) -> Double { clamped(size / stepFactor) }

    /// How a tile is laid out for an icon size. At the standard size this
    /// is exactly the old fixed layout: a 104-point square tile with the
    /// icon 8 points from the top and 8 / 12 points between tiles.
    public struct Metrics: Equatable, Sendable {
        /// The icon's side, whole points so it draws on pixel boundaries.
        public let icon: Double
        public let tileWidth: Double
        public let tileHeight: Double
        /// Space above the icon inside the tile.
        public let iconTop: Double
        public let interitemSpacing: Double
        public let lineSpacing: Double
    }

    /// The tile grows with the icon; the room for the two-line name below
    /// it stays the same, as the label font does not scale. Spacing grows
    /// more slowly than the icon, so big icons do not drift far apart.
    public static func metrics(for size: Double) -> Metrics {
        let icon = clamped(size).rounded()
        let scale = (icon / standard).squareRoot()
        return Metrics(
            icon: icon,
            tileWidth: icon + 44,
            tileHeight: icon + 44,
            iconTop: 8,
            interitemSpacing: (8 * scale).rounded(),
            lineSpacing: (12 * scale).rounded()
        )
    }
}

public extension Notification.Name {
    /// Posted by `IconSizeStore` when the icon size changes, so every icon
    /// view in every pane and tab follows at once.
    static let gubuIconSizeDidChange = Notification.Name("Gubu.iconSizeDidChange")
}

/// Remembers the icon size in `UserDefaults`.
@MainActor
public final class IconSizeStore {
    public static let shared = IconSizeStore()

    public private(set) var current: Double

    private let defaults: UserDefaults
    private let storageKey: String

    public init(defaults: UserDefaults = .standard, storageKey: String = "Gubu.iconSize") {
        self.defaults = defaults
        self.storageKey = storageKey
        let stored = defaults.double(forKey: storageKey)
        current = stored == 0 ? IconSize.standard : IconSize.clamped(stored)
    }

    /// Stores the size and tells the icon views, unless it is unchanged
    /// (a pinch at the limit keeps sending events).
    public func set(_ size: Double) {
        let new = IconSize.clamped(size)
        guard new != current else { return }
        current = new
        if current == IconSize.standard {
            defaults.removeObject(forKey: storageKey)
        } else {
            defaults.set(current, forKey: storageKey)
        }
        NotificationCenter.default.post(name: .gubuIconSizeDidChange, object: self)
    }
}
