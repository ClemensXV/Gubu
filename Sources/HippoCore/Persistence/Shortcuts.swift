import Foundation

/// Modifier flags that survive `Codable` without importing AppKit in Core.
public struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let command = ShortcutModifiers(rawValue: 1 << 0)
    public static let shift = ShortcutModifiers(rawValue: 1 << 1)
    public static let option = ShortcutModifiers(rawValue: 1 << 2)
    public static let control = ShortcutModifiers(rawValue: 1 << 3)
}

/// One menu key equivalent: the key string AppKit expects plus modifiers.
///
/// `key` uses the same spelling as `NSMenuItem.keyEquivalent`: a lowercase
/// character, `"\r"` for Return, `"\u{8}"` for Delete, and so on.
public struct KeyboardShortcut: Codable, Hashable, Sendable {
    public var key: String
    public var modifiers: ShortcutModifiers

    public init(key: String, modifiers: ShortcutModifiers) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// Function-key spellings accepted by `NSMenuItem.keyEquivalent`.
public enum ShortcutKey {
    public static let returnKey = "\r"
    public static let backspace = "\u{8}"
    public static let upArrow = "\u{F700}"
    public static let f1 = "\u{F704}"
    public static let f2 = "\u{F705}"
    public static let f3 = "\u{F706}"
    public static let f4 = "\u{F707}"
    public static let f5 = "\u{F708}"
    public static let f6 = "\u{F709}"
    public static let f7 = "\u{F70A}"
    public static let f8 = "\u{F70B}"
    public static let f9 = "\u{F70C}"
    public static let f10 = "\u{F70D}"
    public static let f11 = "\u{F70E}"
    public static let f12 = "\u{F70F}"

    public static let functionKeys: Set<String> = [
        f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    ]

    public static func isFunctionKey(_ key: String) -> Bool {
        functionKeys.contains(key)
    }
}

/// Ready-made shortcut layouts.
public enum ShortcutPreset: String, CaseIterable, Codable, Sendable {
    case standard
    case classicCommander

    public var title: String {
        switch self {
        case .standard: return NSLocalizedString("Hippo Default", comment: "Shortcut preset name")
        case .classicCommander: return NSLocalizedString("Classic Commander", comment: "Shortcut preset name")
        }
    }

    public var detail: String {
        switch self {
        case .standard:
            return NSLocalizedString("Hippo's own keys, as close to Finder as a two-pane manager allows.", comment: "Shortcut preset description")
        case .classicCommander:
            return NSLocalizedString(
                "Classic two-pane function keys: F3 view, F5 copy, F6 move, F7 new folder, F8 delete, F2 refresh.",
                comment: "Shortcut preset description"
            )
        }
    }
}

/// Commands whose shortcuts can be customized.
public enum ShortcutCommand: String, CaseIterable, Codable, Sendable {
    case openItem
    case goUp
    case newFolder
    case rename
    case duplicate
    case moveToTrash
    case quickLook
    case getInfo
    case editSelection
    case calculateFolderSize
    case findInFolder
    case advancedSearch
    case refresh
    case toggleHidden
    case copyToOtherPane
    case moveToOtherPane
    case activity
    case singlePane
    case swapPanes

    public var title: String {
        switch self {
        case .openItem: return NSLocalizedString("Open", comment: "Shortcut command name")
        case .goUp: return NSLocalizedString("Enclosing Folder", comment: "Shortcut command name")
        case .newFolder: return NSLocalizedString("New Folder", comment: "Shortcut command name")
        case .rename: return NSLocalizedString("Rename", comment: "Shortcut command name")
        case .duplicate: return NSLocalizedString("Duplicate", comment: "Shortcut command name")
        case .moveToTrash: return NSLocalizedString("Move to Trash", comment: "Shortcut command name")
        case .quickLook: return NSLocalizedString("Quick Look", comment: "Shortcut command name")
        case .getInfo: return NSLocalizedString("Get Info", comment: "Shortcut command name")
        case .editSelection: return NSLocalizedString("Edit", comment: "Shortcut command name")
        case .calculateFolderSize: return NSLocalizedString("Calculate Folder Size", comment: "Shortcut command name")
        case .findInFolder: return NSLocalizedString("Find in Folder", comment: "Shortcut command name")
        case .advancedSearch: return NSLocalizedString("Advanced Search", comment: "Shortcut command name")
        case .refresh: return NSLocalizedString("Refresh", comment: "Shortcut command name")
        case .toggleHidden: return NSLocalizedString("Show Hidden Files", comment: "Shortcut command name")
        case .copyToOtherPane: return NSLocalizedString("Copy to Other Pane", comment: "Shortcut command name")
        case .moveToOtherPane: return NSLocalizedString("Move to Other Pane", comment: "Shortcut command name")
        case .activity: return NSLocalizedString("Activity", comment: "Shortcut command name")
        case .singlePane: return NSLocalizedString("Single Pane", comment: "Shortcut command name")
        case .swapPanes: return NSLocalizedString("Swap Panes", comment: "Shortcut command name")
        }
    }

    /// The menu item this command belongs to, named as the shortcut window
    /// names every menu item: its action's selector.
    public var menuID: String {
        switch self {
        case .openItem: return "openSelection:"
        case .goUp: return "goUp:"
        case .newFolder: return "newFolder:"
        case .rename: return "renameSelection:"
        case .duplicate: return "duplicateSelection:"
        case .moveToTrash: return "moveToTrash:"
        case .quickLook: return "quickLook:"
        case .getInfo: return "showInfo:"
        case .editSelection: return "editSelection:"
        case .calculateFolderSize: return "calculateFolderSizes:"
        case .findInFolder: return "find:"
        case .advancedSearch: return "showAdvancedSearch:"
        case .refresh: return "refresh:"
        case .toggleHidden: return "toggleHiddenFiles:"
        case .copyToOtherPane: return "copyToOtherPane:"
        case .moveToOtherPane: return "moveToOtherPane:"
        case .activity: return "showActivity:"
        case .singlePane: return "toggleSinglePane:"
        case .swapPanes: return "swapPanes:"
        }
    }

    public var defaultShortcut: KeyboardShortcut? {
        switch self {
        case .openItem:
            return KeyboardShortcut(key: "o", modifiers: [.command])
        case .goUp:
            return KeyboardShortcut(key: ShortcutKey.upArrow, modifiers: [.command])
        case .newFolder:
            return KeyboardShortcut(key: "n", modifiers: [.command, .shift])
        case .rename:
            return KeyboardShortcut(key: "\r", modifiers: [])
        case .duplicate:
            return KeyboardShortcut(key: "d", modifiers: [.command])
        case .moveToTrash:
            return KeyboardShortcut(key: "\u{8}", modifiers: [.command])
        case .quickLook:
            return KeyboardShortcut(key: "y", modifiers: [.command])
        case .getInfo:
            return KeyboardShortcut(key: "i", modifiers: [.command])
        case .editSelection:
            return KeyboardShortcut(key: "e", modifiers: [.command])
        case .calculateFolderSize:
            return KeyboardShortcut(key: "s", modifiers: [.command, .shift])
        case .findInFolder:
            return KeyboardShortcut(key: "f", modifiers: [.command])
        case .advancedSearch:
            return KeyboardShortcut(key: "f", modifiers: [.command, .shift])
        case .refresh:
            return KeyboardShortcut(key: "r", modifiers: [.command])
        case .toggleHidden:
            return KeyboardShortcut(key: ".", modifiers: [.command, .shift])
        case .copyToOtherPane:
            return KeyboardShortcut(key: "c", modifiers: [.command, .control])
        case .moveToOtherPane:
            return KeyboardShortcut(key: "m", modifiers: [.command, .control])
        case .activity:
            return KeyboardShortcut(key: "a", modifiers: [.command, .option])
        case .singlePane:
            return KeyboardShortcut(key: "\\", modifiers: [.command])
        case .swapPanes:
            return KeyboardShortcut(key: "x", modifiers: [.command, .shift])
        }
    }

    /// The shortcut this command gets in a preset.
    public func shortcut(in preset: ShortcutPreset) -> KeyboardShortcut? {
        switch preset {
        case .standard:
            return defaultShortcut
        case .classicCommander:
            return classicCommanderShortcut
        }
    }

    /// Function-key layout modelled on classic two-pane commanders.
    private var classicCommanderShortcut: KeyboardShortcut? {
        switch self {
        case .openItem:
            return KeyboardShortcut(key: ShortcutKey.returnKey, modifiers: [])
        case .goUp:
            return KeyboardShortcut(key: ShortcutKey.backspace, modifiers: [])
        case .newFolder:
            return KeyboardShortcut(key: ShortcutKey.f7, modifiers: [])
        case .rename:
            return KeyboardShortcut(key: ShortcutKey.f6, modifiers: [.shift])
        case .duplicate:
            return KeyboardShortcut(key: ShortcutKey.f5, modifiers: [.shift])
        case .moveToTrash:
            return KeyboardShortcut(key: ShortcutKey.f8, modifiers: [])
        case .quickLook:
            return KeyboardShortcut(key: ShortcutKey.f3, modifiers: [])
        case .getInfo:
            return KeyboardShortcut(key: "\r", modifiers: [.option])
        case .editSelection:
            return KeyboardShortcut(key: ShortcutKey.f4, modifiers: [])
        case .calculateFolderSize:
            return KeyboardShortcut(key: "s", modifiers: [.command, .shift])
        case .findInFolder:
            return KeyboardShortcut(key: "f", modifiers: [.control])
        case .advancedSearch:
            return KeyboardShortcut(key: ShortcutKey.f7, modifiers: [.option])
        case .refresh:
            return KeyboardShortcut(key: ShortcutKey.f2, modifiers: [])
        case .toggleHidden:
            return KeyboardShortcut(key: "h", modifiers: [.control])
        case .copyToOtherPane:
            return KeyboardShortcut(key: ShortcutKey.f5, modifiers: [])
        case .moveToOtherPane:
            return KeyboardShortcut(key: ShortcutKey.f6, modifiers: [])
        case .activity:
            return KeyboardShortcut(key: ShortcutKey.f12, modifiers: [])
        case .singlePane:
            return KeyboardShortcut(key: ShortcutKey.f11, modifiers: [])
        case .swapPanes:
            return KeyboardShortcut(key: "u", modifiers: [.control])
        }
    }
}

/// Stores user overrides for menu shortcuts in `UserDefaults`.
///
/// A missing entry means “use the default”; an entry with a `nil` key means the
/// user cleared the shortcut, so no default comes back.
public final class ShortcutStore: @unchecked Sendable {
    private struct Stored: Codable, Equatable {
        var key: String?
        var modifiers: ShortcutModifiers
    }

    /// A shortcut layout saved under a name: a preset to start from plus the
    /// keys changed on top of it.
    private struct Layout: Codable {
        var preset: ShortcutPreset
        var overrides: [String: Stored]
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private let queue = DispatchQueue(label: "dev.hippo.shortcuts")

    public init(defaults: UserDefaults = .standard, storageKey: String = "Hippo.shortcuts") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    /// Currently selected base layout.
    public var preset: ShortcutPreset {
        queue.sync { loadPreset() }
    }

    /// Switches layout and drops per-command overrides, so the result is a
    /// complete, predictable preset.
    public func setPreset(_ preset: ShortcutPreset) {
        queue.sync {
            defaults.set(preset.rawValue, forKey: presetKey)
            defaults.removeObject(forKey: storageKey)
            defaults.removeObject(forKey: activeKey)
        }
    }

    /// The effective shortcut, or `nil` when the command has none.
    public func shortcut(for command: ShortcutCommand) -> KeyboardShortcut? {
        queue.sync {
            if let stored = loadMap()[command.menuID] {
                guard let key = stored.key else { return nil }
                return KeyboardShortcut(key: key, modifiers: stored.modifiers)
            }
            return command.shortcut(in: loadPreset())
        }
    }

    public func isCustomized(_ command: ShortcutCommand) -> Bool {
        isCustomized(id: command.menuID)
    }

    /// Overrides a command; pass `nil` to remove its shortcut.
    public func set(_ shortcut: KeyboardShortcut?, for command: ShortcutCommand) {
        set(shortcut, forID: command.menuID)
    }

    public func reset(_ command: ShortcutCommand) {
        reset(id: command.menuID)
    }

    /// Restore the selected preset's values, keeping the preset choice.
    public func resetAll() {
        queue.sync {
            defaults.removeObject(forKey: storageKey)
            saveActiveLayout()
        }
    }

    // MARK: - Any menu item

    /// The shortcut a menu item gets, given the key it was built with.
    /// Order: the user's own key, then the preset's, then the built-in one.
    public func shortcut(forID id: String, builtIn: KeyboardShortcut?) -> KeyboardShortcut? {
        queue.sync {
            if let stored = loadMap()[id] {
                guard let key = stored.key else { return nil }
                return KeyboardShortcut(key: key, modifiers: stored.modifiers)
            }
            let preset = loadPreset()
            if preset != .standard,
               let command = ShortcutCommand.allCases.first(where: { $0.menuID == id }) {
                return command.shortcut(in: preset)
            }
            return builtIn
        }
    }

    public func isCustomized(id: String) -> Bool {
        queue.sync { loadMap()[id] != nil }
    }

    /// Gives a menu item its own key; `nil` removes its shortcut.
    public func set(_ shortcut: KeyboardShortcut?, forID id: String) {
        queue.sync {
            var map = loadMap()
            map[id] = Stored(key: shortcut?.key, modifiers: shortcut?.modifiers ?? [])
            save(map)
            saveActiveLayout()
        }
    }

    /// Back to the preset's or built-in key for this item.
    public func reset(id: String) {
        queue.sync {
            var map = loadMap()
            map.removeValue(forKey: id)
            save(map)
            saveActiveLayout()
        }
    }

    // MARK: - Named layouts

    /// The saved layout in use, or `nil` when a preset is used as it is.
    public var activeLayoutName: String? {
        queue.sync { defaults.string(forKey: activeKey) }
    }

    /// Names of the saved layouts, sorted.
    public var layoutNames: [String] {
        queue.sync { loadLayouts().keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    }

    /// Whether keys were changed since the preset or saved layout was chosen.
    public var hasUnsavedChanges: Bool {
        queue.sync { defaults.string(forKey: activeKey) == nil && !loadMap().isEmpty }
    }

    /// Saves the current keys under a name (replacing a layout of that name)
    /// and makes it the one in use; later changes go into it.
    public func saveLayout(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        queue.sync {
            var layouts = loadLayouts()
            layouts[name] = Layout(preset: loadPreset(), overrides: loadMap())
            saveLayouts(layouts)
            defaults.set(name, forKey: activeKey)
        }
    }

    /// Switches to a saved layout.
    @discardableResult
    public func useLayout(named name: String) -> Bool {
        queue.sync {
            guard let layout = loadLayouts()[name] else { return false }
            defaults.set(layout.preset.rawValue, forKey: presetKey)
            save(layout.overrides)
            defaults.set(name, forKey: activeKey)
            return true
        }
    }

    /// Deletes a saved layout; the keys in use stay as they are.
    public func deleteLayout(named name: String) {
        queue.sync {
            var layouts = loadLayouts()
            layouts.removeValue(forKey: name)
            saveLayouts(layouts)
            if defaults.string(forKey: activeKey) == name {
                defaults.removeObject(forKey: activeKey)
            }
        }
    }

    public func renameLayout(_ name: String, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != name else { return }
        queue.sync {
            var layouts = loadLayouts()
            guard let layout = layouts.removeValue(forKey: name) else { return }
            layouts[newName] = layout
            saveLayouts(layouts)
            if defaults.string(forKey: activeKey) == name {
                defaults.set(newName, forKey: activeKey)
            }
        }
    }

    private var activeKey: String { storageKey + ".activeLayout" }
    private var layoutsKey: String { storageKey + ".layouts" }

    /// Keeps the layout in use in step with every change (call on the queue).
    private func saveActiveLayout() {
        guard let name = defaults.string(forKey: activeKey) else { return }
        var layouts = loadLayouts()
        layouts[name] = Layout(preset: loadPreset(), overrides: loadMap())
        saveLayouts(layouts)
    }

    private func loadLayouts() -> [String: Layout] {
        guard let data = defaults.data(forKey: layoutsKey),
              let layouts = try? JSONDecoder().decode([String: Layout].self, from: data) else { return [:] }
        return layouts
    }

    private func saveLayouts(_ layouts: [String: Layout]) {
        guard let data = try? JSONEncoder().encode(layouts) else { return }
        defaults.set(data, forKey: layoutsKey)
    }

    /// Another command that would receive the same user-visible shortcut.
    public func conflictingCommand(
        for shortcut: KeyboardShortcut,
        excluding command: ShortcutCommand
    ) -> ShortcutCommand? {
        ShortcutCommand.allCases.first { other in
            other != command && self.shortcut(for: other) == shortcut
        }
    }

    private var presetKey: String {
        storageKey + ".preset"
    }

    private func loadPreset() -> ShortcutPreset {
        guard let raw = defaults.string(forKey: presetKey),
              let preset = ShortcutPreset(rawValue: raw) else {
            return .standard
        }
        return preset
    }

    private func loadMap() -> [String: Stored] {
        guard let data = defaults.data(forKey: storageKey),
              let map = try? JSONDecoder().decode([String: Stored].self, from: data) else {
            return [:]
        }
        // Keys saved before every menu item could be changed used the
        // command's name; they now use the menu item's.
        var migrated: [String: Stored] = [:]
        for (key, value) in map {
            migrated[ShortcutCommand(rawValue: key)?.menuID ?? key] = value
        }
        return migrated
    }

    private func save(_ map: [String: Stored]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
