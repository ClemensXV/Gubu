import Foundation

/// How someone is used to working, as the welcome window asks it: one answer
/// sets the shortcut layout and the way files are selected. Both stay
/// settings of their own.
public enum WorkStyle: String, CaseIterable, Sendable {
    case finder
    case commander
    /// Selecting as in Finder, with the keys of Windows and Linux.
    case windowsLinux

    public var preset: ShortcutPreset {
        switch self {
        case .finder: return .standard
        case .commander: return .classicCommander
        case .windowsLinux: return .windowsLinux
        }
    }

    public var selection: SelectionStyle {
        self == .commander ? .commander : .finder
    }

    /// Whether a layout belongs to the style: Commander has two of them.
    public func includes(_ layout: ShortcutPreset) -> Bool {
        self == .commander ? layout.isCommander : layout == preset
    }

    /// The style the settings add up to, or nil for a mix of them.
    public static func current(shortcuts: ShortcutStore, defaults: UserDefaults = .standard) -> WorkStyle? {
        let selection = SelectionStyle.current(defaults)
        return allCases.first { $0.includes(shortcuts.preset) && $0.selection.isCommander == selection.isCommander }
    }

    public func apply(shortcuts: ShortcutStore, defaults: UserDefaults = .standard) {
        if !includes(shortcuts.preset) { shortcuts.setPreset(preset) }
        // Whichever button marks files stays the user's choice.
        if SelectionStyle.current(defaults).isCommander != selection.isCommander { SelectionStyle.setCurrent(selection, defaults) }
    }
}

/// When the welcome window comes up by itself.
public enum Welcome {
    static let shownKey = "Gubu.welcome.shown"
    static let resumePageKey = "Gubu.welcome.resumePage"

    /// True on the very first launch only. Someone who used Gubu before the
    /// window existed has settings already and is not asked. Call it before
    /// anything is stored.
    public static func isFirstLaunch(stored: [String: Any]) -> Bool {
        !stored.keys.contains { $0.hasPrefix("Gubu.") || $0.hasPrefix("NSWindow Frame") }
    }

    public static func markShown(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: shownKey)
    }

    /// The page to go on with after the restart a new language needs.
    public static func resume(at page: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(page, forKey: resumePageKey)
    }

    /// That page, once.
    public static func takeResumePage(_ defaults: UserDefaults = .standard) -> Int? {
        defer { defaults.removeObject(forKey: resumePageKey) }
        return defaults.object(forKey: resumePageKey) as? Int
    }
}
