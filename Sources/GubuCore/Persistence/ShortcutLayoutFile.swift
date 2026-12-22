import Foundation

/// A shortcut layout as a file to keep or pass on: the ready-made layout it
/// builds on and the keys changed on top of it.
///
/// Keys are written as text a person can read and edit, such as
/// `"cmd+shift+n"`, `"F5"` or `"opt+left"`.
public struct ShortcutLayoutFile: Equatable, Sendable {
    public static let formatName = "dev.gubu.shortcut-layout"
    public static let currentVersion = 1
    public static let fileExtension = "json"

    public var name: String
    public var preset: ShortcutPreset
    /// Changed keys by menu item ID; an empty list takes the item's keys away.
    public var keys: [String: [KeyboardShortcut]]

    public init(name: String, preset: ShortcutPreset, keys: [String: [KeyboardShortcut]]) {
        self.name = name
        self.preset = preset
        self.keys = keys
    }

    public enum ReadError: Error, Equatable {
        /// Not a Gubu shortcut layout at all.
        case notALayout
        /// Written by a newer Gubu.
        case newerVersion
        /// The file names a ready-made layout this Gubu does not have.
        case unknownPreset(String)
        /// A key that cannot be read.
        case unknownKey(String)
    }

    private struct Contents: Codable {
        var format: String
        var version: Int
        var name: String
        var preset: String
        var keys: [String: [String]]
    }

    public func data() -> Data {
        let contents = Contents(
            format: Self.formatName,
            version: Self.currentVersion,
            name: name,
            preset: preset.rawValue,
            keys: keys.mapValues { $0.map(Self.text(for:)) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(contents)) ?? Data()
    }

    public init(data: Data) throws {
        guard let contents = try? JSONDecoder().decode(Contents.self, from: data),
              contents.format == Self.formatName else { throw ReadError.notALayout }
        guard contents.version <= Self.currentVersion else { throw ReadError.newerVersion }
        guard let preset = ShortcutPreset(rawValue: contents.preset) else {
            throw ReadError.unknownPreset(contents.preset)
        }
        var keys: [String: [KeyboardShortcut]] = [:]
        for (id, texts) in contents.keys {
            keys[id] = try texts.map { text in
                guard let key = Self.shortcut(from: text) else { throw ReadError.unknownKey(text) }
                return key
            }
        }
        self.init(name: contents.name, preset: preset, keys: keys)
    }

    // MARK: - Keys as text

    private static let modifierNames: [(ShortcutModifiers, String)] = [
        (.control, "ctrl"), (.option, "opt"), (.shift, "shift"), (.command, "cmd")
    ]

    private static let keyNames: [String: String] = {
        var names: [String: String] = [
            ShortcutKey.returnKey: "return",
            ShortcutKey.backspace: "delete",
            ShortcutKey.forwardDelete: "forwarddelete",
            ShortcutKey.home: "home",
            "\u{F72B}": "end",
            ShortcutKey.upArrow: "up",
            ShortcutKey.downArrow: "down",
            ShortcutKey.leftArrow: "left",
            ShortcutKey.rightArrow: "right",
            ShortcutKey.pageUp: "pageup",
            ShortcutKey.pageDown: "pagedown",
            "\t": "tab",
            " ": "space",
            "\u{1b}": "escape",
            "+": "plus"
        ]
        let functionKeys = [
            ShortcutKey.f1, ShortcutKey.f2, ShortcutKey.f3, ShortcutKey.f4,
            ShortcutKey.f5, ShortcutKey.f6, ShortcutKey.f7, ShortcutKey.f8,
            ShortcutKey.f9, ShortcutKey.f10, ShortcutKey.f11, ShortcutKey.f12
        ]
        for (index, key) in functionKeys.enumerated() { names[key] = "F\(index + 1)" }
        return names
    }()

    private static let keysByName: [String: String] = Dictionary(
        uniqueKeysWithValues: keyNames.map { ($0.value.lowercased(), $0.key) }
    )

    /// `"cmd+shift+n"`, `"F5"`, `"opt+left"`.
    public static func text(for shortcut: KeyboardShortcut) -> String {
        let parts = modifierNames.filter { shortcut.modifiers.contains($0.0) }.map(\.1)
        return (parts + [keyNames[shortcut.key] ?? shortcut.key]).joined(separator: "+")
    }

    /// Reads what `text(for:)` writes; `nil` if it is not a key.
    public static func shortcut(from text: String) -> KeyboardShortcut? {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, !last.isEmpty else { return nil }
        var modifiers: ShortcutModifiers = []
        for part in parts.dropLast() {
            guard let modifier = modifierNames.first(where: { $0.1 == part.lowercased() })?.0 else { return nil }
            modifiers.insert(modifier)
        }
        if let named = keysByName[last.lowercased()] {
            return KeyboardShortcut(key: named, modifiers: modifiers)
        }
        guard last.count == 1 else { return nil }
        return KeyboardShortcut(key: last.lowercased(), modifiers: modifiers)
    }
}
