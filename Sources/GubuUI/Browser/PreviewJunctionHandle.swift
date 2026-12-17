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

    static let radius: CGFloat = 7
    /// Mouse zone around the handle that links both dividers: 30 pt to the
    /// side of the line between the panes, 10 pt above and below the divider.
    static let hoverSize = NSSize(width: 30, height: 20)

    let side: Side
    var onHover: ((Bool) -> Void)?
    /// Window y of the mouse while dragging.
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    /// Spots in window coordinates that belong to the buttons next to the
    /// handle: their symbols win over the grab zone.
    var excludedRects: () -> [NSRect] = { [] }
    private var isInside = false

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
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    /// In the grab zone and not on a button's symbol.
    private func grabs(_ windowPoint: NSPoint) -> Bool {
        bounds.contains(convert(windowPoint, from: nil))
            && !excludedRects().contains { $0.insetBy(dx: -1, dy: -1).contains(windowPoint) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return super.hitTest(point) }
        return grabs(superview.convert(point, to: nil)) ? super.hitTest(point) : nil
    }

    private func updateHover(_ event: NSEvent) {
        let inside = grabs(event.locationInWindow)
        if inside { NSCursor.resizeUpDown.set() }
        guard inside != isInside else { return }
        isInside = inside
        if !inside { NSCursor.arrow.set() }
        onHover?(inside)
    }

    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseMoved(with event: NSEvent) { updateHover(event) }

    override func mouseExited(with event: NSEvent) {
        if isInside { NSCursor.arrow.set() }
        isInside = false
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
