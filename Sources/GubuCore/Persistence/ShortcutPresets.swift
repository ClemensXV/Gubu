import Foundation

/// Ready-made shortcut layouts.
public enum ShortcutPreset: String, CaseIterable, Codable, Sendable {
    case standard
    /// Classic Commander Windows Style; the only commander layout up to
    /// Gubu 0.5.0, so the stored name stays.
    case classicCommander
    case classicCommanderMac
    case windowsLinux

    /// Layouts with Total Commander's function keys.
    public var isCommander: Bool {
        switch self {
        case .classicCommander, .classicCommanderMac: return true
        case .standard, .windowsLinux: return false
        }
    }

    public var title: String {
        switch self {
        case .standard: return NSLocalizedString("Gubu Default", comment: "Shortcut preset name")
        case .classicCommander: return NSLocalizedString("Classic Commander Windows Style", comment: "Shortcut preset name")
        case .classicCommanderMac: return NSLocalizedString("Classic Commander Mac Style", comment: "Shortcut preset name")
        case .windowsLinux: return NSLocalizedString("Windows and Linux", comment: "Shortcut preset name")
        }
    }

    /// What sets the layout apart, in a few words: shown under its name
    /// where a layout is chosen.
    public var summary: String {
        switch self {
        case .standard: return NSLocalizedString("As close to Finder as possible", comment: "Shortcut preset, short")
        case .classicCommander: return NSLocalizedString("Ctrl stays ⌃: ⌃C, ⌃L, ⌃U, ⌃D. Mac keys such as ⌘C work too", comment: "Shortcut preset, short")
        case .classicCommanderMac: return NSLocalizedString("Ctrl becomes ⌘: ⌘C, ⌘L, ⌘U, ⌘D", comment: "Shortcut preset, short")
        case .windowsLinux: return NSLocalizedString("As in Windows Explorer, with ⌘ for Ctrl", comment: "Shortcut preset, short")
        }
    }

    public var detail: String {
        switch self {
        case .standard:
            return NSLocalizedString(
                "Gubu's own keys, as close to Finder as a two-pane manager allows. F5 and F6 copy and move to the other pane as well.",
                comment: "Shortcut preset description"
            )
        case .classicCommander:
            return NSLocalizedString(
                "Total Commander's keys as on Windows, with Ctrl as ⌃ throughout: ⌃C copy, ⌃V paste, ⌃Z undo, ⌃T new tab. The ⌘ keys of the Mac work as well. F3 view, F4 edit, F5 copy, F6 move, F7 new folder, F8 delete.",
                comment: "Shortcut preset description"
            )
        case .classicCommanderMac:
            return NSLocalizedString(
                "Total Commander's keys with ⌘ in place of Ctrl: ⌘L folder size, ⌘U swap sides, ⌘D favorites, ⌘O terminal. Where ⌘ has another meaning on the Mac, ⌃ stays: ⌃Q preview, ⌃M rename several, ⌃⇥ next tab. F3 view, F4 edit, F5 copy, F6 move, F7 new folder, F8 delete.",
                comment: "Shortcut preset description"
            )
        case .windowsLinux:
            return NSLocalizedString(
                "As in Windows Explorer and the Linux file managers, with ⌘ in place of Ctrl: F2 rename, Return open, ⌦ delete, F5 refresh, ⌥↑ enclosing folder.",
                comment: "Shortcut preset description"
            )
        }
    }

    /// The keys this layout gives menu items, by the item's shortcut ID (its
    /// action's selector, plus its represented value if it has one). The
    /// first key is the one the menu shows; a second one works as well. An
    /// item that is not listed keeps the key it was built with, unless the
    /// layout gives that key to another item.
    public var keys: [String: [KeyboardShortcut]] {
        switch self {
        case .standard: return Self.standardKeys
        case .classicCommander: return Self.commanderKeys.merging(Self.commanderWindowsKeys) { _, windows in windows }
        case .classicCommanderMac: return Self.commanderKeys.merging(Self.commanderMacKeys) { _, mac in mac }
        case .windowsLinux: return Self.windowsLinuxKeys
        }
    }

    /// Keys that work on top of the two a command can have, for the few
    /// commands Total Commander or its relatives give another one. They cannot be changed
    /// one by one: they go when another command takes the key or the
    /// command's own keys are removed.
    public var extraKeys: [String: [KeyboardShortcut]] {
        guard isCommander else { return [:] }
        var extra = [
            "goToVolumeRoot:": [Self.key(ShortcutKey.backspace, [.control])],
            // As in Double Commander.
            "addTerminal:": [Self.key(ShortcutKey.f9)]
        ]
        if self == .classicCommander {
            extra["connectToServer:"] = [Self.key("n", [.control])]
            // Finder's keys, where Total Commander's two are taken already.
            extra["openSelection:"] = [Self.key("o", [.command])]
            extra["goUp:"] = [Self.key(ShortcutKey.upArrow, [.command])]
        }
        return extra
    }

    private static func key(_ key: String, _ modifiers: ShortcutModifiers = []) -> KeyboardShortcut {
        KeyboardShortcut(key: key, modifiers: modifiers)
    }

    /// Finder's keys are the built-in ones; the layout only adds the two
    /// function keys every two-pane manager shares.
    private static let standardKeys: [String: [KeyboardShortcut]] = [
        "copyToOtherPane:": [key("c", [.command, .control]), key(ShortcutKey.f5)],
        "moveToOtherPane:": [key("m", [.command, .control]), key(ShortcutKey.f6)],
        // ⌃\ needs four fingers on many keyboards (⌃⌥⇧7 on a German one).
        "goToVolumeRoot:": [key("\\", [.control]), key(ShortcutKey.upArrow, [.command, .control])]
    ]

    /// Total Commander's keys, with Ctrl as ⌃ and Alt as ⌥. Where a Mac
    /// key is as much a habit (⌘T, ⌘F, ⌘⌫), it stays and the commander's
    /// key is the second one.
    private static let commanderKeys: [String: [KeyboardShortcut]] = [
        "openSelection:": [key(ShortcutKey.returnKey), key(ShortcutKey.pageDown, [.control])],
        "goUp:": [key(ShortcutKey.backspace), key(ShortcutKey.pageUp, [.control])],
        "goBack:": [key(ShortcutKey.leftArrow, [.option]), key("[", [.command])],
        "goForward:": [key(ShortcutKey.rightArrow, [.option]), key("]", [.command])],
        "togglePreviewArea:": [key("q", [.control]), key("p", [.command, .shift])],
        "makeAlias:": [key(ShortcutKey.f5, [.control, .shift]), key("a", [.command, .control])],
        "openInLeftSide:": [key(ShortcutKey.leftArrow, [.control, .shift]), key(ShortcutKey.leftArrow, [.control])],
        "openInRightSide:": [key(ShortcutKey.rightArrow, [.control, .shift]), key(ShortcutKey.rightArrow, [.control])],
        "goToVolumeRoot:": [key("\\", [.control]), key(ShortcutKey.upArrow, [.command, .control])],
        "quickLook:": [key(ShortcutKey.f3), key("y", [.command])],
        "viewFile:": [key(ShortcutKey.f3, [.option])],
        "editSelection:": [key(ShortcutKey.f4), key("e", [.command])],
        "newFile:": [key(ShortcutKey.f4, [.shift]), key("n", [.command, .option])],
        "copyToOtherPane:": [key(ShortcutKey.f5)],
        "duplicateSelection:": [key(ShortcutKey.f5, [.shift]), key("d", [.command])],
        "compressSelection:": [key(ShortcutKey.f5, [.option])],
        "moveToOtherPane:": [key(ShortcutKey.f6)],
        "renameSelection:": [key(ShortcutKey.f6, [.shift]), key(ShortcutKey.f2)],
        "newFolder:": [key(ShortcutKey.f7), key("n", [.command, .shift])],
        "showAdvancedSearch:": [key(ShortcutKey.f7, [.option]), key("f", [.command, .shift])],
        "moveToTrash:": [key(ShortcutKey.f8), key(ShortcutKey.backspace, [.command])],
        "deleteImmediately:": [key(ShortcutKey.f8, [.shift]), key(ShortcutKey.backspace, [.command, .option])],
        "extractToOtherPane:": [key(ShortcutKey.f9, [.option]), key(ShortcutKey.f6, [.option])],
        "cut:": [key("x", [.command]), key("x", [.control])],
        "copy:": [key("c", [.command]), key("c", [.control])],
        "paste:": [key("v", [.command]), key("v", [.control])],
        "selectAll:": [key("a", [.command]), key("a", [.control])],
        "performMiniaturize:": [key("m", [.command]), key(ShortcutKey.escape, [.shift])],
        "showInfo:": [key(ShortcutKey.returnKey, [.option]), key("i", [.command])],
        "calculateFolderSizes:": [key("l", [.control]), key(ShortcutKey.returnKey, [.option, .shift])],
        "find:": [key("f", [.command]), key("s", [.control])],
        "refresh:": [key("r", [.control]), key("r", [.command])],
        "swapPanes:": [key("u", [.control]), key("x", [.command, .shift])],
        "batchRenameSelection:": [key("m", [.control]), key("r", [.command, .option])],
        "compareFolders:": [key(ShortcutKey.f2, [.shift]), key("b", [.command, .shift])],
        "newTab:": [key("t", [.command]), key("t", [.control])],
        "closeTab:": [key("w", [.command]), key("w", [.control])],
        "connectToServer:": [key("k", [.command]), key("f", [.control])],
        "toggleHiddenFiles:": [key(".", [.command, .shift]), key(".", [.control])],
        "addTerminal:": [key("o", [.control]), key("t", [.command, .shift])],
        "showFolderHistory:": [key(ShortcutKey.downArrow, [.option]), key("h", [.control])]
    ]

    /// Mac Style: what differs from `commanderKeys` with ⌘ for Ctrl. ⌃ stays
    /// where ⌘ would quit (Q), minimize (M), hide (H), trash (⌫), switch
    /// apps (⇥) or move in the text being typed (← →).
    private static let commanderMacKeys: [String: [KeyboardShortcut]] = [
        "openSelection:": [key(ShortcutKey.returnKey), key(ShortcutKey.pageDown, [.command])],
        "goUp:": [key(ShortcutKey.backspace), key(ShortcutKey.pageUp, [.command])],
        "makeAlias:": [key(ShortcutKey.f5, [.command, .shift]), key("a", [.command, .control])],
        "showFavoritesHotlist:": [key("d", [.command]), key("d", [.control])],
        "duplicateSelection:": [key(ShortcutKey.f5, [.shift])],
        "cut:": [key("x", [.command])],
        "copy:": [key("c", [.command])],
        "paste:": [key("v", [.command])],
        "selectAll:": [key("a", [.command])],
        "calculateFolderSizes:": [key("l", [.command]), key(ShortcutKey.returnKey, [.option, .shift])],
        "find:": [key("f", [.command])],
        "refresh:": [key("r", [.command])],
        "swapPanes:": [key("u", [.command]), key("x", [.command, .shift])],
        "newTab:": [key("t", [.command])],
        "closeTab:": [key("w", [.command])],
        "connectToServer:": [key("n", [.command]), key("k", [.command])],
        "toggleHiddenFiles:": [key(".", [.command]), key(".", [.command, .shift])],
        "addTerminal:": [key("o", [.command]), key("t", [.command, .shift])],
        "showFolderHistory:": [key(ShortcutKey.downArrow, [.option])]
    ]

    /// Windows Style: ⌃ first where `commanderKeys` puts the Mac's ⌘ key.
    /// ⌘ stays as the second key, as text fields everywhere need ⌘C.
    private static let commanderWindowsKeys: [String: [KeyboardShortcut]] = [
        "cut:": [key("x", [.control]), key("x", [.command])],
        "copy:": [key("c", [.control]), key("c", [.command])],
        "paste:": [key("v", [.control]), key("v", [.command])],
        "selectAll:": [key("a", [.control]), key("a", [.command])],
        "undo:": [key("z", [.control]), key("z", [.command])],
        "redo:": [key("y", [.control]), key("z", [.command, .shift])],
        "find:": [key("s", [.control]), key("f", [.command])],
        "newTab:": [key("t", [.control]), key("t", [.command])],
        "closeTab:": [key("w", [.control]), key("w", [.command])],
        "connectToServer:": [key("f", [.control]), key("k", [.command])],
        "toggleHiddenFiles:": [key(".", [.control]), key(".", [.command, .shift])]
    ]

    /// Explorer, GNOME Files and Dolphin agree on most of these. Ctrl
    /// becomes ⌘, which leaves most of Gubu's own keys as they are.
    private static let windowsLinuxKeys: [String: [KeyboardShortcut]] = [
        "openSelection:": [key(ShortcutKey.returnKey), key("o", [.command])],
        "renameSelection:": [key(ShortcutKey.f2)],
        "goUp:": [key(ShortcutKey.upArrow, [.option]), key(ShortcutKey.upArrow, [.command])],
        "goBack:": [key(ShortcutKey.leftArrow, [.option]), key(ShortcutKey.backspace)],
        "goForward:": [key(ShortcutKey.rightArrow, [.option]), key("]", [.command])],
        "moveToTrash:": [key(ShortcutKey.forwardDelete), key(ShortcutKey.backspace, [.command])],
        "refresh:": [key(ShortcutKey.f5), key("r", [.command])],
        "showInfo:": [key(ShortcutKey.returnKey, [.option]), key("i", [.command])],
        "goToFolder:": [key("l", [.command]), key("g", [.command, .shift])],
        "toggleHiddenFiles:": [key("h", [.control]), key(".", [.command, .shift])],
        "toggleSinglePane:": [key(ShortcutKey.f3), key("\\", [.command])],
        "addTerminal:": [key(ShortcutKey.f4), key("t", [.command, .shift])],
        "openInTerminal:": [key(ShortcutKey.f4, [.shift]), key("t", [.command, .control])],
        "toggleSidebar:": [key(ShortcutKey.f9), key("s", [.command, .option])],
        "goHome:": [key(ShortcutKey.home, [.option]), key("h", [.command, .shift])],
        "goToVolumeRoot:": [key("\\", [.control]), key(ShortcutKey.upArrow, [.command, .control])]
    ]
}
