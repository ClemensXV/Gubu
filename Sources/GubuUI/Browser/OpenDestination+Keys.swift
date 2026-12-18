import AppKit
import GubuCore

public extension OpenDestination {
    /// The destination for the keys of a click or key press.
    @MainActor static func forKeys(_ flags: NSEvent.ModifierFlags) -> OpenDestination {
        from(command: flags.contains(.command), option: flags.contains(.option), rules: OpenKeyRulesStore.shared.current)
    }

    /// The name of a destination, for the settings and for tooltips.
    var title: String {
        switch self {
        case .here: return NSLocalizedString("Nothing special", comment: "Where a folder opens with a key held: the key does nothing")
        case .newTab: return NSLocalizedString("New tab here", comment: "Where a folder opens with a key held")
        case .otherPane: return NSLocalizedString("Other pane", comment: "Where a folder opens with a key held")
        case .newTabInOtherPane: return NSLocalizedString("New tab in the other pane", comment: "Where a folder opens with a key held")
        }
    }

    /// The destination for the keys of the event being handled. A button
    /// that tracks the mouse itself has used up its events, so the keys
    /// held right now count when there is no mouse or key event.
    @MainActor static var forCurrentEvent: OpenDestination {
        let event = NSApp.currentEvent
        switch event?.type {
        case .leftMouseDown, .leftMouseUp, .keyDown, .otherMouseUp:
            return forKeys(event?.modifierFlags ?? [])
        default:
            return forKeys(NSEvent.modifierFlags)
        }
    }

    /// Lines for tooltips of places that open a folder: one for each key
    /// that opens it elsewhere, as the settings have it. Empty if none does.
    @MainActor static var clickHint: String {
        let rules = OpenKeyRulesStore.shared.current
        let format = NSLocalizedString("%@-click: %@", comment: "Tooltip line: a key (⌘, ⌥ or ⌥⌘), then where a click with it opens the folder")
        return [("⌘", rules.command), ("⌥", rules.option), ("⌥⌘", rules.both)]
            .filter { $0.1 != .here }
            .map { String(format: format, $0.0, $0.1.title) }
            .joined(separator: "\n")
    }

    /// A tooltip with the click hint under it.
    @MainActor static func tip(_ text: String) -> String {
        let hint = clickHint
        return hint.isEmpty ? text : text + "\n" + hint
    }
}
