import AppKit

/// A window where the first click counts even while Gubu or the window is
/// in the background: macOS would only bring the window forward and drop
/// the click, unless the view under the mouse asks for it. Here the window
/// becomes key first, then hands the click on as an ordinary one, so a
/// file, a sidebar entry or a button reacts at once.
public final class ClickThroughWindow: NSWindow {
    /// True while the click that brought the window forward is delivered.
    public private(set) var isDeliveringActivatingClick = false

    public override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown,
           !isKeyWindow, canBecomeKey, attachedSheet == nil, NSApp.modalWindow == nil {
            if !NSApp.isActive {
                NSApp.activate()
            }
            makeKeyAndOrderFront(nil)
            isDeliveringActivatingClick = true
            defer { isDeliveringActivatingClick = false }
            super.sendEvent(event)
            return
        }
        super.sendEvent(event)
    }
}
