import Foundation

/// The language Hippo's interface uses.
///
/// Translations live in `Resources/<code>.lproj/Localizable.strings` and are
/// copied into the app bundle, so adding a language needs no code change: the
/// new folder shows up in `available` and in the Settings popup by itself.
///
/// The choice is applied through the app's own `AppleLanguages` default, which
/// AppKit reads once at launch; a change therefore takes effect on restart.
public enum AppLanguage {
    /// Value stored for "follow the macOS language". With it, macOS picks the
    /// best translation for the user's preferred languages and falls back to
    /// English (the development language) when there is none.
    public static let system = "system"

    /// English is the default, even on a Mac set to another language.
    public static let defaultCode = "en"

    static let storageKey = "Hippo.language"
    static let appleLanguagesKey = "AppleLanguages"

    /// Language codes with a translation in the bundle, English first.
    public static func available(in bundle: Bundle = .main) -> [String] {
        let codes = Set(bundle.localizations.filter { $0 != "Base" }).union([defaultCode])
        return codes.sorted { lhs, rhs in
            if lhs == defaultCode { return true }
            if rhs == defaultCode { return false }
            return displayName(for: lhs).localizedCaseInsensitiveCompare(displayName(for: rhs)) == .orderedAscending
        }
    }

    /// The language's name in that language ("English", "Deutsch", "Français").
    public static func displayName(for code: String) -> String {
        let name = Locale(identifier: code).localizedString(forLanguageCode: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// The stored choice: `system` or a language code.
    public static func current(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: storageKey) ?? defaultCode
    }

    public static func setCurrent(_ choice: String, defaults: UserDefaults = .standard) {
        defaults.set(choice, forKey: storageKey)
        apply(defaults: defaults)
    }

    /// Makes the stored choice the one AppKit uses. Call before
    /// `NSApplication.run()` so the very first strings are already right.
    public static func apply(defaults: UserDefaults = .standard) {
        let choice = current(defaults: defaults)
        if choice == system {
            defaults.removeObject(forKey: appleLanguagesKey)
        } else {
            defaults.set([choice], forKey: appleLanguagesKey)
        }
    }
}
