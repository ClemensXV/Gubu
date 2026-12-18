import AppKit

/// Shows every question (an app-modal alert) over the window it belongs to.
/// AppKit centers such an alert on the main display, which with two
/// displays can be the one the Gubu window is not on.
@MainActor
public enum ModalAlertPlacement {
    private static var observer: NSObjectProtocol?
    /// The window the last question was put over; for test runs.
    public private(set) static var lastAnchor: NSWindow?

    /// Call once at launch.
    public static func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard let alert = NSApp.modalWindow, alert.isKeyWindow else { return }
                place(alert)
            }
        }
    }

    /// Centers an alert that runs app-modal over the window that was in
    /// use, a little above the middle as sheets and alerts sit, and keeps
    /// it on that window's display.
    static func place(_ alert: NSWindow) {
        guard alert is NSPanel, NSApp.modalWindow === alert, alert.sheetParent == nil,
              alert.className.contains("Alert"),
              let anchor = anchorWindow(besides: alert) else { return }
        lastAnchor = anchor
        alert.setFrameOrigin(origin(for: alert.frame.size, over: anchor.frame, within: anchor.screen?.visibleFrame))
    }

    /// The origin that centers `size` over `anchor`, a fifth above the
    /// middle, moved as little as needed to stay inside `bounds`.
    static func origin(for size: NSSize, over anchor: NSRect, within bounds: NSRect?) -> NSPoint {
        var origin = NSPoint(
            x: anchor.midX - size.width / 2,
            y: anchor.midY - size.height / 2 + anchor.height * 0.1
        )
        if let bounds {
            origin.x = min(max(origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
            origin.y = min(max(origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
        }
        return NSPoint(x: origin.x.rounded(), y: origin.y.rounded())
    }

    private static func anchorWindow(besides alert: NSWindow) -> NSWindow? {
        if let main = NSApp.mainWindow, main !== alert, main.isVisible { return main }
        return NSApp.orderedWindows.first { $0 !== alert && $0.isVisible && $0.canBecomeMain }
    }
}
