import AppKit
import HippoCore

/// Shows one file as text: plain text with line numbers, and for Markdown a
/// switch to the formatted view. Used by the viewer window and by the preview
/// area at the bottom of a pane.
@MainActor
public final class TextPreviewView: NSView {
    private enum Mode: Int {
        case text = 0
        case markdown = 1
    }

    private static let renderMarkdownKey = "Hippo.viewer.renderMarkdown"
    private static let wrapLinesKey = "Hippo.viewer.wrapLines"

    private let pathLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl()
    private let wrapButton = NSButton(checkboxWithTitle: NSLocalizedString("Wrap Lines", comment: "Text viewer checkbox"), target: nil, action: nil)
    private let reloadButton = NSButton()
    private let extraButtons = NSStackView()

    // Two separate text views: toggling a ruler on one scroll view leaves the
    // text misplaced, so plain text (with line numbers) and the formatted
    // Markdown each get their own.
    private let plainScroll = NSScrollView()
    private let plainText = NSTextView(usingTextLayoutManager: false)
    private let lineNumbers: LineNumberRulerView
    private let richScroll = NSScrollView()
    private let richText = NSTextView(usingTextLayoutManager: false)

    public private(set) var url: URL?
    private var loadedFile: TextPreview.Document?
    private var mode: Mode = .text

    /// Smaller header, for the pane preview.
    public let isCompact: Bool

    public init(compact: Bool = false) {
        isCompact = compact
        lineNumbers = LineNumberRulerView(textView: plainText)
        super.init(frame: .zero)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Buttons shown at the right end of the header (e.g. Close or Open in Window).
    public func addHeaderButton(_ button: NSButton) {
        extraButtons.addArrangedSubview(button)
    }

    public func show(_ url: URL?) {
        self.url = url
        guard let url else {
            pathLabel.stringValue = ""
            showMessage(NSLocalizedString("Select a file to preview it.", comment: "Text preview message"), bytes: nil)
            return
        }
        pathLabel.stringValue = isCompact ? url.lastPathComponent : (url.path as NSString).abbreviatingWithTildeInPath
        pathLabel.toolTip = url.path
        load()
    }

    public func reload() {
        let plainOrigin = plainScroll.contentView.bounds.origin
        let richOrigin = richScroll.contentView.bounds.origin
        load()
        plainScroll.contentView.scroll(to: plainOrigin)
        plainScroll.reflectScrolledClipView(plainScroll.contentView)
        richScroll.contentView.scroll(to: richOrigin)
        richScroll.reflectScrolledClipView(richScroll.contentView)
    }

    // MARK: - Layout

    private func configure() {
        pathLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        modeControl.segmentCount = 2
        modeControl.setLabel(NSLocalizedString("Text", comment: "Text viewer mode"), forSegment: Mode.text.rawValue)
        modeControl.setLabel(NSLocalizedString("Markdown", comment: "Text viewer mode"), forSegment: Mode.markdown.rawValue)
        modeControl.setToolTip(NSLocalizedString("Show the plain text with line numbers", comment: "Text viewer tooltip"), forSegment: Mode.text.rawValue)
        modeControl.setToolTip(NSLocalizedString("Show the Markdown formatted", comment: "Text viewer tooltip"), forSegment: Mode.markdown.rawValue)
        modeControl.trackingMode = .selectOne
        modeControl.controlSize = .small
        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))

        wrapButton.controlSize = .small
        wrapButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        wrapButton.target = self
        wrapButton.action = #selector(wrapChanged(_:))
        wrapButton.toolTip = NSLocalizedString("Wrap long lines at the window edge", comment: "Text viewer tooltip")
        wrapButton.state = (UserDefaults.standard.object(forKey: Self.wrapLinesKey) as? Bool ?? true) ? .on : .off

        configureIconButton(reloadButton, symbol: "arrow.clockwise",
                            label: NSLocalizedString("Reload", comment: "Text viewer button"),
                            tip: NSLocalizedString("Read the file again", comment: "Text viewer tooltip"))
        reloadButton.target = self
        reloadButton.action = #selector(reloadPressed(_:))

        extraButtons.orientation = .horizontal
        extraButtons.spacing = 6

        let header = NSStackView(views: [pathLabel, NSView(), wrapButton, modeControl, reloadButton, extraButtons])
        header.orientation = .horizontal
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        for (scroll, text) in [(plainScroll, plainText), (richScroll, richText)] {
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = true
            text.usesRuler = false
            text.usesFindBar = true
            text.isIncrementalSearchingEnabled = true
            text.drawsBackground = true
            text.backgroundColor = .textBackgroundColor
            text.textContainerInset = NSSize(width: 6, height: 8)
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = false
            text.autoresizingMask = [.width]
            text.minSize = .zero
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            text.textContainer?.widthTracksTextView = true
            text.isAutomaticLinkDetectionEnabled = false

            scroll.documentView = text
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.translatesAutoresizingMaskIntoConstraints = false
            addSubview(scroll)
        }
        plainScroll.verticalRulerView = lineNumbers
        plainScroll.hasVerticalRuler = true
        plainScroll.rulersVisible = true
        plainScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: plainScroll.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lineNumbers.needsDisplay = true }
        }

        addSubview(header)
        addSubview(statusLabel)

        let inset: CGFloat = isCompact ? 8 : 14
        var constraints: [NSLayoutConstraint] = [
            header.topAnchor.constraint(equalTo: topAnchor, constant: isCompact ? 4 : 8),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),

            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -inset),
            statusLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: isCompact ? -4 : -7)
        ]
        for scroll in [plainScroll, richScroll] {
            constraints += [
                scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: isCompact ? 4 : 8),
                scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
                scroll.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: isCompact ? -3 : -6)
            ]
        }
        NSLayoutConstraint.activate(constraints)
        applyWrap()
        richScroll.isHidden = true
    }

    private func configureIconButton(_ button: NSButton, symbol: String, label: String, tip: String) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.isBordered = false
        button.bezelStyle = .texturedRounded
        button.toolTip = tip
    }

    /// An icon button styled like the header's own, for `addHeaderButton`.
    public func makeHeaderButton(symbol: String, label: String, tip: String, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton()
        configureIconButton(button, symbol: symbol, label: label, tip: tip)
        button.target = target
        button.action = action
        return button
    }

    // MARK: - Content

    private func load() {
        guard let url else { return }
        do {
            switch try TextPreview.load(url) {
            case .text(let loaded):
                loadedFile = loaded
                modeControl.isHidden = !loaded.isMarkdown
                let renderMarkdown = UserDefaults.standard.object(forKey: Self.renderMarkdownKey) as? Bool ?? true
                mode = loaded.isMarkdown && renderMarkdown ? .markdown : .text
                modeControl.selectedSegment = mode.rawValue
                fill()
                statusLabel.stringValue = Self.status(for: loaded)
            case .binary(let bytes):
                showMessage(NSLocalizedString("This file is not text, so it can't be shown here.", comment: "Text viewer message"), bytes: bytes)
            case .tooLarge(let bytes):
                showMessage(NSLocalizedString("This file is too large to show as text.", comment: "Text viewer message"), bytes: bytes)
            }
        } catch {
            showMessage(error.localizedDescription, bytes: nil)
        }
    }

    private func showMessage(_ message: String, bytes: Int?) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        plainScroll.isHidden = true
        richScroll.isHidden = false
        set(richText, NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.secondaryLabelColor
        ]))
        plainText.string = ""
        statusLabel.stringValue = bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
    }

    /// Fills both views once per load; switching modes only swaps which one
    /// is visible. (Re-filling the plain view while it was hidden left its
    /// text shifted under the line numbers.)
    private func fill() {
        guard let document = loadedFile else { return }
        plainScroll.isHidden = false
        richScroll.isHidden = false
        set(plainText, NSAttributedString(string: document.text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.textColor
        ]))
        set(richText, document.isMarkdown ? MarkdownRenderer.render(document.text) : NSAttributedString())
        lineNumbers.needsDisplay = true
        updateVisibility()
    }

    private func updateVisibility() {
        let plain = mode == .text
        plainScroll.isHidden = !plain
        richScroll.isHidden = plain
        wrapButton.isHidden = !plain
        if plain { lineNumbers.needsDisplay = true }
    }

    private func set(_ textView: NSTextView, _ text: NSAttributedString) {
        textView.textStorage?.setAttributedString(text)
        guard let scroll = textView.enclosingScrollView else { return }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func applyWrap() {
        let wrap = wrapButton.state == .on
        guard let container = plainText.textContainer else { return }
        plainScroll.hasHorizontalScroller = !wrap
        if wrap {
            plainText.isHorizontallyResizable = false
            container.widthTracksTextView = true
            plainText.frame.size.width = plainScroll.contentView.bounds.width
            container.containerSize = NSSize(width: plainScroll.contentView.bounds.width, height: .greatestFiniteMagnitude)
        } else {
            plainText.isHorizontallyResizable = true
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            plainText.sizeToFit()
        }
        lineNumbers.needsDisplay = true
    }

    static func status(for document: TextPreview.Document) -> String {
        let number = NumberFormatter()
        number.numberStyle = .decimal
        func format(_ value: Int) -> String { number.string(from: NSNumber(value: value)) ?? "\(value)" }
        return String(
            format: NSLocalizedString("%1$@ lines · %2$@ words · %3$@ characters · %4$@ · %5$@", comment: "Text viewer status line: lines, words, characters, file size, encoding"),
            format(document.lineCount),
            format(document.wordCount),
            format(document.characterCount),
            ByteCountFormatter.string(fromByteCount: Int64(document.byteCount), countStyle: .file),
            document.encodingName
        )
    }

    // MARK: - Actions

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        mode = Mode(rawValue: sender.selectedSegment) ?? .text
        UserDefaults.standard.set(mode == .markdown, forKey: Self.renderMarkdownKey)
        updateVisibility()
    }

    @objc private func wrapChanged(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: Self.wrapLinesKey)
        applyWrap()
    }

    @objc private func reloadPressed(_ sender: Any?) {
        reload()
    }
}
