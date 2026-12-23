import AppKit
import GubuCore

/// The app object: while a menu with letters is open, they reach
/// `MenuLetters` before the menu. An open menu asks nobody else for them.
public final class GubuApplication: NSApplication {
    public override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode, dequeue: Bool) -> NSEvent? {
        while true {
            let event = super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: dequeue)
            guard dequeue, let event, let letters = MenuLetters.open else { return event }
            guard event.type == .keyDown else { return event }
            // A letter that leads nowhere is dropped, and the menu waits on.
            if let key = letters.translate(event) { return key }
        }
    }
}

/// Letters in an open menu as in Total Commander (⌃D, ⌥F1, ⌥F2): one that
/// a single item has chooses it at once; one that several have goes from one
/// to the next, and Return chooses. macOS has no such thing: with a key
/// shared by two items it does nothing, or takes the first. So the letter
/// turns into the arrow keys that lead to the item.
@MainActor
public final class MenuLetters {
    static var open: MenuLetters?

    private let menu: NSMenu
    /// No key was pressed yet: the first item is lit because the menu
    /// opened there, so its letter stays on it.
    private var isFresh = true

    private init(_ menu: NSMenu) { self.menu = menu }

    /// Opens the menu and returns once it is closed.
    public static func popUp(_ menu: NSMenu, positioning item: NSMenuItem?, at point: NSPoint, in view: NSView?) {
        open = MenuLetters(menu)
        defer { open = nil }
        menu.popUp(positioning: item, at: point, in: view)
    }

    /// Gives an item its letter. A submenu shows an arrow in its place.
    public static func setLetter(_ letter: String?, of item: NSMenuItem) {
        item.identifier = letter.map { NSUserInterfaceItemIdentifier(prefix + $0) }
        item.allowsAutomaticKeyEquivalentLocalization = false
        item.keyEquivalent = item.hasSubmenu ? "" : letter ?? ""
        item.keyEquivalentModifierMask = []
    }

    private static let prefix = "letter:"
    private static func letter(of item: NSMenuItem) -> String? {
        guard let id = item.identifier?.rawValue, id.hasPrefix(prefix) else { return nil }
        return String(id.dropFirst(prefix.count))
    }

    /// The menu the arrow keys are in: a submenu once one of its items is lit.
    private var current: NSMenu {
        var menu = menu
        while let submenu = menu.highlightedItem?.submenu, submenu.highlightedItem != nil { menu = submenu }
        return menu
    }

    fileprivate func translate(_ event: NSEvent) -> NSEvent? {
        defer { isFresh = false }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let typed = event.charactersIgnoringModifiers.flatMap(FavoritesHotlist.letter(in:)) else { return event }
        let menu = current
        let keys = Self.keys(for: typed, in: menu, lit: menu.highlightedItem, isFresh: isFresh)
        guard let first = keys.first else { return nil }
        for key in keys.dropFirst().reversed() {
            if let next = key.event(like: event) { NSApp.postEvent(next, atStart: true) }
        }
        return first.event(like: event)
    }

    /// The items the arrow keys stop at.
    private static func stops(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.filter { $0.isEnabled && !$0.isHidden && !$0.isSeparatorItem }
    }

    /// The keys that do what a letter stands for, none if no item has it.
    private static func keys(for typed: String, in menu: NSMenu, lit: NSMenuItem?, isFresh: Bool) -> [Key] {
        let items = stops(in: menu)
        let matches = items.indices.filter { letter(of: items[$0]) == typed }
        let lit = lit.flatMap { item in items.firstIndex { $0 === item } }
        guard let target = FavoritesHotlist.next(in: matches, after: lit, isFresh: isFresh) else { return [] }
        // With nothing lit, the first ↓ goes to the first item.
        let steps = lit.map { target - $0 } ?? target + 1
        var keys = Array(repeating: steps < 0 ? Key.up : .down, count: abs(steps))
        if matches.count == 1 { keys.append(items[target].hasSubmenu ? .right : .return) }
        return keys
    }

    private enum Key {
        case up, down, right, `return`

        func event(like event: NSEvent) -> NSEvent? {
            let (characters, code, flags): (String, UInt16, NSEvent.ModifierFlags) = switch self {
            case .up: ("\u{F700}", 126, [.function, .numericPad])
            case .down: ("\u{F701}", 125, [.function, .numericPad])
            case .right: ("\u{F703}", 124, [.function, .numericPad])
            case .return: ("\r", 36, [])
            }
            return NSEvent.keyEvent(
                with: .keyDown, location: event.locationInWindow, modifierFlags: flags, timestamp: event.timestamp,
                windowNumber: event.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )
        }
    }

    // MARK: - Tests

    #if DEBUG
    /// Types `keys` into the menu as it would be open, and answers with the
    /// item lit after each and the one chosen. The menu stays closed: an
    /// open one takes the keyboard from whoever is at the Mac.
    public static func test(_ menu: NSMenu, typing keys: String) -> String {
        var menu = menu
        var item = stops(in: menu).first
        var isFresh = true
        var lit: [String] = []
        var chosen = "-"
        for typed in keys where chosen == "-" {
            let presses: [Key]
            if typed == "↩" {
                presses = [.return]
            } else if let letter = FavoritesHotlist.letter(in: String(typed)) {
                presses = Self.keys(for: letter, in: menu, lit: item, isFresh: isFresh)
            } else {
                chosen = stops(in: menu).first { $0.keyEquivalent == String(typed) }?.title ?? "-"
                continue
            }
            isFresh = false
            for press in presses {
                let items = stops(in: menu)
                let index = item.flatMap { lit in items.firstIndex { $0 === lit } }
                switch press {
                case .down: item = items[index.map { ($0 + 1) % items.count } ?? 0]
                case .up: item = items[((index ?? 0) + items.count - 1) % items.count]
                case .right:
                    if let submenu = item?.submenu {
                        menu = submenu
                        item = stops(in: submenu).first
                    }
                case .return: chosen = item?.title ?? "-"
                }
            }
            lit.append(item?.title ?? "none")
        }
        return "lit=[\(lit.joined(separator: ", "))] chosen=\(chosen)"
    }
    #endif
}
