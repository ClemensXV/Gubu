import Foundation

/// ⌥ with a digit stands for the function key of that number, as Mac
/// keyboards need fn for those: ⌥5 is F5, ⌥0 is F10. With ⌘ as well it is
/// that function key with ⌥ (⌥⌘7 is ⌥F7). ⇧ and ⌃ stay what they are.
/// Or, as in Double Commander, ⌥ with a digit goes to the tab of that number.
public enum NumberKeys {
    public static let storageKey = "Gubu.numberKeysAsFunctionKeys"

    /// What ⌥ with a digit does.
    public enum Use: String, Sendable {
        case functionKeys, tabs, off
    }

    /// The choice in the Keyboard settings. Gubu 0.5.0 kept a yes or no.
    public static func use(_ defaults: UserDefaults = .standard) -> Use {
        let stored = defaults.object(forKey: storageKey)
        if let name = stored as? String, let use = Use(rawValue: name) { return use }
        return stored as? Bool == false ? .off : .functionKeys
    }

    public static func setUse(_ use: Use, _ defaults: UserDefaults = .standard) {
        defaults.set(use.rawValue, forKey: storageKey)
    }

    /// The tab ⌥ with a digit means, of `count`: ⌥1 the first, ⌥0 the last.
    /// Nil when there is no such tab or it is another key.
    public static func tabIndex(code: UInt16, modifiers: ShortcutModifiers, count: Int) -> Int? {
        guard modifiers == [.option], let digit = digits.firstIndex(of: code), count > 0 else { return nil }
        if digit == 9 { return count - 1 }
        return digit < count ? digit : nil
    }

    /// Key codes of the digit row, 1 to 9 and 0, on every keyboard layout.
    private static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
    private static let functionKeys = [
        ShortcutKey.f1, ShortcutKey.f2, ShortcutKey.f3, ShortcutKey.f4, ShortcutKey.f5,
        ShortcutKey.f6, ShortcutKey.f7, ShortcutKey.f8, ShortcutKey.f9, ShortcutKey.f10
    ]

    /// The function key meant, or nil when it is an ordinary key.
    public static func functionKey(code: UInt16, modifiers: ShortcutModifiers) -> KeyboardShortcut? {
        guard modifiers.contains(.option), let index = digits.firstIndex(of: code) else { return nil }
        var meant = modifiers
        if meant.contains(.command) { meant.remove(.command) } else { meant.remove(.option) }
        return KeyboardShortcut(key: functionKeys[index], modifiers: meant)
    }

    /// The other way round, to show it: ⌥5 for F5, ⌥⌘7 for ⌥F7.
    public static func digitKey(for shortcut: KeyboardShortcut) -> KeyboardShortcut? {
        guard let index = functionKeys.firstIndex(of: shortcut.key), !shortcut.modifiers.contains(.command) else { return nil }
        var held = shortcut.modifiers
        if held.contains(.option) { held.insert(.command) } else { held.insert(.option) }
        return KeyboardShortcut(key: String((index + 1) % 10), modifiers: held)
    }
}
