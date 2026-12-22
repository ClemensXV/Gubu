import Foundation

/// Ready-made shortcut layouts.
public enum ShortcutPreset: String, CaseIterable, Codable, Sendable {
    case standard
    case classicCommander
    case windowsLinux

    public var title: String {
        switch self {
        case .standard: return NSLocalizedString("Gubu Default", comment: "Shortcut preset name")
        case .classicCommander: return NSLocalizedString("Classic Commander", comment: "Shortcut preset name")
        case .windowsLinux: return NSLocalizedString("Windows and Linux", comment: "Shortcut preset name")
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
                "The function keys of Total Commander and its relatives: F3 view, F4 edit, F5 copy, F6 move, F7 new folder, F8 delete. The usual Mac keys stay where they do not collide.",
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
        case .classicCommander: return Self.commanderKeys
        case .windowsLinux: return Self.windowsLinuxKeys
        }
    }

    /// Keys that work on top of the two a command can have, for the few
    /// commands Total Commander gives another one. They cannot be changed
    /// one by one: they go when another command takes the key or the
    /// command's own keys are removed.
    public var extraKeys: [String: [KeyboardShortcut]] {
        guard self == .classicCommander else { return [:] }
        return [
            "connectToServer:": [Self.key("n", [.control])],
            "goToVolumeRoot:": [Self.key(ShortcutKey.backspace, [.control])]
        ]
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
        "addTerminal:": [key("o", [.control]), key("t", [.command, .shift])]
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
