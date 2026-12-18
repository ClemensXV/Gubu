import AppKit
import GubuCore

/// Read-only viewer window for text files; the content is a `TextPreviewView`.
@MainActor
public final class TextViewerWindowController: NSWindowController, NSWindowDelegate {
    private let preview = TextPreviewView()

    public var onClose: ((TextViewerWindowController) -> Void)?

    public init() {
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 680),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 420, height: 260)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.contentView = preview
        TestWindowPlacement.place(window)
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(_ url: URL) {
        window?.title = url.lastPathComponent
        window?.representedURL = url
        preview.show(url)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        onClose?(self)
    }
}

/// Line numbers in the left margin of a text view. With wrapping on, a number
/// sits only beside the first part of each line.
final class LineNumberRulerView: NSRulerView {
    private weak var textView: NSTextView?
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    /// While comparing: the file line number for each shown line (nil for a gap).
    var customNumbers: [Int?]? {
        didSet { needsDisplay = true }
    }

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: nil, orientation: .verticalRuler)
        ruleThickness = 40
        clientView = textView
        NotificationCenter.default.addObserver(self, selector: #selector(contentChanged(_:)), name: NSText.didChangeNotification, object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(contentChanged(_:)), name: NSView.frameDidChangeNotification, object: textView)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func contentChanged(_ notification: Notification) {
        updateThickness()
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    private func updateThickness() {
        guard let text = textView?.string else { return }
        let digits = String(TextPreview.lineCount(of: text)).count
        let width = CGFloat(max(digits, 2)) * 7 + 16
        if abs(width - ruleThickness) > 0.5 { ruleThickness = width }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        guard let textView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return }
        // The separator runs from the top of line 1 to the bottom of the
        // last line, not through the margins, and scrolls with the text.
        let origin = convert(NSPoint(x: 0, y: textView.textContainerOrigin.y), from: textView).y
        let used = layoutManager.usedRect(for: container)
        let textTop = max(bounds.minY, origin)
        let textBottom = min(bounds.maxY, origin + max(used.maxY, font.boundingRectForFont.height))
        if textBottom > textTop {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.maxX - 1, y: textTop, width: 1, height: textBottom - textTop).fill()
        }
        let string = textView.string as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
        let visible = textView.visibleRect
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let characterRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let inset = textView.textContainerOrigin.y
        let offset = convert(NSPoint.zero, from: textView).y

        // Line number of the first visible character.
        var lineNumber = 1
        if characterRange.location > 0 {
            lineNumber = TextPreview.lineCount(of: string.substring(to: characterRange.location))
        }

        func drawNumber(_ number: Int, atCharacter index: Int) {
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let label = "\(number)" as NSString
            let size = label.size(withAttributes: attributes)
            let y = lineRect.minY + inset + offset + (lineRect.height - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y), withAttributes: attributes)
        }

        if string.length == 0 {
            drawNumber(1, atCharacter: 0)
            return
        }

        var index = characterRange.location
        let end = NSMaxRange(characterRange)
        while index < end {
            if let customNumbers {
                let row = lineNumber - 1
                if row < customNumbers.count, let number = customNumbers[row] {
                    drawNumber(number, atCharacter: index)
                }
            } else {
                drawNumber(lineNumber, atCharacter: index)
            }
            let lineRange = string.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(lineRange)
            lineNumber += 1
        }
        // The empty line after a final line break.
        if customNumbers == nil, end == string.length, index == string.length,
           let last = string.length > 0 ? string.character(at: string.length - 1) : nil,
           last == 0x0A || last == 0x0D {
            let rect = layoutManager.extraLineFragmentRect
            let label = "\(lineNumber)" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: rect.minY + inset + offset + (rect.height - size.height) / 2), withAttributes: attributes)
        }
    }
}

/// While comparing: a narrow strip at the inner edge of each side, next to
/// the other file, with an arrow beside the first row of each block of
/// differences that copies the block across. The strips of both sides meet
/// at the divider and read as one middle column, as in merge tools.
final class ComparisonArrowStrip: NSView {
    static let width: CGFloat = 22

    struct Arrow {
        /// Where the block's first row starts in the text (UTF-16 offset).
        let offset: Int
        let hunk: Int
    }
    var arrows: [Arrow] = [] {
        didSet { needsDisplay = true }
    }
    var pointsRight = true {
        didSet { needsDisplay = true }
    }
    var isEnabled = true {
        didSet { needsDisplay = true }
    }
    var background: NSColor = .textBackgroundColor {
        didSet { needsDisplay = true }
    }
    weak var textView: NSTextView?
    /// An arrow was clicked; gets the block number.
    var onArrowClick: ((Int) -> Void)?
    /// Where the arrows were drawn last, for clicks.
    private var arrowRects: [(rect: NSRect, hunk: Int)] = []

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
        // A hairline on the side facing this file's text.
        NSColor.separatorColor.setFill()
        NSRect(x: pointsRight ? 0 : bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        arrowRects = []
        guard let textView, let layoutManager = textView.layoutManager else { return }
        let length = (textView.string as NSString).length
        let symbol = pointsRight ? "arrow.right.circle.fill" : "arrow.left.circle.fill"
        let label = pointsRight
            ? NSLocalizedString("Copy Block to the Right", comment: "Compare arrow accessibility label")
            : NSLocalizedString("Copy Block to the Left", comment: "Compare arrow accessibility label")
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) else { return }
        let tint: NSColor = isEnabled ? .controlAccentColor : .tertiaryLabelColor
        let configured = image.withSymbolConfiguration(.init(paletteColors: [.white, tint])) ?? image
        let size: CGFloat = 14
        for arrow in arrows {
            let line: NSRect
            if arrow.offset < length {
                let glyph = layoutManager.glyphIndexForCharacter(at: arrow.offset)
                line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            } else {
                line = layoutManager.extraLineFragmentRect
            }
            let top = convert(NSPoint(x: 0, y: line.minY + textView.textContainerOrigin.y), from: textView).y
            let rect = NSRect(x: (bounds.width - size) / 2, y: top + (line.height - size) / 2, width: size, height: size)
            guard rect.maxY >= 0, rect.minY <= bounds.height else { continue }
            configured.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            arrowRects.append((rect.insetBy(dx: -3, dy: -2), arrow.hunk))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = arrowRects.first(where: { $0.rect.contains(point) }) else {
            super.mouseDown(with: event)
            return
        }
        if isEnabled {
            onArrowClick?(hit.hunk)
        } else {
            NSSound.beep()
        }
    }

    /// Test runs: what a click on block `hunk`'s arrow does.
    func pressArrow(_ hunk: Int) {
        guard arrows.contains(where: { $0.hunk == hunk }) else { return }
        if isEnabled { onArrowClick?(hunk) } else { NSSound.beep() }
    }
}

/// Text view that can tint whole lines (used to color compared rows).
final class PreviewTextView: NSTextView {
    var lineTints: [NSColor?] = [] {
        didSet { needsDisplay = true }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard !lineTints.isEmpty,
              let layoutManager, let textContainer else { return }
        let string = self.string as NSString
        let origin = textContainerOrigin
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = string.substring(to: characters.location).reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        var index = characters.location
        let end = NSMaxRange(characters)
        repeat {
            if line < lineTints.count, let tint = lineTints[line] {
                let glyph = layoutManager.glyphIndexForCharacter(at: min(index, max(string.length - 1, 0)))
                var fragment = string.length == 0 ? layoutManager.extraLineFragmentRect : layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                fragment.origin.y += origin.y
                tint.setFill()
                NSRect(x: bounds.minX, y: fragment.minY, width: bounds.width, height: fragment.height).fill()
            }
            let lineRange = string.lineRange(for: NSRange(location: min(index, string.length), length: 0))
            index = NSMaxRange(lineRange)
            line += 1
        } while index < end
        // A last, empty line (e.g. a gap row at the end) has no characters.
        if index == string.length, string.length > 0, string.hasSuffix("\n"),
           line < lineTints.count, let tint = lineTints[line] {
            var fragment = layoutManager.extraLineFragmentRect
            fragment.origin.y += origin.y
            tint.setFill()
            NSRect(x: bounds.minX, y: fragment.minY, width: bounds.width, height: fragment.height).fill()
        }
    }
}
