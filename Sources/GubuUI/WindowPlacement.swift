import AppKit
import GubuCore

/// Sends new windows to the test virtual display when it is present.
///
/// The app is normally used on the built-in display; during automated UI tests
/// a virtual display named “Gubu Test Display” hosts the windows so the
/// person at the Mac keeps an unobstructed desktop. Outside that mode this is
/// just `NSWindow.center()`.
@MainActor
public enum TestWindowPlacement {
    public static var isActive: Bool {
        ProcessInfo.processInfo.environment["GUBU_TESTING"] == "1"
    }

    public static func place(_ window: NSWindow, offset: CGFloat = 0) {
        guard isActive,
              let screen = NSScreen.screens.first(where: {
                  $0.localizedName.contains("Gubu Test")
              }) else {
            window.center()
            return
        }
        let visible = screen.visibleFrame
        let origin = NSPoint(
            x: visible.minX + 40 + offset,
            y: visible.maxY - window.frame.height - 40 - offset
        )
        window.setFrameOrigin(origin)
    }

    /// Keeps the restored main window on the test display during test runs.
    public static func placeMainWindow(_ window: NSWindow) {
        guard isActive,
              let screen = NSScreen.screens.first(where: {
                  $0.localizedName.contains("Gubu Test")
              }) else { return }
        let visible = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: visible.minX + 40, y: visible.maxY - window.frame.height - 40))
    }
}

extension NSWindow {
    /// Puts the window on the display of the Gubu window it belongs to:
    /// `anchor`, else the window in use. AppKit would open it on the display
    /// that was clicked last, or where it was before, which with two displays
    /// can be the one the Gubu window is not on. A window that is on screen
    /// already stays where the user put it, unless `evenIfVisible`.
    @MainActor
    public func place(onScreenOf anchor: NSWindow?, evenIfVisible: Bool = false) {
        guard evenIfVisible || !isVisible,
              let anchor = anchor ?? WindowPlacement.anchorWindow(besides: self),
              anchor !== self,
              let target = WindowPlacement.screen(of: anchor) else { return }
        let screens = NSScreen.screens
        let source = WindowScreenFit.screenIndex(for: frame, among: screens.map(\.frame)).map { screens[$0] }
        let fitted = WindowScreenFit.frame(frame, from: source?.visibleFrame, onto: target.visibleFrame)
        guard fitted != frame else { return }
        setFrame(fitted, display: false)
    }
}

/// Which Gubu window a new window belongs to, and its display.
@MainActor
public enum WindowPlacement {
    /// The window in use: the key window, else the main window, else the
    /// frontmost ordinary Gubu window; never `window` itself.
    public static func anchorWindow(besides window: NSWindow?) -> NSWindow? {
        let candidates = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
            + NSApp.orderedWindows
        return candidates.first {
            $0 !== window && $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain
        }
    }

    /// The display a window is on, also while it is hidden or minimized.
    static func screen(of window: NSWindow) -> NSScreen? {
        if let screen = window.screen { return screen }
        let screens = NSScreen.screens
        return WindowScreenFit.screenIndex(for: window.frame, among: screens.map(\.frame)).map { screens[$0] }
    }
}
