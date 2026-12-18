import AppKit
import GubuCore

public extension OpenDestination {
    /// The destination for the keys of a click or key press.
    static func forKeys(_ flags: NSEvent.ModifierFlags) -> OpenDestination {
        from(command: flags.contains(.command), option: flags.contains(.option))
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

    /// One sentence for tooltips of places that open a folder.
    static var clickHint: String {
        NSLocalizedString("⌘-click opens in a new tab in the other pane, ⌥-click in the other pane, ⌥⌘-click in a new tab here.", comment: "Tooltip addition for places that open a folder")
    }
}
