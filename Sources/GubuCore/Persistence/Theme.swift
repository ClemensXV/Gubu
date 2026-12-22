import Foundation

/// Appearance a theme asks AppKit to use for its windows.
public enum ThemeAppearance: String, Codable, Hashable, Sendable {
    case system
    case light
    case dark
}

/// A color scheme for the file browser.
///
/// A theme describes the list canvas: the appearance AppKit should use, the
/// row background, the alternating tint, the selection fill and Gubu's
/// accent (active pane bar, drop highlights). Missing colors mean “use the
/// default”, which is what the System theme does. Built-in themes ship with
/// the app; custom ones are saved by `ThemeStore`.
public struct Theme: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var appearance: ThemeAppearance
    /// Row background as `RRGGBB`, or `nil` for the system color.
    public var background: String?
    /// Alternating row tint as `RRGGBB`, or `nil` to disable it.
    public var alternateBackground: String?
    /// Selected row fill as `RRGGBB`, or `nil` for the system accent.
    public var selection: String?
    /// Gubu's accent as `RRGGBB`, or `nil` for the logo's orange.
    public var accent: String?
    /// Background of the preview area, or `nil` for the system text background.
    public var previewBackground: String?
    /// Background of the sidebar, or `nil` for the translucent system sidebar.
    public var sidebarBackground: String?
    /// Background of the whole window (tab bars, path bars, status lines),
    /// or `nil` for the system window background.
    public var windowBackground: String?
    /// Fill of the tabs that are not selected, or `nil` for none.
    public var tabBackground: String?
    public var isBuiltIn: Bool

    public init(
        id: String,
        name: String,
        appearance: ThemeAppearance,
        background: String? = nil,
        alternateBackground: String? = nil,
        selection: String? = nil,
        accent: String? = nil,
        previewBackground: String? = nil,
        sidebarBackground: String? = nil,
        windowBackground: String? = nil,
        tabBackground: String? = nil,
        isBuiltIn: Bool = true
    ) {
        self.id = id
        self.name = name
        self.appearance = appearance
        self.background = background
        self.alternateBackground = alternateBackground
        self.selection = selection
        self.accent = accent
        self.previewBackground = previewBackground
        self.sidebarBackground = sidebarBackground
        self.windowBackground = windowBackground
        self.tabBackground = tabBackground
        self.isBuiltIn = isBuiltIn
    }

    /// A custom copy to start editing from, with a fresh identifier.
    public func customCopy(named name: String) -> Theme {
        var copy = self
        copy.id = "custom-" + UUID().uuidString
        copy.name = name
        copy.isBuiltIn = false
        return copy
    }

    /// Gubu's own look: system lists, the logo's orange as accent, light or
    /// dark as macOS is. It keeps the old "system" identifier, so earlier
    /// choices keep their look.
    public static let gubu = Theme(
        id: "system",
        name: "Gubu",
        appearance: .system
    )

    /// The same look, always light or always dark.
    public static let gubuLight = Theme(id: "gubu-light", name: "Gubu Light", appearance: .light)
    public static let gubuDark = Theme(id: "gubu-dark", name: "Gubu Dark", appearance: .dark)

    /// Nothing but macOS colors, the accent included.
    public static let system = Theme(
        id: "system-colors",
        name: "System",
        appearance: .system,
        accent: SystemColorName.accent.reference
    )

    /// Loud on purpose.
    public static let crazy = Theme(
        id: "crazy",
        name: "Crazy",
        appearance: .dark,
        background: "1B0A3C",
        alternateBackground: "26104F",
        selection: "FF2EA6",
        accent: "3DFF2E",
        previewBackground: "12062B",
        sidebarBackground: "2A0A5E",
        windowBackground: "0F0424",
        tabBackground: "3A1270"
    )

    public static let graphite = Theme(
        id: "graphite",
        name: "Graphite",
        appearance: .dark,
        background: "1E1F22",
        alternateBackground: "242529",
        selection: "3B3D42",
        previewBackground: "1A1B1E",
        sidebarBackground: "18191B",
        windowBackground: "161719",
        tabBackground: "26272B"
    )

    public static let nord = Theme(
        id: "nord",
        name: "Nord",
        appearance: .dark,
        background: "2E3440",
        alternateBackground: "343B49",
        selection: "4C566A",
        previewBackground: "2B303B",
        sidebarBackground: "272C36",
        windowBackground: "242933",
        tabBackground: "3B4252"
    )

    public static let solarizedLight = Theme(
        id: "solarized-light",
        name: "Solarized Light",
        appearance: .light,
        background: "FDF6E3",
        alternateBackground: "F7F1DE",
        selection: "E4DCC3",
        previewBackground: "FDF6E3",
        sidebarBackground: "EEE8D5",
        windowBackground: "EEE8D5",
        tabBackground: "E4DDC8"
    )

    public static let solarizedDark = Theme(
        id: "solarized-dark",
        name: "Solarized Dark",
        appearance: .dark,
        background: "002B36",
        alternateBackground: "073642",
        selection: "0E4B5A",
        previewBackground: "002B36",
        sidebarBackground: "00212B",
        windowBackground: "00212B",
        tabBackground: "073642"
    )

    public static let builtIn: [Theme] = [
        .gubu,
        .gubuLight,
        .gubuDark,
        .system,
        .crazy,
        .graphite,
        .nord,
        .solarizedLight,
        .solarizedDark
    ]

    public static func theme(withID id: String) -> Theme? {
        builtIn.first { $0.id == id }
    }

    /// Name shown in the UI. `name` stays the stored English value; built-in
    /// themes are translated here by identifier.
    public var localizedName: String {
        guard isBuiltIn else { return name }
        switch id {
        case "system": return NSLocalizedString("Gubu", comment: "Theme name")
        case "gubu-light": return NSLocalizedString("Gubu Light", comment: "Theme name")
        case "gubu-dark": return NSLocalizedString("Gubu Dark", comment: "Theme name")
        case "system-colors": return NSLocalizedString("System", comment: "Theme name")
        case "crazy": return NSLocalizedString("Crazy", comment: "Theme name")
        case "graphite": return NSLocalizedString("Graphite", comment: "Theme name")
        case "nord": return NSLocalizedString("Nord", comment: "Theme name")
        case "solarized-light": return NSLocalizedString("Solarized Light", comment: "Theme name")
        case "solarized-dark": return NSLocalizedString("Solarized Dark", comment: "Theme name")
        default: return name
        }
    }
}

/// macOS colors a theme can refer to instead of a fixed `RRGGBB`. They follow
/// the user's accent color and light or dark mode. Stored as `system:<name>`.
public enum SystemColorName: String, CaseIterable, Sendable {
    case accent, selection, listBackground, alternateRow, window, separator, label, secondaryLabel
    case blue, purple, pink, red, orange, yellow, green, mint, teal, cyan, indigo, brown, gray

    public var reference: String { "system:" + rawValue }

    public init?(reference: String) {
        guard reference.hasPrefix("system:") else { return nil }
        self.init(rawValue: String(reference.dropFirst(7)))
    }

    public var localizedName: String {
        switch self {
        case .accent: return NSLocalizedString("System Accent", comment: "System color name")
        case .selection: return NSLocalizedString("System Selection", comment: "System color name")
        case .listBackground: return NSLocalizedString("List Background", comment: "System color name")
        case .alternateRow: return NSLocalizedString("Alternate Row", comment: "System color name")
        case .window: return NSLocalizedString("Window Background", comment: "System color name")
        case .separator: return NSLocalizedString("Separator", comment: "System color name")
        case .label: return NSLocalizedString("Text", comment: "System color name")
        case .secondaryLabel: return NSLocalizedString("Secondary Text", comment: "System color name")
        case .blue: return NSLocalizedString("Blue", comment: "System color name")
        case .purple: return NSLocalizedString("Purple", comment: "System color name")
        case .pink: return NSLocalizedString("Pink", comment: "System color name")
        case .red: return NSLocalizedString("Red", comment: "System color name")
        case .orange: return NSLocalizedString("Orange", comment: "System color name")
        case .yellow: return NSLocalizedString("Yellow", comment: "System color name")
        case .green: return NSLocalizedString("Green", comment: "System color name")
        case .mint: return NSLocalizedString("Mint", comment: "System color name")
        case .teal: return NSLocalizedString("Teal", comment: "System color name")
        case .cyan: return NSLocalizedString("Cyan", comment: "System color name")
        case .indigo: return NSLocalizedString("Indigo", comment: "System color name")
        case .brown: return NSLocalizedString("Brown", comment: "System color name")
        case .gray: return NSLocalizedString("Gray", comment: "System color name")
        }
    }

    /// The first ones describe roles; the rest are plain system colors.
    public var isRole: Bool {
        switch self {
        case .accent, .selection, .listBackground, .alternateRow, .window, .separator, .label, .secondaryLabel: return true
        default: return false
        }
    }
}

/// Remembers the selected theme and the user's own themes in `UserDefaults`.
///
/// The selection is stored as an identifier, so new built-in themes appear
/// without a migration and an unknown identifier falls back to System.
/// Custom themes are stored as JSON under `storageKey + ".custom"`.
@MainActor
public final class ThemeStore {
    public static let shared = ThemeStore()

    public private(set) var current: Theme
    public private(set) var custom: [Theme] = []
    public var onChange: ((Theme) -> Void)?

    private let defaults: UserDefaults
    private let storageKey: String
    private var customKey: String { storageKey + ".custom" }

    public init(defaults: UserDefaults = .standard, storageKey: String = "Gubu.themeIdentifier") {
        self.defaults = defaults
        self.storageKey = storageKey
        current = .system
        custom = loadCustom()
        current = defaults.string(forKey: storageKey).flatMap(theme(withID:)) ?? .gubu
    }

    /// Built-in themes first, then the custom ones by name.
    public var all: [Theme] { Theme.builtIn + custom }

    public func theme(withID id: String) -> Theme? {
        Theme.theme(withID: id) ?? custom.first { $0.id == id }
    }

    public func select(_ theme: Theme) {
        guard theme != current else { return }
        current = theme
        defaults.set(theme.id, forKey: storageKey)
        onChange?(theme)
    }

    /// Adds or updates a custom theme (matched by identifier).
    public func save(_ theme: Theme) {
        var theme = theme
        theme.isBuiltIn = false
        if let index = custom.firstIndex(where: { $0.id == theme.id }) {
            custom[index] = theme
        } else {
            custom.append(theme)
        }
        custom.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        storeCustom()
        if current.id == theme.id { current = theme }
    }

    /// Removes a custom theme; when it was selected, System takes over.
    public func delete(id: String) {
        custom.removeAll { $0.id == id }
        storeCustom()
        if current.id == id { select(.gubu) }
    }

    /// Re-reads the stored themes, e.g. after another window changed them.
    public func reload() {
        custom = loadCustom()
        current = defaults.string(forKey: storageKey).flatMap(theme(withID:)) ?? .gubu
    }

    private func loadCustom() -> [Theme] {
        guard let data = defaults.data(forKey: customKey),
              let themes = try? JSONDecoder().decode([Theme].self, from: data) else { return [] }
        return themes.map { var t = $0; t.isBuiltIn = false; return t }
    }

    private func storeCustom() {
        if let data = try? JSONEncoder().encode(custom) {
            defaults.set(data, forKey: customKey)
        }
    }
}
