import AppKit
import HippoCore

/// Draws a `SizeTree` as a treemap: every file and folder is a rectangle
/// whose area is its share of the space. Folders frame their contents under
/// a title strip. Hover names an item, a double-click on a folder zooms in.
@MainActor
final class TreemapView: NSView {
    private struct Tile {
        let rect: CGRect
        let node: SizeTree
        let depth: Int
        let hue: CGFloat
    }

    /// The scanned folder, and the one zoomed into.
    private(set) var root: SizeTree?
    private(set) var current: SizeTree?
    private var zoomPath: [SizeTree] = []
    private var tiles: [Tile] = []
    private var laidOutSize: CGSize = .zero
    private var hovered: Tile?

    /// The item under the mouse (nil when it leaves).
    var onHover: ((SizeTree?) -> Void)?
    /// The shown folder changed (zoom in or out).
    var onZoom: ((SizeTree) -> Void)?
    /// A single click on an item; true when Command was held.
    var onClick: ((SizeTree, Bool) -> Void)?
    /// The item last clicked, outlined in the accent color.
    private var clicked: SizeTree?
    /// A single click waiting to see whether it becomes a double-click.
    private var pendingClick: DispatchWorkItem?

    override var isFlipped: Bool { true }

    func show(_ tree: SizeTree) {
        root = tree
        current = tree
        zoomPath = [tree]
        relayout()
    }

    /// Nothing scanned yet: an empty area.
    func clear() {
        root = nil
        current = nil
        zoomPath = []
        relayout()
    }

    var canZoomOut: Bool { zoomPath.count > 1 }

    func zoomOut() {
        guard zoomPath.count > 1 else { return }
        zoomPath.removeLast()
        current = zoomPath.last
        relayout()
        if let current { onZoom?(current) }
    }

    /// The scanned folder inside the shown tree with this URL, if any.
    func folder(for url: URL) -> SizeTree? {
        guard let root else { return nil }
        let target = url.standardizedFileURL.path
        func find(_ node: SizeTree) -> SizeTree? {
            let path = node.url.standardizedFileURL.path
            if path == target { return node }
            guard node.isDirectory, target.hasPrefix(path.hasSuffix("/") ? path : path + "/") else { return nil }
            for child in node.children where child.isDirectory {
                if let found = find(child) { return found }
            }
            return nil
        }
        return find(root)
    }

    /// Shows `node` (the root or a folder in it) without reporting a zoom:
    /// used when the pane's selection moves to a folder in the map.
    func display(_ node: SizeTree) {
        guard node !== current else { return }
        if node === root {
            current = root
            zoomPath = root.map { [$0] } ?? []
            relayout()
        } else {
            zoom(into: node, notify: false)
        }
    }

    private func zoom(into node: SizeTree, notify: Bool = true) {
        guard node.isDirectory, !node.children.isEmpty, node !== current else { return }
        // Keep the way back: every folder between the shown one and the target.
        var chain: [SizeTree] = []
        func find(_ from: SizeTree) -> Bool {
            if from === node { return true }
            for child in from.children where child.isDirectory {
                chain.append(child)
                if find(child) { return true }
                chain.removeLast()
            }
            return false
        }
        if let current, find(current) {
            zoomPath += chain
        } else if let root {
            // Not below the shown folder: rebuild the way from the top.
            zoomPath = [root]
            chain = []
            if find(root) { zoomPath += chain } else { zoomPath.append(node) }
        } else {
            zoomPath.append(node)
        }
        current = node
        relayout()
        if notify { onZoom?(node) }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        if bounds.size != laidOutSize { relayout() }
    }

    private func relayout() {
        laidOutSize = bounds.size
        tiles = []
        hovered = nil
        clicked = nil
        pendingClick?.cancel()
        pendingClick = nil
        if let current { add(current.children, in: bounds.insetBy(dx: 1, dy: 1), depth: 0, hue: nil) }
        needsDisplay = true
    }

    private func add(_ nodes: [SizeTree], in rect: CGRect, depth: Int, hue: CGFloat?) {
        guard rect.width >= 3, rect.height >= 3 else { return }
        let rects = TreemapLayout.rects(for: nodes.map { Double($0.size) }, in: rect)
        for (index, (node, frame)) in zip(nodes, rects).enumerated() {
            guard frame.width >= 1, frame.height >= 1 else { continue }
            // Each top-level entry gets its own hue; everything inside shares it.
            // Each top-level entry gets its own hue; inside, siblings drift a
            // little from their folder's hue so neighbours stay apart.
            let tileHue = hue.map { ($0 + CGFloat(index % 6) * 0.035).truncatingRemainder(dividingBy: 1) }
                ?? (CGFloat(index) * 0.618_034).truncatingRemainder(dividingBy: 1)
            tiles.append(Tile(rect: frame, node: node, depth: depth, hue: tileHue))
            if node.isDirectory, !node.children.isEmpty, depth < 5 {
                let header: CGFloat = frame.height >= 34 && frame.width >= 40 ? 15 : 0
                let inner = CGRect(x: frame.minX + 2, y: frame.minY + header + 1,
                                   width: frame.width - 4, height: frame.height - header - 3)
                add(node.children, in: inner, depth: depth + 1, hue: tileHue)
            }
        }
    }

    // MARK: Drawing

    private func color(for tile: Tile) -> NSColor {
        if tile.node.isMerged { return NSColor(white: 0.55, alpha: 1) }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base: CGFloat = dark ? 0.62 : 0.88
        let brightness = max(base - CGFloat(tile.depth) * 0.07, 0.25)
        let saturation: CGFloat = tile.node.isDirectory ? 0.40 : 0.55
        return NSColor(hue: tile.hue, saturation: saturation, brightness: brightness, alpha: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let border = NSColor.black.withAlphaComponent(0.35)
        for tile in tiles where tile.rect.intersects(dirtyRect) {
            color(for: tile).setFill()
            tile.rect.fill()
            border.setStroke()
            let outline = NSBezierPath(rect: tile.rect.insetBy(dx: 0.25, dy: 0.25))
            outline.lineWidth = 0.5
            outline.stroke()
            drawLabel(for: tile)
        }
        if let clicked, let tile = tiles.last(where: { $0.node === clicked }) {
            NSColor.hippoAccent.setStroke()
            let path = NSBezierPath(rect: tile.rect.insetBy(dx: 1.5, dy: 1.5))
            path.lineWidth = 3
            path.stroke()
        }
        if let hovered {
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: hovered.rect.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
    }

    private func drawLabel(for tile: Tile) {
        let rect = tile.rect
        guard rect.width >= 40 else { return }
        let folderWithStrip = tile.node.isDirectory && !tile.node.children.isEmpty
        if folderWithStrip {
            guard rect.height >= 34 else { return }
            draw("\(tile.node.name)  \(Self.size(tile.node.size))",
                 in: CGRect(x: rect.minX + 4, y: rect.minY + 1, width: rect.width - 8, height: 14), bold: true)
        } else if rect.height >= 16 {
            draw(tile.node.name, in: CGRect(x: rect.minX + 4, y: rect.minY + 2, width: rect.width - 8, height: 14), bold: false)
            if rect.height >= 30 {
                draw(Self.size(tile.node.size), in: CGRect(x: rect.minX + 4, y: rect.minY + 15, width: rect.width - 8, height: 14), bold: false)
            }
        }
    }

    private func draw(_ text: String, in rect: CGRect, bold: Bool) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        (text as NSString).draw(in: rect, withAttributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: bold ? .semibold : .regular),
            .foregroundColor: NSColor.black.withAlphaComponent(0.85),
            .paragraphStyle: style
        ])
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// The deepest tile under a point.
    private func tile(at point: CGPoint) -> Tile? {
        tiles.last { $0.rect.contains(point) }
    }

    override func mouseMoved(with event: NSEvent) {
        let found = tile(at: convert(event.locationInWindow, from: nil))
        guard found?.node !== hovered?.node else { return }
        if let old = hovered { setNeedsDisplay(old.rect.insetBy(dx: -2, dy: -2)) }
        hovered = found
        if let found { setNeedsDisplay(found.rect.insetBy(dx: -2, dy: -2)) }
        onHover?(found?.node)
        toolTip = found.map { "\($0.node.isMerged ? $0.node.name : $0.node.url.path)\n\(Self.size($0.node.size))" }
    }

    override func mouseExited(with event: NSEvent) {
        if let old = hovered { setNeedsDisplay(old.rect.insetBy(dx: -2, dy: -2)) }
        hovered = nil
        onHover?(nil)
    }

    /// A click works even while the window is in the background.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1 {
            // One click shows that item in the other pane, but only once it
            // is clear no second click follows: a double-click must not do it too.
            pendingClick?.cancel()
            pendingClick = nil
            guard let found = tile(at: point) else { return }
            clicked = found.node
            needsDisplay = true
            let node = found.node
            let command = event.modifierFlags.contains(.command)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingClick = nil
                self.onClick?(node, command)
            }
            pendingClick = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
            return
        }
        // Second click of a double-click: drop the pending single click.
        pendingClick?.cancel()
        pendingClick = nil
        guard event.clickCount == 2 else { return }
        // A double-click zooms one level in: into the outermost folder under the mouse.
        let candidates = tiles.filter { $0.rect.contains(point) && $0.node.isDirectory && !$0.node.children.isEmpty }
        if let target = candidates.first { zoom(into: target.node) }
    }
}

/// The big "Show Treemap" area shown for a folder before it is scanned:
/// most of the preview is one clickable button.
@MainActor
final class TreemapPromptView: NSView {
    var onClick: (() -> Void)?
    /// While scanning: not clickable, says so.
    var isScanning = false {
        didSet {
            title.stringValue = isScanning
                ? NSLocalizedString("Scanning…", comment: "Treemap button while scanning")
                : NSLocalizedString("Show Treemap", comment: "Preview button: folder sizes as a map")
            subtitle.stringValue = isScanning
                ? NSLocalizedString("Counting everything in this folder", comment: "Treemap prompt while scanning")
                : NSLocalizedString("Click to see how this folder's space is used", comment: "Treemap prompt")
            needsDisplay = true
        }
    }
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: NSLocalizedString("Show Treemap", comment: "Preview button: folder sizes as a map"))
    private let subtitle = NSTextField(labelWithString: NSLocalizedString("Click to see how this folder's space is used", comment: "Treemap prompt"))
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.image = NSImage(systemSymbolName: "square.grid.3x3.square", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 22, weight: .light)
        icon.contentTintColor = .secondaryLabelColor
        title.font = .systemFont(ofSize: 13, weight: .medium)
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        // A narrow preview truncates the text instead of widening the panes.
        for label in [title, subtitle] {
            label.lineBreakMode = .byTruncatingTail
            // Below the split view's holding priorities (250), so the text
            // never resizes the panes, yet above the stack's own pull.
            label.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        }
        let stack = NSStackView(views: [icon, title, subtitle])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.setHuggingPriority(.init(100), for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel(title.stringValue)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func accessibilityPerformPress() -> Bool {
        guard !isScanning else { return false }
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
        let accent = NSColor.hippoAccent
        // Quiet at rest (a faint outline in the text colour); the accent
        // colour appears only under the mouse.
        let active = hovering && !isScanning
        if active || pressed {
            accent.withAlphaComponent(pressed ? 0.16 : 0.08).setFill()
            path.fill()
        }
        (active ? accent.withAlphaComponent(0.7) : NSColor.labelColor.withAlphaComponent(0.12)).setStroke()
        path.lineWidth = 1
        path.setLineDash([5, 4], count: 2, phase: 0)
        path.stroke()
        icon.contentTintColor = active ? accent : .tertiaryLabelColor
        title.textColor = active ? .labelColor : .secondaryLabelColor
        subtitle.textColor = active ? .secondaryLabelColor : .tertiaryLabelColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func resetCursorRects() {
        if !isScanning { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if !isScanning { pressed = true } }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let wasPressed = pressed
        pressed = false
        if wasPressed, inside, !isScanning { onClick?() }
    }
}

extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
