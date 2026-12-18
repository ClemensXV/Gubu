import CoreGraphics

/// The arithmetic behind putting a window on a given display: which display
/// a frame lies on, and where it goes on another one. Frames are in global
/// screen coordinates, as AppKit gives them; the display areas are their
/// visible frames (without menu bar and Dock).
public enum WindowScreenFit {
    /// The index of the display that holds the largest part of `frame`, or
    /// nil when it lies on none of them.
    public static func screenIndex(for frame: CGRect, among screens: [CGRect]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (index, screen) in screens.enumerated() {
            let overlap = frame.intersection(screen)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.area { best = (index, area) }
        }
        return best?.index
    }

    /// Where a window with `frame` goes so that it lies wholly in `target`.
    ///
    /// A frame already inside stays as it is. Otherwise its size is shrunk to
    /// fit `target` and it keeps its relative place: a window in the upper
    /// left of the display it was on (`source`) lands in the upper left of
    /// `target`. Without a `source` (it was off screen) it is centered.
    /// On the same display it only moves as far as needed to fit.
    public static func frame(_ frame: CGRect, from source: CGRect?, onto target: CGRect) -> CGRect {
        if target.contains(frame) { return frame }
        let size = CGSize(width: min(frame.width, target.width), height: min(frame.height, target.height))
        var origin: CGPoint
        if let source, source != target {
            origin = CGPoint(
                x: target.minX + fraction(frame.minX - source.minX, room: source.width - frame.width) * (target.width - size.width),
                y: target.minY + fraction(frame.minY - source.minY, room: source.height - frame.height) * (target.height - size.height)
            )
        } else if source != nil {
            origin = frame.origin
        } else {
            origin = CGPoint(x: target.midX - size.width / 2, y: target.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, target.minX), target.maxX - size.width)
        origin.y = min(max(origin.y, target.minY), target.maxY - size.height)
        return CGRect(origin: CGPoint(x: origin.x.rounded(), y: origin.y.rounded()), size: size)
    }

    /// How far along its free room a window sits, from 0 to 1; centered
    /// when there is no room.
    private static func fraction(_ offset: CGFloat, room: CGFloat) -> CGFloat {
        guard room > 0 else { return 0.5 }
        return min(max(offset / room, 0), 1)
    }
}
