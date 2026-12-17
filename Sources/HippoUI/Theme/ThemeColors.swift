import AppKit
import HippoCore

public extension NSColor {
    /// The logo's orange (#F98110), Hippo's accent unless a theme sets one.
    static let hippoOrange = NSColor(srgbRed: 0xF9 / 255, green: 0x81 / 255, blue: 0x10 / 255, alpha: 1)

    /// Hippo's second accent: active pane bar, tab tint, drop highlights.
    /// The system accent stays in charge of selection and controls. Views
    /// read it when they draw; `applyTheme` refreshes the ones that cache it.
    @MainActor static var hippoAccent: NSColor {
        HippoAccent.current
    }
}

public extension SystemColorName {
    var color: NSColor {
        switch self {
        case .accent: return .controlAccentColor
        case .selection: return .selectedContentBackgroundColor
        case .listBackground: return .controlBackgroundColor
        case .alternateRow: return NSColor.alternatingContentBackgroundColors.last ?? .controlBackgroundColor
        case .window: return .windowBackgroundColor
        case .separator: return .separatorColor
        case .label: return .labelColor
        case .secondaryLabel: return .secondaryLabelColor
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .mint: return .systemMint
        case .teal: return .systemTeal
        case .cyan: return .systemCyan
        case .indigo: return .systemIndigo
        case .brown: return .systemBrown
        case .gray: return .systemGray
        }
    }
}

/// The accent of the theme in use.
@MainActor
public enum HippoAccent {
    public static var current: NSColor = .hippoOrange
    /// The theme's fill for tabs that are not selected, if any.
    public static var tab: NSColor?
}

public extension ThemeAppearance {
    /// AppKit appearance for the theme, or `nil` to follow the system.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

public extension Theme {
    var backgroundColor: NSColor? { Self.color(from: background) }
    var alternateBackgroundColor: NSColor? { Self.color(from: alternateBackground) }
    var selectionColor: NSColor? { Self.color(from: selection) }
    var accentColor: NSColor { Self.color(from: accent) ?? .hippoOrange }
    var previewBackgroundColor: NSColor? { Self.color(from: previewBackground) }
    var sidebarBackgroundColor: NSColor? { Self.color(from: sidebarBackground) }
    var windowBackgroundColor: NSColor? { Self.color(from: windowBackground) }
    var tabBackgroundColor: NSColor? { Self.color(from: tabBackground) }

    /// `RRGGBB` for a color, as themes store it.
    static func hex(from color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        return String(format: "%02X%02X%02X",
                      Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()),
                      Int((c.blueComponent * 255).rounded()))
    }

    /// Parses `RRGGBB` or a `system:` reference; anything else falls back to
    /// the default color.
    static func color(from hex: String?) -> NSColor? {
        guard let hex else { return nil }
        if let name = SystemColorName(reference: hex) { return name.color }
        let digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
