import Foundation

/// A shortcut layout as a file to keep or pass on: the ready-made layout it
/// builds on and the keys changed on top of it.
///
/// Keys are written as text a person can read and edit, such as
/// `"cmd+shift+n"`, `"F5"` or `"opt+left"`. A file lists every command
/// with the keys it has, so it shows what there is to change; on import,
/// a command takes its keys from the file when they differ from what the
/// layout gives it anyway, or when the file marks them as changed.
public struct ShortcutLayoutFile: Equatable, Sendable {
    public static let formatName = "dev.gubu.shortcut-layout"
    public static let currentVersion = 2
    public static let fileExtension = "json"

    /// One command as the file lists it.
    public struct Command: Equatable, Sendable {
        /// The menu item's shortcut ID.
        public var id: String
        /// Where it is in the menu bar, for the reader; not read back.
        public var menu: String?
        public var keys: [KeyboardShortcut]
        /// The keys were changed from those of the preset.
        public var changed: Bool

        public init(id: String, menu: String?, keys: [KeyboardShortcut], changed: Bool) {
            self.id = id
            self.menu = menu
            self.keys = keys
            self.changed = changed
        }
    }

    public var name: String
    public var preset: ShortcutPreset
    /// Changed keys by menu item ID; an empty list takes the item's keys away.
    public var keys: [String: [KeyboardShortcut]]
    /// Every command with its keys, in menu order; written instead of
    /// `keys` when present.
    public var commands: [Command]

    public init(name: String, preset: ShortcutPreset, keys: [String: [KeyboardShortcut]], commands: [Command] = []) {
        self.name = name
        self.preset = preset
        self.keys = keys
        self.commands = commands
    }

    /// The keys to keep as the user's own: the file's changed keys, plus
    /// every listed command whose keys are marked changed or differ from
    /// `defaultKeys`, the keys the preset gives that command.
    public func changedKeys(defaultKeys: (String) -> [KeyboardShortcut]) -> [String: [KeyboardShortcut]] {
        var result = keys
        for command in commands where command.changed || command.keys != defaultKeys(command.id) {
            result[command.id] = command.keys
        }
        return result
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

    private struct ListedCommand: Codable {
        var id: String
        var menu: String?
        var keys: [String]
        var changed: Bool?
    }

    private struct Contents: Codable {
        var format: String
        var version: Int
        var name: String
        var preset: String
        var about: String?
        var keys: [String: [String]]?
        var commands: [ListedCommand]?
    }

    static let about = "Every command with its keys (at most two). Change the keys of any command and import the file: keys that differ from those of the preset become your own. Keys are written like cmd+shift+n, opt+left, ctrl+F5 or return; an empty list [] takes a command's keys away."

    public func data() -> Data {
        let contents = Contents(
            format: Self.formatName,
            version: Self.currentVersion,
            name: name,
            preset: preset.rawValue,
            about: commands.isEmpty ? nil : Self.about,
            keys: commands.isEmpty ? keys.mapValues { $0.map(Self.text(for:)) } : nil,
            commands: commands.isEmpty ? nil : commands.map {
                ListedCommand(id: $0.id, menu: $0.menu, keys: $0.keys.map(Self.text(for:)), changed: $0.changed ? true : nil)
            }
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
        func read(_ texts: [String]) throws -> [KeyboardShortcut] {
            try texts.map { text in
                guard let key = Self.shortcut(from: text) else { throw ReadError.unknownKey(text) }
                return key
            }
        }
        var keys: [String: [KeyboardShortcut]] = [:]
        for (id, texts) in contents.keys ?? [:] {
            keys[id] = try read(texts)
        }
        let commands = try (contents.commands ?? []).map {
            Command(id: $0.id, menu: $0.menu, keys: try read($0.keys), changed: $0.changed ?? false)
        }
        self.init(name: contents.name, preset: preset, keys: keys, commands: commands)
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
