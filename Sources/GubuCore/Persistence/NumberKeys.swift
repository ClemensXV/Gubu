import Foundation

/// ⌥ with a digit stands for the function key of that number, as Mac
/// keyboards need fn for those: ⌥5 is F5, ⌥0 is F10. With ⌘ as well it is
/// that function key with ⌥ (⌥⌘7 is ⌥F7). ⇧ and ⌃ stay what they are.
public enum NumberKeys {
    public static let storageKey = "Gubu.numberKeysAsFunctionKeys"

    /// The switch in the Keyboard settings; on unless turned off.
    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? true
    }

    public static func setEnabled(_ enabled: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: storageKey)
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
