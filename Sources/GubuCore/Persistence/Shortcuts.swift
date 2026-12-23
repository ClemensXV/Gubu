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
    public static let escape = "\u{1B}"
    public static let forwardDelete = "\u{7F}"
    public static let home = "\u{F729}"
    public static let upArrow = "\u{F700}"
    public static let downArrow = "\u{F701}"
    public static let leftArrow = "\u{F702}"
    public static let rightArrow = "\u{F703}"
    public static let pageUp = "\u{F72C}"
    public static let pageDown = "\u{F72D}"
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

    /// The characters of a US keyboard by key code.
    private static let ansiKeys: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x",
        8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
        16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l",
        38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "n", 46: "m", 47: ".", 50: "`"
    ]

    /// The key a shortcut is kept under: the character the key types without
    /// modifiers on the keyboard layout in use, as menus match by it (the key
    /// marked Z is Z on a German keyboard, not Y). Where that is no Latin
    /// letter or sign, as on a Russian layout, it is the US key in its place.
    public static func recorded(typed: String?, code: UInt16) -> String? {
        if let typed = typed?.lowercased(), typed.unicodeScalars.count == 1, let scalar = typed.unicodeScalars.first,
           scalar.value > 0x20, scalar.value != 0x7F, scalar.value < 0x250 || (0xF700...0xF8FF).contains(scalar.value) {
            return typed
        }
        return ansiKeys[code]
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

    /// The first key this command gets in a preset.
    public func shortcut(in preset: ShortcutPreset) -> KeyboardShortcut? {
        if let keys = preset.keys[menuID] { return keys.first }
        return defaultShortcut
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
        /// The second key; layouts saved before commands could have two
        /// keys have none.
        var second: KeyboardShortcut?

        init(_ keys: [KeyboardShortcut]) {
            key = keys.first?.key
            modifiers = keys.first?.modifiers ?? []
            second = keys.count > 1 ? keys[1] : nil
        }

        var keys: [KeyboardShortcut] {
            guard let key else { return [] }
            return [KeyboardShortcut(key: key, modifiers: modifiers)] + (second.map { [$0] } ?? [])
        }
    }

    /// A shortcut layout saved under a name: a preset to start from plus the
    /// keys changed on top of it.
    private struct Layout: Codable {
        var preset: ShortcutPreset
        var overrides: [String: Stored]
    }

    private let defaults: UserDefaults
    private let storageKey: String
    private let queue = DispatchQueue(label: "dev.gubu.shortcuts")

    /// Turns a key a layout names into the one it is on the keyboard in use
    /// (⌘[ is ⌘Ö on a German one). Not for the user's own keys: those are
    /// kept as typed. The app sets it; without it keys stay as named.
    public var localize: ((KeyboardShortcut) -> KeyboardShortcut)?

    private func localized(_ keys: [KeyboardShortcut]) -> [KeyboardShortcut] {
        localize.map { keys.map($0) } ?? keys
    }

    public init(defaults: UserDefaults = .standard, storageKey: String = "Gubu.shortcuts") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    /// Currently selected base layout.
    public var preset: ShortcutPreset {
        queue.sync { loadPreset() }
    }

    /// Switches to a ready-made layout as it comes with Gubu. The user's own
    /// keys stay in the layout they are saved in.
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
            if let stored = loadMap()[command.menuID] { return stored.keys.first }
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

    /// The first key a menu item gets, given the key it was built with.
    /// Order: the user's own key, then the preset's, then the built-in one.
    public func shortcut(forID id: String, builtIn: KeyboardShortcut?) -> KeyboardShortcut? {
        keys(forID: id, builtIn: builtIn).first
    }

    /// The keys a menu item gets, at most two: the user's own, else the
    /// preset's, else the one it was built with.
    public func keys(forID id: String, builtIn: KeyboardShortcut?) -> [KeyboardShortcut] {
        if let stored = queue.sync(execute: { effectiveMap()[id] }) { return stored.keys }
        return defaultKeys(forID: id, builtIn: builtIn)
    }

    /// The keys a menu item has in the layout before the user changes any.
    public func defaultKeys(forID id: String, builtIn: KeyboardShortcut?) -> [KeyboardShortcut] {
        localized(preset.keys[id] ?? (builtIn.map { [$0] } ?? []))
    }

    /// Those keys as the layout names them, whatever the keyboard.
    public func namedKeys(forID id: String, builtIn: KeyboardShortcut?) -> [KeyboardShortcut] {
        preset.keys[id] ?? (builtIn.map { [$0] } ?? [])
    }

    /// The keys of every menu item, with each key going to one item only.
    /// A key the user chose wins over the preset's, and the preset's over
    /// the one another item was built with: a preset can so give ⌥← to one
    /// command without naming the command that had it before. A command can
    /// have more than two here, with the preset's `extraKeys`.
    public func resolvedKeys(for items: [(id: String, builtIn: KeyboardShortcut?)]) -> [String: [KeyboardShortcut]] {
        let layout = self.preset
        let preset = layout.keys.mapValues(localized)
        let extra = layout.extraKeys.mapValues(localized)
        let builtIns = items.map { localized($0.builtIn.map { [$0] } ?? []) }
        return queue.sync {
            let map = effectiveMap()
            var taken = Set<KeyboardShortcut>()
            var result: [String: [KeyboardShortcut]] = [:]
            func assign(_ keys: [KeyboardShortcut], to id: String) {
                result[id] = keys.filter { taken.insert($0).inserted }
            }
            for item in items {
                if let stored = map[item.id] { assign(stored.keys, to: item.id) }
            }
            for item in items where result[item.id] == nil {
                if let keys = preset[item.id] { assign(keys, to: item.id) }
            }
            for (item, builtIn) in zip(items, builtIns) where result[item.id] == nil {
                assign(builtIn, to: item.id)
            }
            // Last, so they never take a key away from another command.
            for item in items {
                guard let keys = extra[item.id], result[item.id]?.isEmpty == false else { continue }
                result[item.id, default: []] += keys.filter { taken.insert($0).inserted }
            }
            return result
        }
    }

    public func isCustomized(id: String) -> Bool {
        queue.sync { effectiveMap()[id] != nil }
    }

    /// Gives a menu item its own key; `nil` removes its shortcuts.
    public func set(_ shortcut: KeyboardShortcut?, forID id: String) {
        setKeys(shortcut.map { [$0] } ?? [], forID: id)
    }

    /// Gives a menu item its own keys: none, one or two.
    public func setKeys(_ keys: [KeyboardShortcut], forID id: String) {
        var unique: [KeyboardShortcut] = []
        for key in keys where !unique.contains(key) { unique.append(key) }
        queue.sync {
            if Self.layoutIndependentIDs.contains(id) {
                var map = loadGlobalMap()
                map[id] = Stored(Array(unique.prefix(2)))
                saveGlobal(map)
                return
            }
            var map = loadMap()
            map[id] = Stored(Array(unique.prefix(2)))
            save(map)
            saveActiveLayout()
        }
    }

    /// Back to the preset's or built-in key for this item.
    public func reset(id: String) {
        queue.sync {
            if Self.layoutIndependentIDs.contains(id) {
                var map = loadGlobalMap()
                map.removeValue(forKey: id)
                saveGlobal(map)
                return
            }
            var map = loadMap()
            map.removeValue(forKey: id)
            save(map)
            saveActiveLayout()
        }
    }

    // MARK: - Switching layouts

    /// The command that switches to the next layout. Its key belongs to no
    /// layout: it has to stay the same in all of them, or the first press
    /// would take away the key for the second.
    public static let nextLayoutCommandID = "useNextShortcutLayout:"
    static let layoutIndependentIDs: Set<String> = [nextLayoutCommandID]

    /// A layout to choose: a ready-made one or one saved under a name.
    public enum LayoutChoice: Equatable, Sendable {
        case preset(ShortcutPreset)
        case saved(String)

        public var title: String {
            switch self {
            case .preset(let preset): return preset.title
            case .saved(let name): return name
            }
        }

        /// What sets a ready-made layout apart, in a few words.
        public var summary: String? {
            guard case .preset(let preset) = self else { return nil }
            return preset.summary
        }
    }

    /// Every layout, in the order the shortcuts window lists them.
    public var layoutChoices: [LayoutChoice] {
        ShortcutPreset.allCases.map(LayoutChoice.preset) + layoutNames.map(LayoutChoice.saved)
    }

    /// The layout in use.
    public var currentLayout: LayoutChoice {
        if let name = activeLayoutName { return .saved(name) }
        return .preset(preset)
    }

    public func use(_ choice: LayoutChoice) {
        switch choice {
        case .preset(let preset): setPreset(preset)
        case .saved(let name): useLayout(named: name)
        }
    }

    /// Switches to the layout after the one in use, and from the last to
    /// the first. Returns it.
    @discardableResult
    public func useNextLayout() -> LayoutChoice {
        let choices = layoutChoices
        let index = choices.firstIndex(of: currentLayout) ?? -1
        let next = choices[(index + 1) % choices.count]
        use(next)
        return next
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

    /// Keys changed in a ready-made layout by a Gubu that did not make a
    /// copy of it yet go into one now. Those that are no change are dropped.
    public func moveChangesIntoCopy(of items: [(id: String, builtIn: KeyboardShortcut?)]) {
        guard activeLayoutName == nil else { return }
        for item in items where isCustomized(id: item.id) && !Self.layoutIndependentIDs.contains(item.id)
            && keys(forID: item.id, builtIn: item.builtIn) == defaultKeys(forID: item.id, builtIn: item.builtIn) {
            queue.sync {
                var map = loadMap()
                map.removeValue(forKey: item.id)
                save(map)
            }
        }
        queue.sync { saveActiveLayout() }
    }

    /// “Copy of Gubu Default”, with a number when there is one already.
    private func copyName(of preset: ShortcutPreset, besides taken: [String: Layout]) -> String {
        let name = String(format: NSLocalizedString("Copy of %@", comment: "Name of the user's changed copy of a ready-made shortcut layout; that layout's name"), preset.title)
        return taken[name] == nil ? name : (2...).lazy.map { "\(name) \($0)" }.first { taken[$0] == nil } ?? name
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

    /// Deletes a saved layout. If it is the one in use, the ready-made one
    /// it was made from is used again.
    public func deleteLayout(named name: String) {
        queue.sync {
            var layouts = loadLayouts()
            layouts.removeValue(forKey: name)
            saveLayouts(layouts)
            if defaults.string(forKey: activeKey) == name {
                defaults.removeObject(forKey: activeKey)
                defaults.removeObject(forKey: storageKey)
            }
        }
    }

    /// Nothing happens when another layout has the new name.
    public func renameLayout(_ name: String, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != name else { return }
        queue.sync {
            var layouts = loadLayouts()
            guard layouts[newName] == nil, let layout = layouts.removeValue(forKey: name) else { return }
            layouts[newName] = layout
            saveLayouts(layouts)
            if defaults.string(forKey: activeKey) == name {
                defaults.set(newName, forKey: activeKey)
            }
        }
    }

    // MARK: - Layout files

    /// The layout in use as a file: its name (the preset's title when no
    /// saved layout is in use), its preset and the keys changed on top.
    public func exportedLayout() -> ShortcutLayoutFile {
        queue.sync {
            let preset = loadPreset()
            return ShortcutLayoutFile(
                name: defaults.string(forKey: activeKey) ?? preset.title,
                preset: preset,
                keys: loadMap().mapValues(\.keys)
            )
        }
    }

    /// Saves a layout read from a file under a name (replacing a layout of
    /// that name) and makes it the one in use.
    public func importLayout(_ file: ShortcutLayoutFile, named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var overrides: [String: Stored] = [:]
        for (id, keys) in file.keys where !Self.layoutIndependentIDs.contains(id) {
            var unique: [KeyboardShortcut] = []
            for key in keys where !unique.contains(key) { unique.append(key) }
            overrides[id] = Stored(Array(unique.prefix(2)))
        }
        queue.sync {
            var layouts = loadLayouts()
            layouts[name] = Layout(preset: file.preset, overrides: overrides)
            saveLayouts(layouts)
            defaults.set(file.preset.rawValue, forKey: presetKey)
            save(overrides)
            defaults.set(name, forKey: activeKey)
        }
    }

    private var activeKey: String { storageKey + ".activeLayout" }
    private var layoutsKey: String { storageKey + ".layouts" }

    /// Keeps the layout in use in step with every change (call on the queue).
    /// The ready-made ones never change: the first change to one makes a copy
    /// of it, which is used from then on.
    private func saveActiveLayout() {
        var layouts = loadLayouts()
        let preset = loadPreset()
        let map = loadMap()
        let active = defaults.string(forKey: activeKey)
        if active == nil, map.isEmpty { return }
        let name = active ?? copyName(of: preset, besides: layouts)
        layouts[name] = Layout(preset: preset, overrides: map)
        saveLayouts(layouts)
        if active == nil { defaults.set(name, forKey: activeKey) }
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

    /// Keys that hold in every layout (see `layoutIndependentIDs`).
    private var globalKey: String { storageKey + ".allLayouts" }

    private func loadGlobalMap() -> [String: Stored] {
        guard let data = defaults.data(forKey: globalKey),
              let map = try? JSONDecoder().decode([String: Stored].self, from: data) else { return [:] }
        return map
    }

    private func saveGlobal(_ map: [String: Stored]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: globalKey)
    }

    /// The user's own keys: those of the layout, and those for all layouts.
    private func effectiveMap() -> [String: Stored] {
        loadMap().merging(loadGlobalMap()) { _, global in global }
    }

    private func save(_ map: [String: Stored]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
