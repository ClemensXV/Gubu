import AppKit

/// Half of the round handle where the left and right preview dividers meet.
/// Each side draws its half at its inner edge; together they form a circle on
/// the line between the panes. Dragging it moves both dividers to the mouse.
@MainActor
final class PreviewJunctionHandle: NSView {
    enum Side {
        case left   // sits at the right edge of the left side
        case right  // sits at the left edge of the right side
    }

    static let radius: CGFloat = 9
    /// Mouse zone around the handle that links both dividers: generous, so
    /// it is easy to grab. The buttons near it keep their distance (the
    /// Preview Area button above, the bottom row's + Terminal below).
    static let hoverSize = NSSize(width: 24, height: 24)
    /// How far from the pane edge buttons next to the handle must end.
    static let clearance: CGFloat = 30

    let side: Side
    var onHover: ((Bool) -> Void)?
    /// Window y of the mouse while dragging.
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    var isHighlighted = false {
        didSet { needsDisplay = true }
    }

    private var trackingArea: NSTrackingArea?

    init(side: Side) {
        self.side = side
        super.init(frame: NSRect(origin: .zero, size: Self.hoverSize))
        toolTip = NSLocalizedString("Drag to move the preview dividers of both sides together", comment: "Tooltip of the linked preview divider handle")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .cursorUpdate], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.resizeUpDown.set()
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onHover?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.locationInWindow.y)
    }

    override func mouseUp(with event: NSEvent) {
        onDragEnded?()
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        onHover?(inside)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = Self.radius
        let centerX = side == .left ? bounds.maxX : bounds.minX
        let circle = NSRect(x: centerX - r, y: bounds.midY - r, width: r * 2, height: r * 2)
        let path = NSBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5))
        (isHighlighted ? NSColor.gubuAccent : NSColor.windowBackgroundColor).setFill()
        path.fill()
        (isHighlighted ? NSColor.gubuAccent : NSColor.separatorColor).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
