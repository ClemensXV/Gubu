import AppKit

/// The split view between the two sides. Where the round handle of the
/// linked preview dividers sits on the line between the panes, the handle
/// wins: there a drag moves the preview dividers up and down only, and the
/// panes are not resized left and right.
@MainActor
public final class PanesSplitView: NSSplitView {
    /// Spots in window coordinates that belong to the handle.
    public var reservedRects: () -> [NSRect] = { [] }

    /// The handle's halves sit on either side of the divider; together with
    /// the divider between them they make one zone.
    private var reservedZone: NSRect? {
        let rects = reservedRects()
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    private func isReserved(_ windowPoint: NSPoint) -> Bool {
        reservedZone?.contains(windowPoint) == true
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, isReserved(superview.convert(point, to: nil)) else {
            return super.hitTest(point)
        }
        // Past the divider, straight to the handle inside the nearer pane;
        // a point on the divider itself goes to the pane beside it.
        let local = convert(point, from: superview)
        let panes = arrangedSubviews.filter { !$0.isHidden }
        guard let pane = panes.min(by: { distance(local, $0.frame) < distance(local, $1.frame) }) else { return nil }
        let inside = NSPoint(
            x: min(max(local.x, pane.frame.minX), pane.frame.maxX - 0.5),
            y: local.y
        )
        return pane.hitTest(inside) ?? super.hitTest(point)
    }

    private func distance(_ point: NSPoint, _ rect: NSRect) -> CGFloat {
        if point.x < rect.minX { return rect.minX - point.x }
        if point.x >= rect.maxX { return point.x - rect.maxX }
        return 0
    }

    /// The handle moves with the preview dividers and the window size.
    public func handleMoved() {
        window?.invalidateCursorRects(for: self)
    }

    public override func layout() {
        super.layout()
        handleMoved()
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard window != nil else { return }
        if let zone = reservedZone {
            addCursorRect(convert(zone, from: nil), cursor: .resizeUpDown)
        }
    }
}
