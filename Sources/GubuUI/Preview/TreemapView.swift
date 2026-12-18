import AppKit
import GubuCore

/// Draws a `SizeTree` as a treemap: every file and folder is a rectangle
/// whose area is its share of the space. Folders frame their contents under
/// a title strip. Hover names an item, a double-click on a folder zooms in.
@MainActor
final class TreemapView: NSView {
    private struct Tile {
        let rect: CGRect
        let node: SizeTree
        let depth: Int
        /// Files only: what the colour says.
        let kind: TreemapKind?
        /// A folder with its name strip on top.
        let hasHeader: Bool
    }

    /// The scanned folder, and the one zoomed into.
    private(set) var root: SizeTree?
    private(set) var current: SizeTree?
    private var zoomPath: [SizeTree] = []
    private var tiles: [Tile] = []
    private var laidOutSize: CGSize = .zero
    private var hovered: Tile?
    /// The kinds shown, largest share first; nil stands for the merged
    /// "smaller items" entries.
    private var legend: [(kind: TreemapKind?, bytes: Int64)] = []
    /// The drawn map (tiles, cushions, labels, legend), redrawn only when
    /// the layout, the appearance or the screen changes. Hover and click
    /// outlines go on top of it.
    private var rendered: NSImage?
    private static var kindCache: [String: TreemapKind] = [:]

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
        legend = []
        rendered = nil
        hovered = nil
        clicked = nil
        pendingClick?.cancel()
        pendingClick = nil
        if let current {
            let placed = TreemapGeometry.layout(current.children, in: mapRect, maxDepth: 5)
            var bytes: [Int: Int64] = [:]
            tiles = placed.map { item in
                let kind = item.node.isDirectory || item.node.isMerged ? nil : Self.kind(of: item.node)
                if !item.node.isDirectory {
                    bytes[kind?.rawValue ?? -1, default: 0] += item.node.size
                }
                return Tile(rect: item.rect, node: item.node, depth: item.depth, kind: kind, hasHeader: item.hasHeader)
            }
            legend = bytes.sorted { $0.value > $1.value }
                .map { (kind: TreemapKind(rawValue: $0.key), bytes: $0.value) }
        }
        needsDisplay = true
    }

    /// The legend's strip at the bottom, when the map is tall enough to spare it.
    private var footerHeight: CGFloat { bounds.height >= 140 && bounds.width >= 120 ? 18 : 0 }

    private var mapRect: CGRect {
        CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(bounds.height - footerHeight, 0))
    }

    private static func kind(of node: SizeTree) -> TreemapKind {
        let ext = (node.name as NSString).pathExtension.lowercased()
        if let known = kindCache[ext] { return known }
        let kind = TreemapKind.of(extension: ext)
        kindCache[ext] = kind
        return kind
    }

    // MARK: Drawing

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func fill(for tile: Tile, dark: Bool) -> TreemapRGB {
        if tile.node.isMerged { return TreemapPalette.mergedColor(dark: dark) }
        if let kind = tile.kind { return TreemapPalette.color(for: kind, dark: dark) }
        return TreemapPalette.folderColor(depth: tile.depth, dark: dark)
    }

    private func path(for tile: Tile, inset: CGFloat = 0) -> NSBezierPath {
        let rect = tile.rect.insetBy(dx: inset, dy: inset)
        let radius = max(TreemapGeometry.cornerRadius(for: tile.rect, folder: tile.node.isDirectory) - inset, 0)
        return radius > 0 ? NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius) : NSBezierPath(rect: rect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rendered = nil
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rendered = nil
        needsDisplay = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        // Cushions are left out while resizing; draw them again.
        rendered = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if rendered == nil { rendered = renderMap() }
        rendered?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        if let clicked, let tile = tiles.last(where: { $0.node === clicked }) {
            NSColor.gubuAccent.setStroke()
            let outline = path(for: tile, inset: 1.5)
            outline.lineWidth = 3
            outline.stroke()
        }
        if let hovered {
            NSColor.white.withAlphaComponent(0.14).setFill()
            path(for: hovered).fill()
            NSColor.white.setStroke()
            let outline = path(for: hovered, inset: 1)
            outline.lineWidth = 2
            outline.stroke()
        }
    }

    /// Draws everything that does not follow the mouse into one image.
    private func renderMap() -> NSImage? {
        guard bounds.width >= 1, bounds.height >= 1 else { return nil }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Top-left origin, in points, like the view.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = isDark
            let cushions = !inLiveResize
            for tile in tiles {
                drawTile(tile, in: context, dark: dark, cushion: cushions)
            }
            drawLegend(dark: dark)
        }
        NSGraphicsContext.current = previous
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: bounds.size)
    }

    /// A soft light from the top left and a darker rim: each file looks
    /// like a little cushion (as in SequoiaView and GrandPerspective).
    private static let cushion: CGGradient? = CGGradient(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        colorComponents: [1, 1, 1, TreemapPalette.highlight,
                          1, 1, 1, 0,
                          0, 0, 0, TreemapPalette.shadow * 0.35,
                          0, 0, 0, TreemapPalette.shadow],
        locations: [0, 0.45, 0.75, 1], count: 4)
    /// Folders: a gentle light from above, so their frames read as raised.
    private static let folderShade: CGGradient? = CGGradient(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        colorComponents: [1, 1, 1, 0.10, 1, 1, 1, 0, 0, 0, 0, 0.10],
        locations: [0, 0.5, 1], count: 3)

    private func drawTile(_ tile: Tile, in context: CGContext, dark: Bool, cushion: Bool) {
        let rect = tile.rect
        let base = fill(for: tile, dark: dark)
        let shape = path(for: tile)
        NSColor(srgbRed: base.red, green: base.green, blue: base.blue, alpha: 1).setFill()
        shape.fill()
        if cushion, rect.width >= 5, rect.height >= 5 {
            context.saveGState()
            shape.addClip()
            if tile.node.isDirectory {
                if let gradient = Self.folderShade {
                    context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.minY),
                                               end: CGPoint(x: rect.minX, y: rect.maxY), options: [])
                }
            } else if let gradient = Self.cushion {
                // In the tile's own unit square, so the light is an ellipse that fits it.
                context.translateBy(x: rect.minX, y: rect.minY)
                context.scaleBy(x: rect.width, y: rect.height)
                context.drawRadialGradient(gradient, startCenter: CGPoint(x: 0.36, y: 0.3), startRadius: 0,
                                           endCenter: CGPoint(x: 0.5, y: 0.5), endRadius: 0.75,
                                           options: [.drawsAfterEndLocation])
            }
            context.restoreGState()
        }
        if tile.node.isDirectory, rect.width >= 4, rect.height >= 4 {
            NSColor.black.withAlphaComponent(dark ? 0.45 : 0.16).setStroke()
            let outline = path(for: tile, inset: 0.25)
            outline.lineWidth = 0.5
            outline.stroke()
        }
        drawLabel(for: tile, on: base)
    }

    private func drawLabel(for tile: Tile, on background: TreemapRGB) {
        let rect = tile.rect
        let label = TreemapPalette.label(on: background)
        let color = NSColor(srgbRed: label.red, green: label.green, blue: label.blue, alpha: 1)
        if tile.node.isDirectory, !tile.node.children.isEmpty {
            guard tile.hasHeader else { return }
            drawLine(name: tile.node.name, size: Self.size(tile.node.size),
                     in: CGRect(x: rect.minX + 5, y: rect.minY + 1, width: rect.width - 10, height: 13),
                     color: color, weight: .semibold)
        } else if rect.width >= 36, rect.height >= 16 {
            let line = CGRect(x: rect.minX + 4, y: rect.minY + 2, width: rect.width - 8, height: 13)
            if rect.height >= 30 {
                guard let name = fitted(tile.node.name, weight: .medium, in: line.width) else { return }
                draw(name, in: line, color: color, weight: .medium)
                let size = Self.size(tile.node.size)
                if width(of: size, weight: .regular) <= line.width {
                    draw(size, in: line.offsetBy(dx: 0, dy: 13), color: color.withAlphaComponent(0.8), weight: .regular)
                }
            } else {
                // One line only: name and size side by side, as far as they fit.
                drawLine(name: tile.node.name, size: Self.size(tile.node.size), in: line, color: color, weight: .medium)
            }
        }
    }

    private func width(of text: String, weight: NSFont.Weight) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: Self.font(weight)]).width)
    }

    /// The name as it fits, shortened cleanly, or nil for no label at all.
    private func fitted(_ name: String, weight: NSFont.Weight, in available: CGFloat) -> String? {
        TreemapGeometry.shortened(name, fitting: available) { self.width(of: $0, weight: weight) }
    }

    /// A name with its size on the right. The size is never cut: it goes
    /// when there is no room for both names and size.
    private func drawLine(name: String, size: String, in rect: CGRect, color: NSColor, weight: NSFont.Weight) {
        let sizeWidth = width(of: size, weight: .regular)
        let room = rect.width - sizeWidth - 6
        if let shown = fitted(name, weight: weight, in: room) {
            draw(shown, in: CGRect(x: rect.minX, y: rect.minY, width: room, height: rect.height), color: color, weight: weight)
            draw(size, in: CGRect(x: rect.maxX - sizeWidth, y: rect.minY, width: sizeWidth, height: rect.height),
                 color: color.withAlphaComponent(0.8), weight: .regular)
        } else if let shown = fitted(name, weight: weight, in: rect.width) {
            draw(shown, in: rect, color: color, weight: weight)
        }
    }

    private static func font(_ weight: NSFont.Weight) -> NSFont {
        .systemFont(ofSize: 10, weight: weight)
    }

    /// Draws text already shortened to fit `rect`.
    private func draw(_ text: String, in rect: CGRect, color: NSColor, weight: NSFont.Weight) {
        guard rect.width >= 8 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        (text as NSString).draw(in: rect, withAttributes: [
            .font: Self.font(weight),
            .foregroundColor: color.withAlphaComponent(color.alphaComponent * 0.9),
            .paragraphStyle: style
        ])
    }

    /// The kinds in the map, largest first, as far as they fit.
    private func drawLegend(dark: Bool) {
        let height = footerHeight
        guard height > 0, !legend.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: 10)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        var x = bounds.minX + 2
        let y = bounds.maxY - height
        for entry in legend {
            let name = entry.kind?.displayName ?? NSLocalizedString("Smaller items", comment: "Treemap legend: merged small entries")
            let base = entry.kind.map { TreemapPalette.color(for: $0, dark: dark) } ?? TreemapPalette.mergedColor(dark: dark)
            let textWidth = (name as NSString).size(withAttributes: attributes).width
            guard x + 13 + textWidth <= bounds.maxX - 2 else { break }
            let swatch = CGRect(x: x, y: y + (height - 9) / 2 + 1, width: 9, height: 9)
            NSColor(srgbRed: base.red, green: base.green, blue: base.blue, alpha: 1).setFill()
            NSBezierPath(roundedRect: swatch, xRadius: 2, yRadius: 2).fill()
            NSColor.black.withAlphaComponent(dark ? 0.4 : 0.15).setStroke()
            let ring = NSBezierPath(roundedRect: swatch.insetBy(dx: 0.25, dy: 0.25), xRadius: 2, yRadius: 2)
            ring.lineWidth = 0.5
            ring.stroke()
            (name as NSString).draw(at: CGPoint(x: x + 13, y: y + (height - font.boundingRectForFont.height) / 2 + 1), withAttributes: attributes)
            x += 13 + textWidth + 12
        }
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
        let accent = NSColor.gubuAccent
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
