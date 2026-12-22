import AppKit
import GubuCore
import AVKit
import PDFKit

/// Colored, indented JSON and XML for the preview's "Formatted" mode.
enum StructuredHighlighter {
    static func render(_ text: String, kind: StructuredText.Kind) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        let whole = NSRange(location: 0, length: (text as NSString).length)
        func paint(_ pattern: String, _ color: NSColor, group: Int = 0) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return }
            for match in regex.matches(in: text, range: whole) {
                let range = match.range(at: group)
                if range.location != NSNotFound { result.addAttribute(.foregroundColor, value: color, range: range) }
            }
        }
        switch kind {
        case .json:
            paint(#"-?\b\d+(\.\d+)?([eE][+-]?\d+)?\b"#, .systemOrange)
            paint(#"\b(true|false|null)\b"#, .systemPurple)
            paint(#""(?:[^"\\\n]|\\.)*""#, .systemGreen)
            paint(#"("(?:[^"\\\n]|\\.)*")\s*:"#, .systemPink, group: 1)
        case .xml:
            paint(#"</?[\w:.-]+|/?>"#, .systemBlue)
            paint(#"\s([\w:.-]+)="#, .systemOrange, group: 1)
            paint(#"="[^"]*"|='[^']*'"#, .systemGreen)
            paint(#"<!--.*?-->"#, .secondaryLabelColor)
            paint(#"<\?.*?\?>"#, .secondaryLabelColor)
        }
        return result
    }
}

/// Feeds a CSV table to an NSTableView: the first row becomes the column
/// headers, the rest the rows.
@MainActor
final class CSVTableSource: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private var rows: [[String]] = []

    func show(_ table: CSVTable, in tableView: NSTableView) {
        tableView.tableColumns.forEach(tableView.removeTableColumn)
        let header = table.rows.first ?? []
        rows = Array(table.rows.dropFirst())
        let font = NSFont.systemFont(ofSize: 12)
        let sample = rows.prefix(200)
        for index in 0..<table.columnCount {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(index)"))
            let title = index < header.count ? header[index] : ""
            column.title = title
            column.headerToolTip = title
            // Wide enough for the header and the longer of the first rows.
            let texts = [title] + sample.compactMap { index < $0.count ? $0[index] : nil }
            let widest = texts.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 40
            column.width = min(max(widest + 16, 44), 320)
            column.minWidth = 30
            tableView.addTableColumn(column)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.reloadData()
        tableView.scrollRowToVisible(0)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let index = tableView.tableColumns.firstIndex(of: tableColumn) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("csvCell")
        let field = (tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField) ?? {
            let field = NSTextField(labelWithString: "")
            field.identifier = identifier
            field.font = .systemFont(ofSize: 12)
            field.lineBreakMode = .byTruncatingTail
            field.cell?.truncatesLastVisibleLine = true
            return field
        }()
        let values = rows[row]
        let value = index < values.count ? values[index] : ""
        field.stringValue = value.replacingOccurrences(of: "\n", with: " ")
        field.toolTip = value.count > 30 ? value : nil
        // Numbers line up on the right, as in a spreadsheet.
        field.alignment = Self.looksNumeric(value) ? .right : .left
        return field
    }

    private static func looksNumeric(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count < 30 else { return false }
        return trimmed.allSatisfy { $0.isNumber || "+-.,%€$ ".contains($0) } && trimmed.contains(where: \.isNumber)
    }
}

/// Drag with the middle mouse button (pressing the wheel) to move a zoomed
/// preview, the file list or the icons around, as with a hand tool.
@MainActor
final class MiddleDragPanner {
    private weak var view: NSView?
    private let scrollView: () -> NSScrollView?
    private var monitor: Any?
    private var last: NSPoint?
    /// For content whose scroll view is out of reach (Quick Look draws in
    /// a process of its own): the drag goes to it as scroll-wheel events.
    private let scrollsWithWheelEvents: Bool
    /// What is left of each wheel step after rounding to whole points.
    private var wheelRest = CGPoint.zero

    init(view: NSView, scrollsWithWheelEvents: Bool = false, scrollView: @escaping () -> NSScrollView?) {
        self.view = view
        self.scrollsWithWheelEvents = scrollsWithWheelEvents
        self.scrollView = scrollView
    }

    /// Stops listening, for a view that is gone for now.
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if last != nil { NSCursor.pop() }
        last = nil
    }

    /// Call from viewDidMoveToWindow.
    func update() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard let window = view?.window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.otherMouseDown, .otherMouseDragged, .otherMouseUp]
        ) { [weak self, weak window] event in
            guard event.buttonNumber == 2, event.window === window, let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .otherMouseDown:
            guard let view, view.window === event.window, !view.isHiddenOrHasHiddenAncestor,
                  view.bounds.contains(view.convert(event.locationInWindow, from: nil)),
                  scrollView() != nil || scrollsWithWheelEvents else { return false }
            last = event.locationInWindow
            wheelRest = .zero
            NSCursor.closedHand.push()
            return true
        case .otherMouseDragged:
            guard let previous = last else { return false }
            guard let scroll = scrollView() else {
                guard scrollsWithWheelEvents else { return false }
                sendWheel(
                    dx: event.locationInWindow.x - previous.x,
                    dy: event.locationInWindow.y - previous.y,
                    like: event
                )
                last = event.locationInWindow
                return true
            }
            let clip = scroll.contentView
            let old = clip.convert(previous, from: nil)
            let new = clip.convert(event.locationInWindow, from: nil)
            var bounds = clip.bounds
            bounds.origin.x -= new.x - old.x
            bounds.origin.y -= new.y - old.y
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(clip)
            last = event.locationInWindow
            return true
        case .otherMouseUp:
            guard last != nil else { return false }
            last = nil
            NSCursor.pop()
            return true
        default:
            return false
        }
    }

    /// Moves the content under the pointer as far as the pointer went, by
    /// scroll-wheel events in points: the content follows the hand.
    private func sendWheel(dx: CGFloat, dy: CGFloat, like drag: NSEvent) {
        let x = dx + wheelRest.x
        let y = -dy + wheelRest.y
        let steps = (x: x.rounded(.towardZero), y: y.rounded(.towardZero))
        wheelRest = CGPoint(x: x - steps.x, y: y - steps.y)
        guard steps.x != 0 || steps.y != 0,
              let window = drag.window,
              let wheel = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: Int32(steps.y), wheel2: Int32(steps.x), wheel3: 0
              ) else { return }
        if let location = drag.cgEvent?.location { wheel.location = location }
        guard let event = NSEvent(cgEvent: wheel) else { return }
        window.sendEvent(event)
    }
}

/// Zoom for the preview: ⌥ and the scroll wheel (as in the 3D preview) or a
/// pinch on the trackpad. Unzoomed, the content fills the view; zoomed, it
/// scrolls.
@MainActor
final class ZoomScrollView: NSScrollView {
    static let maxZoom: CGFloat = 16

    init(content: NSView) {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = Self.maxZoom
        content.translatesAutoresizingMaskIntoConstraints = true
        documentView = content
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private lazy var panner = MiddleDragPanner(view: self) { [weak self] in self }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        panner.update()
    }

    override var isHidden: Bool {
        didSet { if isHidden { resetZoom() } }
    }

    /// Back to fitting the view.
    func resetZoom() {
        magnification = 1
        fitContent()
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
    }

    /// Zoomed out (almost) all the way: snap back to the fitted view, so no
    /// scroll bars are left over.
    private func snapBackIfZoomedOut() {
        if magnification < 1.02 { resetZoom() }
    }

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        if event.phase == .ended || event.phase == .cancelled { snapBackIfZoomedOut() }
    }

    override func tile() {
        super.tile()
        fitContent()
    }

    /// Unzoomed, the content is exactly as large as the visible area.
    private func fitContent() {
        guard let content = documentView, magnification <= 1.0001 else { return }
        let size = NSSize(width: floor(contentView.bounds.width), height: floor(contentView.bounds.height))
        if content.frame.size != size { content.frame = NSRect(origin: .zero, size: size) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.option) else {
            // Unzoomed there is nothing to scroll: let the pane scroll on.
            if magnification <= 1.0001 { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
            return
        }
        Self.zoom(by: event) { factor in
            let point = contentView.convert(event.locationInWindow, from: nil)
            setMagnification(min(max(magnification * factor, 1), Self.maxZoom), centeredAt: point)
            snapBackIfZoomedOut()
        }
    }

    /// Turns a scroll event into a zoom factor: up zooms in.
    static func zoom(by event: NSEvent, apply: (CGFloat) -> Void) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
        guard delta != 0 else { return }
        apply(exp(delta))
    }
}

/// A PDF view that zooms by pinching, with ⌥ and the scroll wheel, and
/// with ⌘+ / ⌘- / ⌘0 while it has the focus. Double-click fits the width
/// again.
final class ZoomPDFView: PDFView {
    /// While the page is fitted automatically, PDFView ties its zoom range
    /// to that fit, so pinching did nothing: zoom by hand within fixed limits.
    private static let minZoom: CGFloat = 0.1
    private static let maxZoom: CGFloat = 10

    func zoomStep(_ factor: CGFloat) { zoom(by: factor) }

    private func zoom(by factor: CGFloat) {
        let current = scaleFactor
        autoScales = false
        minScaleFactor = Self.minZoom
        maxScaleFactor = Self.maxZoom
        scaleFactor = min(max(current * factor, Self.minZoom), Self.maxZoom)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification)
    }

    /// PDFView hands scroll events to a scroll view inside it, so they
    /// never reach an override here: watch for ⌥-scrolls over this view.
    private var scrollMonitor: Any?

    private lazy var panner = MiddleDragPanner(view: self) { [weak self] in
        self?.documentView?.enclosingScrollView
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        panner.update()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        guard window != nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            // Plain scrolls pass straight through; only ⌥-scrolls are looked at.
            guard event.modifierFlags.contains(.option),
                  let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor,
                  self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            ZoomScrollView.zoom(by: event) { factor in self.zoom(by: factor) }
            return nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, !autoScales { resetZoom(); return }
        super.mouseDown(with: event)
    }

    /// Back to fitting the width.
    func resetZoom() { autoScales = true }
}

/// ⌘+ / ⌘- / ⌘0 belong to the list text size, unless a PDF preview has the
/// keyboard: then they zoom the PDF.
@MainActor
public enum PreviewKeyZoom {
    /// step > 0 zooms in, < 0 out, 0 fits the width. False when no PDF
    /// preview has the focus.
    public static func zoom(_ step: Int, in window: NSWindow?) -> Bool {
        guard let pdf = focusedPDF(in: window) else { return false }
        if step == 0 { pdf.resetZoom() } else { pdf.zoomStep(step > 0 ? 1.25 : 0.8) }
        return true
    }

    /// A PDF preview has the keyboard.
    public static func hasFocus(in window: NSWindow?) -> Bool { focusedPDF(in: window) != nil }

    private static func focusedPDF(in window: NSWindow?) -> ZoomPDFView? {
        var view = window?.firstResponder as? NSView
        while let current = view, !(current is ZoomPDFView) { view = current.superview }
        guard let pdf = view as? ZoomPDFView, pdf.document != nil else { return nil }
        return pdf
    }
}

/// A player that takes the keyboard on the first click anywhere in the
/// picture, so Space starts and stops playback right away.
final class PreviewPlayerView: AVPlayerView {
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The player's own subviews swallow clicks, so watch them with a
        // recognizer that lets every click through.
        let click = NSClickGestureRecognizer(target: self, action: #selector(takeFocus(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(click)
        let press = NSPressGestureRecognizer(target: self, action: #selector(takeFocus(_:)))
        press.minimumPressDuration = 0
        press.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(press)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func takeFocus(_ sender: Any?) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    override func mouseDown(with event: NSEvent) {
        takeFocus(nil)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
           let player {
            if player.rate == 0 {
                // At the end, start over.
                if let item = player.currentItem, item.currentTime() >= item.duration { player.seek(to: .zero) }
                player.play()
            } else {
                player.pause()
            }
            return
        }
        super.keyDown(with: event)
    }
}
