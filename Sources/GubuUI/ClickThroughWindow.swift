import AppKit

/// A view where the click that brings Gubu forward also counts: the file
/// list and icon view, as in Finder.
public protocol FirstClickTarget: NSView {}

/// A window where the first click into a file counts even while Gubu is in
/// the background: macOS would only bring the window forward and drop the
/// click. Elsewhere (sidebar, tabs, buttons) the first click only brings Gubu
/// forward, as in Finder, unless `firstClickEverywhere` is on.
public final class ClickThroughWindow: NSWindow {
    /// True while the click that brought the window forward is delivered.
    public private(set) var isDeliveringActivatingClick = false

    /// Settings: the first click also counts in the sidebar, the tabs and on
    /// buttons. Off by default, as in Finder.
    public static let firstClickEverywhereKey = "Gubu.firstClickEverywhere"
    public static var firstClickEverywhere: Bool {
        get { UserDefaults.standard.bool(forKey: firstClickEverywhereKey) }
        set { UserDefaults.standard.set(newValue, forKey: firstClickEverywhereKey) }
    }

    /// Mouse events that came while Gubu was still becoming active.
    private var heldEvents: [NSEvent] = []
    private var activationObserver: NSObjectProtocol?
    /// The rest of a click that only brought Gubu forward is dropped.
    private var droppingClick = false

    public override func sendEvent(_ event: NSEvent) {
        if !heldEvents.isEmpty, Self.isMouseEvent(event) {
            heldEvents.append(event)
            return
        }
        if droppingClick, Self.isMouseEvent(event), !Self.isMouseDown(event) {
            if event.type == .leftMouseUp || event.type == .rightMouseUp { droppingClick = false }
            return
        }
        droppingClick = false
        guard Self.isMouseDown(event), !isKeyWindow, canBecomeKey,
              attachedSheet == nil, NSApp.modalWindow == nil else {
            super.sendEvent(event)
            return
        }
        let counts = Self.firstClickEverywhere || isOnFirstClickTarget(event)
        if NSApp.isActive {
            // Another Gubu window was in front.
            makeKeyAndOrderFront(nil)
            deliverActivatingClick(event)
            return
        }
        // macOS brings Gubu forward only when this click reaches it, so it
        // goes in once with a shield over the content that keeps it from
        // any view. A file click is then handed on once Gubu is active.
        deliverShielded(event)
        guard counts else {
            droppingClick = true
            return
        }
        heldEvents = [event]
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseHeldEvents() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.releaseHeldEvents()
        }
        if NSApp.isActive { releaseHeldEvents() }
    }

    private func deliverShielded(_ event: NSEvent) {
        guard let content = contentView else { return }
        let shield = ClickShield(frame: content.bounds)
        shield.autoresizingMask = [.width, .height]
        content.addSubview(shield, positioned: .above, relativeTo: nil)
        defer { shield.removeFromSuperview() }
        super.sendEvent(event)
    }

    private func releaseHeldEvents() {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
        activationObserver = nil
        guard let click = heldEvents.first else { return }
        let rest = heldEvents.dropFirst()
        heldEvents = []
        makeKeyAndOrderFront(nil)
        // What came after the click goes back into the queue first, so a
        // view that follows the mouse until it is released finds it there.
        for event in rest {
            NSApp.postEvent(event, atStart: false)
        }
        deliverActivatingClick(click)
    }

    private func deliverActivatingClick(_ event: NSEvent) {
        isDeliveringActivatingClick = true
        defer { isDeliveringActivatingClick = false }
        super.sendEvent(event)
    }

    private func isOnFirstClickTarget(_ event: NSEvent) -> Bool {
        guard let frame = contentView?.superview else { return false }
        var view = frame.hitTest(frame.convert(event.locationInWindow, from: nil))
        while let current = view {
            if current is FirstClickTarget { return true }
            view = current.superview
        }
        return false
    }

    private static func isMouseDown(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown || event.type == .rightMouseDown
    }

    private static func isMouseEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            return true
        default:
            return false
        }
    }
}

/// Takes the click that only brings Gubu forward, and does nothing with it.
private final class ClickShield: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
}
