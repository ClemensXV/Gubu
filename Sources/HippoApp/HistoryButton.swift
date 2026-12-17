import AppKit

/// A Back or Forward toolbar button that also lists the folders in that
/// direction: hold it down or right-click it, as in Finder and browsers.
final class HistoryButton: NSButton {
    var historyMenu: (() -> NSMenu?)?

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        highlight(true)
        // A quick click goes back; holding the button opens the menu.
        let release = window.nextEvent(
            matching: [.leftMouseUp],
            until: Date(timeIntervalSinceNow: 0.4),
            inMode: .eventTracking,
            dequeue: true
        )
        highlight(false)
        if release != nil {
            sendAction(action, to: target)
        } else {
            showHistory()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        showHistory()
    }

    private func showHistory() {
        guard let menu = historyMenu?(), !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }
}

/// A toolbar item whose button is enabled by a check the window supplies,
/// since view-based items are not validated through their action.
final class HistoryToolbarItem: NSToolbarItem {
    var isEnabledCheck: (() -> Bool)?

    override func validate() {
        let enabled = isEnabledCheck?() ?? true
        isEnabled = enabled
        (view as? NSControl)?.isEnabled = enabled
    }
}
