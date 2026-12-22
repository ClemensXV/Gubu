import AppKit
import AVKit
import GubuCore
import PDFKit
import UniformTypeIdentifiers
import ModelIO
import SceneKit
import SceneKit.ModelIO

/// Shows one file as text: plain text with line numbers, and for Markdown a
/// switch to the formatted view. Used by the viewer window and by the preview
/// area at the bottom of a pane.
@MainActor
public final class TextPreviewView: NSView {
    private enum Mode: Int {
        case text = 0
        case markdown = 1
    }

    private static let renderMarkdownKey = "Gubu.viewer.renderMarkdown"
    private static let wrapLinesKey = "Gubu.viewer.wrapLines"

    private let pathLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl()
    /// Shows pictures, scaled down to fit the preview.
    private let imageView = NSImageView()
    private lazy var imageZoom = ZoomScrollView(content: imageView)
    /// Shows 3D models (STL, OBJ, PLY, USDZ), turnable with the mouse.
    private let modelView = SCNView()
    /// Plays audio and video files macOS can play itself.
    private let playerView = PreviewPlayerView()
    private lazy var playerZoom = ZoomScrollView(content: playerView)
    /// Shows PDF documents, scrollable, fitted to the width.
    private let pdfView = ZoomPDFView()
    /// Shows CSV files as a table.
    private let tableScroll = NSScrollView()
    private let tableView = NSTableView()
    private let tableSource = CSVTableSource()
    /// Quick Look, for documents none of the views above shows.
    private let quickLookHost = QuickLookPreviewHost()
    /// Quick Look shows the file; for the tests.
    public var showsQuickLook: Bool { quickLookHost.isShowing }
    /// How a middle-button drag moves Quick Look's document; for the tests.
    public var quickLookPanMode: String { quickLookHost.panMode }
    /// What the second mode shows for the loaded text: Markdown, colored
    /// JSON/XML, or a table. Nil for plain text.
    private enum Formatted {
        case markdown
        case structured(NSAttributedString)
        case table(CSVTable)
    }
    private var formatted: Formatted?
    /// Picks the language for syntax colors, like an editor's language mode.
    private let languagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// Counts loads, so colors from an older file are not applied.
    private var highlightGeneration = 0
    private let wrapButton = NSButton(checkboxWithTitle: NSLocalizedString("Wrap Lines", comment: "Text viewer checkbox"), target: nil, action: nil)
    private let reloadButton = NSButton()
    private let editButton = NSButton()
    private let extraButtons = NSStackView()

    // Two separate text views: toggling a ruler on one scroll view leaves the
    // text misplaced, so plain text (with line numbers) and the formatted
    // Markdown each get their own.
    private let plainScroll = NSScrollView()
    private let plainText = PreviewTextView(usingTextLayoutManager: false)
    private let lineNumbers: LineNumberRulerView
    private var headerLeading: NSLayoutConstraint?
    private var header: NSStackView?
    private var headerMinHeight: NSLayoutConstraint?
    private var headerCollapsed: NSLayoutConstraint?
    private var headerTop: NSLayoutConstraint?
    /// The pane preview's controls, with the buttons added by
    /// `addHeaderButton`, for its tab: there they are not in the header.
    public let tabButtons = NSStackView()
    private var statusLeading: NSLayoutConstraint?
    private var baseInset: CGFloat = 12
    private let richScroll = NSScrollView()
    private let richText = NSTextView(usingTextLayoutManager: false)

    public private(set) var url: URL?
    /// A file (text, image, PDF, model, …) or a treemap is shown, not the
    /// treemap prompt or a message: only then are Reload and Open in Window
    /// offered.
    public private(set) var showsContent = false {
        didSet {
            reloadButton.isHidden = !showsContent && comparison == nil
            if showsContent != oldValue { onShowsContentChange?(showsContent) }
        }
    }
    public var onShowsContentChange: ((Bool) -> Void)?

    // Treemap of a selected folder: scanned only on request (the scan walks
    // everything below the folder), kept for the session.
    private let treemap = TreemapView()
    private let treemapPrompt = TreemapPromptView()
    private let treemapUpButton = NSButton()
    private var treemapCancel: FolderSizer.CancelFlag?
    /// A treemap item was clicked: show it in the other pane. The flag is
    /// true for "N smaller items", whose URL is their folder.
    /// An item clicked in the treemap.
    public struct TreemapClick {
        public let url: URL
        public let isFolder: Bool
        /// The folder the map was made for: each map has its own tab.
        public let mapRoot: URL
        /// Command-click: always a new tab.
        public let newTab: Bool
    }
    public var onRevealItem: ((TreemapClick) -> Void)?
    /// The treemap zoomed into a folder (or back out): the pane follows.
    public var onTreemapFolder: ((URL) -> Void)?
    private var treemapScanning: URL?
    private static var treemapCache: [URL: SizeTree] = [:]

    /// One side of a file comparison, while one is shown.
    public struct ComparisonSide {
        public let rows: [FileComparison.Row]
        public let isLeft: Bool
        public let leftURL: URL
        public let rightURL: URL
        public let summary: FileComparison.Summary
        /// The first row of each block of differences, in order: each gets
        /// an arrow that copies the block to the other file.
        public let hunkRows: [Int]
        /// Why the other file can't take blocks (read-only); the arrows are
        /// then off. Nil when it can.
        public let blockedReason: String?
        /// This side has copied blocks that are not saved yet.
        public let isModified: Bool

        public init(rows: [FileComparison.Row], isLeft: Bool, leftURL: URL, rightURL: URL, summary: FileComparison.Summary,
                    hunkRows: [Int] = [], blockedReason: String? = nil, isModified: Bool = false) {
            self.rows = rows
            self.isLeft = isLeft
            self.leftURL = leftURL
            self.rightURL = rightURL
            self.summary = summary
            self.hunkRows = hunkRows
            self.blockedReason = blockedReason
            self.isModified = isModified
        }
    }
    public private(set) var comparison: ComparisonSide?
    /// Leaves comparison mode (the back button).
    public var onExitComparison: (() -> Void)?
    /// Vertical scroll position while comparing, for the other side to follow.
    /// Scroll offset from the start of the text, so both sides line up
    /// even when their line-number columns differ in width.
    public var onComparisonScroll: ((NSPoint) -> Void)?
    /// An arrow was clicked: copy block number n to the other file.
    public var onSendHunk: ((Int) -> Void)?
    /// Save pressed while comparing: write this side's copied blocks.
    public var onSaveComparison: (() -> Void)?
    private var isSyncingScroll = false
    private let backButton = NSButton()
    private let saveButton = NSButton(title: NSLocalizedString("Save", comment: "Compare preview button"), target: nil, action: nil)
    /// The arrows that copy blocks across, at the edge next to the other file.
    private let arrowStrip = ComparisonArrowStrip()
    private var plainLeading: NSLayoutConstraint?
    private var plainTrailing: NSLayoutConstraint?
    private var stripAtLeading: NSLayoutConstraint?
    private var stripAtTrailing: NSLayoutConstraint?
    private var loadedFile: TextPreview.Document?
    private var mode: Mode = .text

    /// Smaller header, for the pane preview.
    public let isCompact: Bool

    /// The theme's preview background, or nil for the system colors.
    public func applyBackground(_ color: NSColor?) {
        let background = color ?? .textBackgroundColor
        themeBackground = color
        wantsLayer = true
        layer?.backgroundColor = color?.cgColor
        plainText.backgroundColor = background
        richText.backgroundColor = background
        arrowStrip.background = background
        pdfView.backgroundColor = background
        updateModelBackground()
    }

    /// The theme's preview background, kept for the 3D view.
    private var themeBackground: NSColor?

    /// A light gray model disappears on a light background, so in a light
    /// appearance the 3D view gets a mid gray, as slicers use; in a dark
    /// one it keeps the preview's own background.
    private func updateModelBackground() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        modelView.backgroundColor = isDark
            ? (themeBackground ?? .textBackgroundColor)
            : NSColor(calibratedWhite: 0.42, alpha: 1)
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateModelBackground()
        // Syntax colors are fixed colors from a light or a dark highlight.js
        // theme, unlike the system colors of everything else: after a switch
        // between light and dark (a Gubu theme or the system's), the code is
        // colored again for the new background.
        if let highlightedDark, highlightedDark != isDarkAppearance {
            applySyntaxColors()
        }
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Whether the shown syntax colors were made for a dark background;
    /// nil while no code is colored.
    private var highlightedDark: Bool?

    #if DEBUG
    /// Test runs: the color of the first character of the plain text, as
    /// sRGB hex ("system" before syntax colors), and the file it belongs to.
    public var testFirstTextColor: String {
        guard let storage = plainText.textStorage, storage.length > 0,
              let color = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor else { return "none" }
        // A system color (no syntax colors yet) depends on the appearance.
        if color.type == .catalog { return "\(url?.lastPathComponent ?? "-") system" }
        guard let rgb = color.usingColorSpace(.sRGB) else { return "none" }
        let hex = String(format: "%02x%02x%02x", Int(rgb.redComponent * 255), Int(rgb.greenComponent * 255), Int(rgb.blueComponent * 255))
        return "\(url?.lastPathComponent ?? "-") \(hex)"
    }
    #endif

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
        if comparison != nil { endComparisonDisplay() }
        self.url = url
        pendingScroll = nil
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
        // Text loads in the background: the scroll position is put back
        // once it is shown.
        pendingScroll = (plainOrigin, richOrigin)
        load()
        restorePendingScroll()
    }

    private var pendingScroll: (plain: NSPoint, rich: NSPoint)?

    private func restorePendingScroll() {
        guard let origins = pendingScroll else { return }
        plainScroll.contentView.scroll(to: origins.plain)
        plainScroll.reflectScrolledClipView(plainScroll.contentView)
        richScroll.contentView.scroll(to: origins.rich)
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
        reloadButton.isHidden = true

        configureIconButton(editButton, symbol: "pencil",
                            label: NSLocalizedString("Edit", comment: "Text viewer button"),
                            tip: NSLocalizedString("Open the file in the editor chosen in Settings (⌘E)", comment: "Text viewer tooltip"))
        editButton.target = self
        editButton.action = #selector(editPressed(_:))
        editButton.isHidden = true

        extraButtons.orientation = .horizontal
        extraButtons.spacing = 6

        configureIconButton(backButton, symbol: "arrow.uturn.backward",
                            label: NSLocalizedString("Back to Preview", comment: "Compare preview button"),
                            tip: NSLocalizedString("End the comparison and show the normal preview again", comment: "Compare preview tooltip"))
        backButton.target = self
        backButton.action = #selector(backPressed(_:))
        backButton.isHidden = true

        // Text, not an icon, in the accent color: it is only there while
        // this file has unsaved copied blocks, and should be seen.
        saveButton.bezelStyle = .rounded
        saveButton.controlSize = .small
        saveButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        saveButton.bezelColor = .controlAccentColor
        saveButton.toolTip = NSLocalizedString("Save the blocks copied into this file (⌘S)", comment: "Compare preview tooltip")
        saveButton.target = self
        saveButton.action = #selector(savePressed(_:))
        saveButton.isHidden = true
        arrowStrip.textView = plainText
        arrowStrip.isHidden = true
        arrowStrip.translatesAutoresizingMaskIntoConstraints = false
        arrowStrip.onArrowClick = { [weak self] hunk in
            guard let self else { return }
            // The text takes the keyboard, so ⌘Z and ⌘S go to this comparison.
            self.window?.makeFirstResponder(self.plainText)
            self.onSendHunk?(hunk)
        }

        languagePopup.controlSize = .small
        languagePopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged(_:))
        languagePopup.toolTip = NSLocalizedString("Language for syntax colors", comment: "Text viewer tooltip")
        languagePopup.isHidden = true
        configureIconButton(treemapUpButton, symbol: "arrow.up.left.and.arrow.down.right",
                            label: NSLocalizedString("Zoom Out", comment: "Treemap button"),
                            tip: NSLocalizedString("Show the enclosing folder in the treemap again", comment: "Treemap tooltip"))
        treemapUpButton.target = self
        treemapUpButton.action = #selector(treemapUpPressed(_:))
        treemapUpButton.isHidden = true
        // The pane preview gives its room to the content: the name sits at
        // the right end of the status line, every control goes into the
        // Preview tab (`tabButtons`), and the header takes no room.
        let headerViews: [NSView] = isCompact
            ? [NSView()]
            : [pathLabel, NSView(), languagePopup, wrapButton, modeControl, saveButton, backButton, treemapUpButton, editButton, reloadButton, extraButtons]
        let header = NSStackView(views: headerViews)
        header.orientation = .horizontal
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        self.header = header
        if isCompact {
            tabButtons.orientation = .horizontal
            tabButtons.spacing = 8
            for control in [reloadButton, extraButtons, editButton, saveButton, backButton, treemapUpButton, modeControl, languagePopup, wrapButton] as [NSView] {
                tabButtons.addArrangedSubview(control)
            }
            pathLabel.alignment = .right
            pathLabel.textColor = .secondaryLabelColor
            pathLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            pathLabel.setContentCompressionResistancePriority(.init(200), for: .horizontal)
            pathLabel.translatesAutoresizingMaskIntoConstraints = false
            statusLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            addSubview(pathLabel)
        }

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        // Long text (the treemap shows names on hover) truncates instead of
        // widening the preview, the panes and the window.
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lineNumbers.needsDisplay = true
                self.arrowStrip.needsDisplay = true
                if self.comparison != nil, !self.isSyncingScroll {
                    let clip = self.plainScroll.contentView
                    self.onComparisonScroll?(NSPoint(
                        x: clip.bounds.origin.x + clip.contentInsets.left,
                        y: clip.bounds.origin.y
                    ))
                }
            }
        }

        addSubview(header)
        addSubview(statusLabel)
        let headerMinHeight = header.heightAnchor.constraint(greaterThanOrEqualToConstant: 20)
        self.headerMinHeight = headerMinHeight
        headerCollapsed = header.heightAnchor.constraint(equalToConstant: 0)
        let headerTop = header.topAnchor.constraint(equalTo: topAnchor, constant: isCompact ? 4 : 8)
        self.headerTop = headerTop

        let inset: CGFloat = isCompact ? 12 : 16
        baseInset = inset
        let headerLeading = header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset)
        let statusLeading = statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset)
        self.headerLeading = headerLeading
        self.statusLeading = statusLeading
        var constraints: [NSLayoutConstraint] = [
            headerTop,
            headerLeading,
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            headerMinHeight,

            statusLeading,
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -inset),
            statusLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: isCompact ? -4 : -7)
        ]
        if isCompact {
            // The name, at the right end of the status line; it gives way
            // first and then shows its start and end.
            constraints += [
                pathLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                pathLabel.firstBaselineAnchor.constraint(equalTo: statusLabel.firstBaselineAnchor),
                pathLabel.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: 12)
            ]
        }
        imageView.imageScaling = .scaleProportionallyDown
        // The picture adapts to the preview, never the other way round: an
        // image view otherwise asks for its full pixel size and pushes the
        // dividers and the window around.
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            imageView.setContentCompressionResistancePriority(.init(1), for: orientation)
            imageView.setContentHuggingPriority(.init(1), for: orientation)
        }
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.animates = true
        imageView.isHidden = true
        imageZoom.isHidden = true
        imageZoom.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageZoom)
        constraints += [
            imageZoom.topAnchor.constraint(equalTo: header.bottomAnchor, constant: isCompact ? 4 : 8),
            imageZoom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            imageZoom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            imageZoom.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: isCompact ? -3 : -6)
        ]
        modelView.allowsCameraControl = true
        modelView.autoenablesDefaultLighting = true
        modelView.antialiasingMode = .multisampling4X
        modelView.isHidden = true
        modelView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(modelView)
        updateModelBackground()

        treemap.isHidden = true
        treemap.translatesAutoresizingMaskIntoConstraints = false
        treemap.onHover = { [weak self] node in self?.showTreemapStatus(hovering: node) }
        treemap.onClick = { [weak self] node, newTab in
            guard let self else { return }
            self.onRevealItem?(.init(
                url: node.url, isFolder: node.isMerged,
                mapRoot: self.treemap.root?.url ?? node.url, newTab: newTab
            ))
        }
        treemap.onZoom = { [weak self] node in
            guard let self else { return }
            self.treemapUpButton.isHidden = !self.treemap.canZoomOut
            self.pathLabel.stringValue = node.name
            self.showTreemapStatus(hovering: nil)
            self.url = node.url
            self.onTreemapFolder?(node.url)
        }
        addSubview(treemap)
        // A big target: most of the preview is one button.
        treemapPrompt.onClick = { [weak self] in self?.startTreemap() }
        treemapPrompt.toolTip = NSLocalizedString("Scans the folder and everything in it, then shows which files and folders take the most space. Large folders can take a while.", comment: "Preview tooltip")
        treemapPrompt.isHidden = true
        treemapPrompt.translatesAutoresizingMaskIntoConstraints = false
        addSubview(treemapPrompt)
        constraints += [
            treemap.topAnchor.constraint(equalTo: header.bottomAnchor, constant: isCompact ? 4 : 8),
            treemap.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            treemap.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            treemap.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: isCompact ? -3 : -6),
            treemapPrompt.centerXAnchor.constraint(equalTo: treemap.centerXAnchor),
            treemapPrompt.centerYAnchor.constraint(equalTo: treemap.centerYAnchor),
            // As large as allowed (80 % by 75 %, at most 560 × 240), but only
            // with the weakest pull, so it never sizes the preview or window.
            treemapPrompt.widthAnchor.constraint(lessThanOrEqualTo: treemap.widthAnchor, multiplier: 0.8),
            treemapPrompt.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            treemapPrompt.widthAnchor.constraint(equalToConstant: 560).withPriority(.init(1)),
            treemapPrompt.heightAnchor.constraint(lessThanOrEqualTo: treemap.heightAnchor, multiplier: 0.75),
            treemapPrompt.heightAnchor.constraint(lessThanOrEqualToConstant: 240),
            treemapPrompt.heightAnchor.constraint(equalToConstant: 240).withPriority(.init(1))
        ]
        constraints += [
            modelView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: isCompact ? 4 : 8),
            modelView.leadingAnchor.constraint(equalTo: leadingAnchor),
            modelView.trailingAnchor.constraint(equalTo: trailingAnchor),
            modelView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: isCompact ? -3 : -6)
        ]
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.backgroundColor = .textBackgroundColor
        pdfView.isHidden = true
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = [.solidVerticalGridLineMask]
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.allowsColumnReordering = false
        tableView.style = .plain
        tableView.rowHeight = 20
        tableScroll.documentView = tableView
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.isHidden = true
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        playerView.isHidden = true
        playerZoom.isHidden = true
        for extra in [pdfView, tableScroll, playerZoom, quickLookHost] as [NSView] {
            extra.translatesAutoresizingMaskIntoConstraints = false
            addSubview(extra)
            constraints += [
                extra.topAnchor.constraint(equalTo: header.bottomAnchor, constant: isCompact ? 4 : 8),
                extra.leadingAnchor.constraint(equalTo: leadingAnchor),
                extra.trailingAnchor.constraint(equalTo: trailingAnchor),
                extra.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: isCompact ? -3 : -6)
            ]
        }
        for scroll in [plainScroll, richScroll] {
            let leading = scroll.leadingAnchor.constraint(equalTo: leadingAnchor)
            let trailing = scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
            if scroll === plainScroll {
                plainLeading = leading
                plainTrailing = trailing
            }
            constraints += [
                scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: isCompact ? 4 : 8),
                leading,
                trailing,
                scroll.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: isCompact ? -3 : -6)
            ]
        }
        addSubview(arrowStrip)
        stripAtLeading = arrowStrip.leadingAnchor.constraint(equalTo: leadingAnchor)
        stripAtTrailing = arrowStrip.trailingAnchor.constraint(equalTo: trailingAnchor)
        constraints += [
            arrowStrip.topAnchor.constraint(equalTo: plainScroll.topAnchor),
            arrowStrip.bottomAnchor.constraint(equalTo: plainScroll.bottomAnchor),
            arrowStrip.widthAnchor.constraint(equalToConstant: ComparisonArrowStrip.width)
        ]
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
        hideImage()
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey])
        let isLocal = PreviewRouting.isLocal(url)
        let facts = PreviewRouting.Facts(
            isDirectory: values?.isDirectory == true,
            isLocal: isLocal,
            isMedia: values?.isDirectory != true && Self.isMedia(url),
            contentType: values?.contentType
        )
        let renderer = PreviewRouting.renderer(for: url, facts)
        if renderer == .folder {
            showsContent = false
            loadFolder(url)
            return
        }
        showsContent = true
        // Text files, SVG included, can be opened in the editor from here.
        editButton.isHidden = true
        switch renderer {
        case .folder, .text: break
        case .svg:
            editButton.isHidden = false
            loadSVG(url)
            return
        case .media: loadMedia(url); return
        case .image: loadImage(url); return
        case .model: loadModel(url); return
        case .archive: loadArchive(url); return
        case .pdf: loadPDF(url); return
        case .quickLook: showQuickLook(url); return
        }
        // Reading the file can take a moment on a network share or in
        // iCloud: do it off the main thread so the selection shows at once.
        loadedFile = nil
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<TextPreview.Result, Error> in
                Result { try TextPreview.load(url) }
            }.value
            guard let self, self.url == url, self.comparison == nil else { return }
            // Not text, but perhaps a document Quick Look knows.
            if case .success(.binary) = result, PreviewRouting.quickLookForBinary(isLocal: isLocal),
               await QuickLookPreviewHost.hasOwnPreview(url) {
                guard self.url == url, self.comparison == nil else { return }
                self.showQuickLook(url)
                return
            }
            guard self.url == url, self.comparison == nil else { return }
            self.showText(result, url: url)
            self.restorePendingScroll()
            self.pendingScroll = nil
        }
    }

    private func showText(_ result: Result<TextPreview.Result, Error>, url: URL) {
        do {
            switch try result.get() {
            case .text(let loaded):
                loadedFile = loaded
                editButton.isHidden = false
                formatted = Self.formatted(for: url, loaded)
                modeControl.isHidden = formatted == nil
                modeControl.setLabel(Self.formattedLabel(formatted), forSegment: Mode.markdown.rawValue)
                let renderMarkdown = UserDefaults.standard.object(forKey: Self.renderMarkdownKey) as? Bool ?? true
                mode = formatted != nil && renderMarkdown ? .markdown : .text
                modeControl.selectedSegment = mode.rawValue
                fill()
                statusLabel.stringValue = Self.status(for: loaded)
                if case .table(let table)? = formatted {
                    statusLabel.stringValue = String(
                        format: NSLocalizedString("%d rows × %d columns · separated by %@", comment: "CSV preview status"),
                        max(table.rows.count - 1, 0), table.columnCount, table.delimiterName
                    ) + " · " + ByteCountFormatter.string(fromByteCount: Int64(loaded.byteCount), countStyle: .file)
                }
            case .binary(let bytes):
                showMessage(NSLocalizedString("This file is not text, so it can't be shown here.", comment: "Text viewer message"), bytes: bytes)
            case .tooLarge(let bytes):
                showMessage(NSLocalizedString("This file is too large to show as text.", comment: "Text viewer message"), bytes: bytes)
            }
        } catch {
            showMessage(error.localizedDescription, bytes: nil)
        }
    }

    // MARK: - Quick Look

    private func showQuickLook(_ url: URL) {
        hideImage()
        showsContent = true
        loadedFile = nil
        editButton.isHidden = true
        modeControl.isHidden = true
        wrapButton.isHidden = true
        plainScroll.isHidden = true
        richScroll.isHidden = true
        quickLookHost.show(url)
        // Kind and size, as for the other previews (a package, such as an
        // RTFD, has no size of its own: only its kind shows).
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey])
        var parts: [String] = []
        if let kind = values?.localizedTypeDescription { parts.append(kind) }
        if let bytes = values?.fileSize {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        statusLabel.stringValue = parts.joined(separator: " · ")
        needsLayout = true
    }

    // MARK: - Archives

    /// Lists what an archive holds, read-only: folders first in their tree,
    /// with sizes, so the contents can be checked without unpacking.
    private func loadImage(_ url: URL) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        showMessage(NSLocalizedString("Loading image…", comment: "Image preview message"), bytes: nil, loading: true)
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        Task { [weak self] in
            let preview = await Task.detached(priority: .userInitiated) { ImagePreview.load(url) }.value
            guard let self, self.url == url, self.comparison == nil else { return }
            guard let preview else {
                self.showMessage(NSLocalizedString("This image can't be shown.", comment: "Image preview message"), bytes: bytes)
                return
            }
            self.showImage(preview, bytes: bytes, url: url)
        }
    }

    private func showImage(_ preview: ImagePreview, bytes: Int?, url: URL) {
        plainScroll.isHidden = true
        richScroll.isHidden = true
        // Animated GIFs play when loaded in full; everything else uses the
        // downscaled image.
        imageView.imageScaling = .scaleProportionallyDown
        if url.pathExtension.lowercased() == "gif", let animated = NSImage(contentsOf: url) {
            imageView.image = animated
        } else {
            imageView.image = NSImage(cgImage: preview.image, size: .zero)
        }
        imageView.isHidden = false
        imageZoom.isHidden = false
        var parts = ["\(preview.pixelWidth) × \(preview.pixelHeight)"]
        if let type = preview.typeName { parts.append(type) }
        if let bytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        statusLabel.stringValue = parts.joined(separator: " · ")
    }

    private func hideImage() {
        hideTreemap()
        languagePopup.isHidden = true
        highlightGeneration += 1
        highlightedDark = nil
        playerView.player?.pause()
        playerView.player = nil
        playerView.isHidden = true
        playerZoom.isHidden = true
        pdfView.isHidden = true
        pdfView.document = nil
        pdfView.resetZoom()
        tableScroll.isHidden = true
        formatted = nil
        imageView.isHidden = true
        imageZoom.isHidden = true
        imageView.image = nil
        modelView.isHidden = true
        modelView.scene = nil
        quickLookHost.clear()
    }

    // MARK: - Treemap

    private func hideTreemap() {
        treemapCancel?.cancel()
        treemapCancel = nil
        treemapScanning = nil
        treemap.isHidden = true
        treemapPrompt.isHidden = true
        treemapUpButton.isHidden = true
    }

    private func loadFolder(_ url: URL) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        plainScroll.isHidden = true
        richScroll.isHidden = true
        // A folder inside the last treemap: move the map there instead of
        // starting over, so the pane and the map stay in step.
        if let node = treemap.folder(for: url) {
            treemapPrompt.isHidden = true
            treemap.isHidden = false
            treemap.display(node)
            treemapUpButton.isHidden = !treemap.canZoomOut
            showTreemapStatus(hovering: nil)
            showsContent = true
            return
        }
        if let tree = Self.treemapCache[url] {
            showTreemap(tree)
            return
        }
        treemap.clear()
        treemap.isHidden = false
        treemapPrompt.isHidden = false
        treemapPrompt.isScanning = false
        statusLabel.stringValue = NSLocalizedString("Folder", comment: "File kind")
    }

    /// Scans the shown folder and draws its treemap (the button, or Show
    /// Treemap in the context menu).
    public func startTreemap() {
        guard let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return }
        if let tree = Self.treemapCache[url] {
            showTreemap(tree)
            return
        }
        guard treemapScanning != url else { return }
        treemapCancel?.cancel()
        let cancel = FolderSizer.CancelFlag()
        treemapCancel = cancel
        treemapScanning = url
        treemapPrompt.isHidden = false
        treemapPrompt.isScanning = true
        statusLabel.stringValue = NSLocalizedString("Scanning…", comment: "Treemap button while scanning")
        Task { [weak self] in
            let tree = await Task.detached(priority: .userInitiated) {
                SizeTree.scan(url, cancel: cancel) { progress in
                    Task { @MainActor in
                        guard let self, self.treemapScanning == url else { return }
                        self.statusLabel.stringValue = String(
                            format: NSLocalizedString("Scanning… %@ items, %@", comment: "Treemap scan progress"),
                            NumberFormatter.localizedString(from: NSNumber(value: progress.items), number: .decimal),
                            TreemapView.size(progress.bytes)
                        )
                    }
                }
            }.value
            guard let self, self.url == url, self.treemapScanning == url, let tree else { return }
            self.treemapScanning = nil
            self.treemapCancel = nil
            Self.treemapCache[url] = tree
            self.showTreemap(tree)
        }
    }

    private func showTreemap(_ tree: SizeTree) {
        treemapPrompt.isHidden = true
        treemap.isHidden = false
        treemap.show(tree)
        treemapUpButton.isHidden = true
        showTreemapStatus(hovering: nil)
        showsContent = true
    }

    private func showTreemapStatus(hovering node: SizeTree?) {
        guard let shown = treemap.current else { return }
        if let node {
            let share = shown.size > 0 ? Double(node.size) / Double(shown.size) : 0
            statusLabel.stringValue = "\(node.name) · \(TreemapView.size(node.size)) · "
                + String(format: NSLocalizedString("%.1f %% of “%@”", comment: "Treemap status: share of the shown folder"), share * 100, shown.name)
        } else {
            statusLabel.stringValue = String(
                format: NSLocalizedString("%@ · %@ files · %@ folders · click shows it in the other pane, double-click zooms in", comment: "Treemap status"),
                TreemapView.size(shown.size),
                NumberFormatter.localizedString(from: NSNumber(value: shown.fileCount), number: .decimal),
                NumberFormatter.localizedString(from: NSNumber(value: shown.folderCount), number: .decimal)
            )
        }
    }

    @objc private func treemapUpPressed(_ sender: Any?) {
        treemap.zoomOut()
    }

    // MARK: - Formatted text, tables and PDF

    private static func formatted(for url: URL, _ document: TextPreview.Document) -> Formatted? {
        if document.isMarkdown { return .markdown }
        if CSVTable.isTable(url) {
            let table = CSVTable(text: document.text, delimiter: url.pathExtension.lowercased() == "tsv" ? "\t" : nil)
            return table.columnCount > 0 ? .table(table) : nil
        }
        if let kind = StructuredText.kind(for: url),
           document.text.utf8.count < 5_000_000,
           let pretty = StructuredText.format(document.text, as: kind) {
            return .structured(StructuredHighlighter.render(pretty, kind: kind))
        }
        return nil
    }

    private static func formattedLabel(_ formatted: Formatted?) -> String {
        switch formatted {
        case .table?: return NSLocalizedString("Table", comment: "Text viewer mode")
        case .structured?: return NSLocalizedString("Formatted", comment: "Text viewer mode")
        default: return NSLocalizedString("Markdown", comment: "Text viewer mode")
        }
    }

    // MARK: - Syntax colors

    private static func syntaxKey(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        return "Gubu.syntax." + (ext.isEmpty ? url.lastPathComponent.lowercased() : ext)
    }

    /// The language chosen for this kind of file, or the one its name
    /// suggests; nil for plain text.
    private func syntaxLanguage(for url: URL) -> String? {
        if let chosen = UserDefaults.standard.string(forKey: Self.syntaxKey(for: url)) {
            return chosen.isEmpty ? nil : chosen
        }
        return SyntaxHighlighter.shared.language(for: url)
    }

    /// Fills the language menu and colors the plain text in the background.
    private func applySyntaxColors() {
        highlightGeneration += 1
        highlightedDark = nil
        guard let url, let document = loadedFile, comparison == nil, !document.isMarkdown else {
            languagePopup.isHidden = true
            return
        }
        if case .table? = formatted { languagePopup.isHidden = true; return }
        let language = syntaxLanguage(for: url)
        let plain = NSLocalizedString("Plain Text", comment: "Syntax language menu item")
        languagePopup.removeAllItems()
        languagePopup.addItem(withTitle: plain)
        languagePopup.menu?.addItem(.separator())
        for name in SyntaxHighlighter.shared.languages() {
            languagePopup.addItem(withTitle: name)
            languagePopup.lastItem?.representedObject = name
        }
        if let language, let item = languagePopup.itemArray.first(where: { $0.representedObject as? String == language }) {
            languagePopup.select(item)
        } else {
            languagePopup.selectItem(at: 0)
        }
        languagePopup.isHidden = mode != .text
        guard let language, document.byteCount <= SyntaxHighlighter.maxBytes else { return }
        let generation = highlightGeneration
        let dark = isDarkAppearance
        highlightedDark = dark
        SyntaxHighlighter.shared.colors(for: document.text, language: language, dark: dark) { [weak self] runs in
            guard let self, let runs, generation == self.highlightGeneration,
                  let storage = self.plainText.textStorage, storage.length == (document.text as NSString).length else { return }
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
            for (range, color) in runs where NSMaxRange(range) <= storage.length {
                storage.addAttribute(.foregroundColor, value: color, range: range)
            }
            storage.endEditing()
        }
    }

    @objc private func languageChanged(_ sender: NSPopUpButton) {
        guard let url else { return }
        UserDefaults.standard.set(sender.selectedItem?.representedObject as? String ?? "", forKey: Self.syntaxKey(for: url))
        fill()
    }

    // MARK: - SVG, audio and video

    /// Vector images draw through NSImage, which reads SVG.
    private func loadSVG(_ url: URL) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        guard let image = NSImage(contentsOf: url), image.size.width > 0 else {
            showMessage(NSLocalizedString("This image can't be shown.", comment: "Image preview message"), bytes: bytes)
            return
        }
        plainScroll.isHidden = true
        richScroll.isHidden = true
        // Draw vectors sharply at any size: scale up small drawings too.
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.image = image
        imageView.isHidden = false
        imageZoom.isHidden = false
        var parts = ["\(Int(image.size.width.rounded())) × \(Int(image.size.height.rounded()))", "SVG"]
        if let bytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        statusLabel.stringValue = parts.joined(separator: " · ")
    }

    private static func isMedia(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()),
              type.conforms(to: .audiovisualContent) else { return false }
        return AVURLAsset.audiovisualTypes().contains(AVFileType(type.identifier))
    }

    private func loadMedia(_ url: URL) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        plainScroll.isHidden = true
        richScroll.isHidden = true
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        let asset = AVURLAsset(url: url)
        playerView.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        playerView.isHidden = false
        playerZoom.isHidden = false
        statusLabel.stringValue = bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
        Task { [weak self] in
            let duration = (try? await asset.load(.duration))?.seconds ?? 0
            let video = try? await asset.loadTracks(withMediaType: .video).first
            let size = try? await video?.load(.naturalSize)
            let transform = try? await video?.load(.preferredTransform)
            guard let self, self.url == url else { return }
            var parts: [String] = []
            if duration.isFinite, duration > 0 {
                let formatter = DateComponentsFormatter()
                formatter.allowedUnits = duration >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
                formatter.zeroFormattingBehavior = .pad
                if let text = formatter.string(from: duration) { parts.append(text) }
            }
            if let size, size.width > 0 {
                let shown = transform.map { size.applying($0) } ?? size
                parts.append("\(Int(abs(shown.width))) × \(Int(abs(shown.height)))")
            } else {
                parts.append(NSLocalizedString("Audio", comment: "Media preview status"))
            }
            if let type = UTType(filenameExtension: url.pathExtension.lowercased())?.localizedDescription { parts.append(type) }
            if let bytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
            self.statusLabel.stringValue = parts.joined(separator: " · ")
        }
    }

    private func loadPDF(_ url: URL) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        plainScroll.isHidden = true
        richScroll.isHidden = true
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        guard let document = PDFDocument(url: url) else {
            showMessage(NSLocalizedString("This PDF can't be shown.", comment: "PDF preview message"), bytes: bytes)
            return
        }
        if document.isLocked {
            showMessage(NSLocalizedString("This PDF is protected with a password.", comment: "PDF preview message"), bytes: bytes)
            return
        }
        pdfView.document = document
        pdfView.isHidden = false
        var parts = [String(format: NSLocalizedString("%d pages", comment: "PDF preview status"), document.pageCount)]
        if let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, !title.isEmpty {
            parts.insert(title, at: 0)
        }
        if let bytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        statusLabel.stringValue = parts.joined(separator: " · ")
    }

    private struct LoadedModel: @unchecked Sendable {
        let scene: SCNScene
        let info: ModelInfo
    }

    private func loadModel(_ url: URL) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        showMessage(NSLocalizedString("Loading 3D model…", comment: "3D preview message"), bytes: nil, loading: true)
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        let isSTL = url.pathExtension.lowercased() == "stl"
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> LoadedModel? in
                let asset = MDLAsset(url: url)
                guard asset.count > 0 else { return nil }
                return LoadedModel(scene: Self.makeScene(asset, zUp: isSTL), info: ModelPreview.info(of: asset))
            }.value
            guard let self, self.url == url, self.comparison == nil else { return }
            guard let loaded else {
                self.showMessage(NSLocalizedString("This 3D model can't be shown.", comment: "3D preview message"), bytes: bytes)
                return
            }
            self.showModel(loaded, bytes: bytes, url: url)
        }
    }

    /// Builds the scene: the model in a soft gray, turned upright (STL is
    /// usually Z-up, SceneKit Y-up), with a camera that frames it.
    nonisolated private static func makeScene(_ asset: MDLAsset, zUp: Bool) -> SCNScene {
        let source = SCNScene(mdlAsset: asset)
        let scene = SCNScene()
        let model = SCNNode()
        source.rootNode.childNodes.forEach { model.addChildNode($0) }
        if zUp { model.eulerAngles.x = -.pi / 2 }
        model.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for material in geometry.materials where material.diffuse.contents == nil
                || (material.diffuse.contents as? NSColor) == .white {
                material.diffuse.contents = NSColor(calibratedWhite: 0.78, alpha: 1)
                material.lightingModel = .blinn
            }
            if geometry.materials.isEmpty {
                let material = SCNMaterial()
                material.diffuse.contents = NSColor(calibratedWhite: 0.78, alpha: 1)
                material.lightingModel = .blinn
                geometry.materials = [material]
            }
        }
        scene.rootNode.addChildNode(model)

        // Turn the model around its own middle and put that middle at the
        // origin, so the camera can simply look at (0, 0, 0).
        let (low, high) = model.boundingBox
        let middle = SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, (low.z + high.z) / 2)
        model.pivot = SCNMatrix4MakeTranslation(middle.x, middle.y, middle.z)
        model.position = SCNVector3(0, 0, 0)
        let dx = high.x - low.x, dy = high.y - low.y, dz = high.z - low.z
        let radius = Float((dx * dx + dy * dy + dz * dz).squareRoot() / 2)
        let worldCenter = SCNVector3(0, 0, 0)
        let camera = SCNCamera()
        camera.zNear = Double(max(radius, 0.001)) * 0.01
        camera.zFar = Double(max(radius, 0.001)) * 100
        let cameraNode = SCNNode()
        cameraNode.camera = camera
        let distance = CGFloat(max(radius, 0.001)) * 1.9
        cameraNode.position = SCNVector3(
            worldCenter.x + distance * 0.55,
            worldCenter.y + distance * 0.45,
            worldCenter.z + distance * 0.7
        )
        cameraNode.look(at: worldCenter)
        scene.rootNode.addChildNode(cameraNode)
        return scene
    }

    private func showModel(_ loaded: LoadedModel, bytes: Int?, url: URL) {
        plainScroll.isHidden = true
        richScroll.isHidden = true
        modelView.scene = loaded.scene
        modelView.pointOfView = loaded.scene.rootNode.childNodes.last { $0.camera != nil }
        modelView.isHidden = false
        let size = loaded.info.size
        let number = NumberFormatter()
        number.numberStyle = .decimal
        number.maximumFractionDigits = 1
        number.minimumFractionDigits = 0
        func format(_ value: Float) -> String { number.string(from: NSNumber(value: value)) ?? "\(value)" }
        var parts: [String] = []
        let dimensions = "\(format(size.x)) × \(format(size.y)) × \(format(size.z))"
        parts.append(url.pathExtension.lowercased() == "stl" ? dimensions + " mm" : dimensions)
        if loaded.info.triangles > 0 {
            parts.append(String(format: NSLocalizedString("%@ triangles", comment: "3D preview status"), number.string(from: NSNumber(value: loaded.info.triangles)) ?? "\(loaded.info.triangles)"))
        }
        if let bytes { parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        statusLabel.stringValue = parts.joined(separator: " · ")
    }

    private func loadArchive(_ url: URL) {
        loadedFile = nil
        modeControl.isHidden = true
        wrapButton.isHidden = true
        showMessage(NSLocalizedString("Reading archive…", comment: "Archive preview message"), bytes: nil, loading: true)
        Task { [weak self] in
            let outcome: Result<[ArchiveEntry], Error>
            do {
                outcome = .success(try await ArchiveReader(url: url).entries())
            } catch {
                outcome = .failure(error)
            }
            guard let self, self.url == url, self.comparison == nil else { return }
            switch outcome {
            case .success(let entries):
                self.showArchive(entries, url: url)
            case .failure(let error):
                self.showMessage(error.localizedDescription, bytes: nil)
            }
        }
    }

    private func showArchive(_ entries: [ArchiveEntry], url: URL) {
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        // Archives often hold one long path of single folders; start the
        // tree below the folders every entry shares.
        let common = Self.commonFolderDepth(entries)
        let text = NSMutableAttributedString()
        let dates = DateFormatter()
        dates.dateStyle = .short
        dates.timeStyle = .short

        let files = entries.filter { !$0.isDirectory }
        let folders = entries.count - files.count
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        for entry in entries {
            let depth = entry.path.split(separator: "/").count - 1 - common
            if entry.isDirectory, depth < 0 { continue }
            let name = (entry.path as NSString).lastPathComponent
            let indent = String(repeating: "    ", count: max(depth, 0))
            let size = entry.isDirectory ? "" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
            let date = entry.modified.map { "  " + dates.string(from: $0) } ?? ""
            let padded = String(repeating: " ", count: max(0, 10 - size.count)) + size
            let line = NSMutableAttributedString(string: padded + "  ", attributes: [.font: mono, .foregroundColor: NSColor.secondaryLabelColor])
            line.append(NSAttributedString(
                string: indent + (entry.isDirectory ? "▸ " + name + "/" : name),
                attributes: [.font: entry.isDirectory ? bold : mono, .foregroundColor: entry.isDirectory ? NSColor.labelColor : NSColor.textColor]
            ))
            line.append(NSAttributedString(string: date + "\n", attributes: [.font: mono, .foregroundColor: NSColor.tertiaryLabelColor]))
            text.append(line)
        }
        if entries.isEmpty {
            text.append(NSAttributedString(string: NSLocalizedString("The archive is empty.", comment: "Archive preview message"), attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))

        plainScroll.isHidden = true
        richScroll.isHidden = false
        set(richText, text)
        let compressed = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        statusLabel.stringValue = String(
            format: NSLocalizedString("Archive · %1$ld files · %2$ld folders · %3$@ unpacked · %4$@ packed", comment: "Archive preview status"),
            files.count, folders,
            ByteCountFormatter.string(fromByteCount: total, countStyle: .file),
            ByteCountFormatter.string(fromByteCount: compressed, countStyle: .file)
        )
    }

    /// How many leading folders every entry of the archive shares.
    private static func commonFolderDepth(_ entries: [ArchiveEntry]) -> Int {
        let files = entries.filter { !$0.isDirectory }.map { $0.path.split(separator: "/").dropLast() }
        guard var prefix = files.first.map(Array.init) else { return 0 }
        for parts in files.dropFirst() {
            let shared = zip(prefix, parts).prefix { $0 == $1 }.count
            prefix = Array(prefix.prefix(shared))
        }
        // Keep the last shared folder visible as the top of the tree.
        return max(0, prefix.count - 1)
    }

    /// A loading message keeps `showsContent`: the file follows.
    private func showMessage(_ message: String, bytes: Int?, loading: Bool = false) {
        if !loading { showsContent = false }
        hideImage()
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
    @objc private func editPressed(_ sender: Any?) {
        guard let url else { return }
        let editorPath = EditorStore.shared.resolvedApplicationPath
        guard FileManager.default.fileExists(atPath: editorPath) else {
            NSSound.beep()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: editorPath), configuration: configuration)
    }

    private func fill() {
        guard let document = loadedFile else { return }
        plainScroll.isHidden = false
        richScroll.isHidden = false
        set(plainText, NSAttributedString(string: document.text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.textColor
        ]))
        switch formatted {
        case .markdown?: set(richText, MarkdownRenderer.render(document.text))
        case .structured(let text)?: set(richText, text)
        case .table(let table)?:
            set(richText, NSAttributedString())
            tableSource.show(table, in: tableView)
        case nil: set(richText, NSAttributedString())
        }
        lineNumbers.needsDisplay = true; needsLayout = true
        updateVisibility()
        applySyntaxColors()
    }

    /// In the pane preview the header takes no room while none of its
    /// controls is shown, as for a picture.
    private func collapseEmptyHeader() {
        guard isCompact, let header else { return }
        let empty = !header.arrangedSubviews.contains { $0 is NSControl && !$0.isHidden }
        guard empty != header.isHidden else { return }
        // Constraints changed inside a layout pass would wait for the next
        // one, so apply them right after this pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, let header = self.header else { return }
            header.isHidden = empty
            self.headerMinHeight?.isActive = !empty
            self.headerCollapsed?.isActive = empty
            self.headerTop?.constant = empty ? -4 : 4
            self.needsLayout = true
        }
    }

    /// Title and status line start where the text starts: after the line
    /// numbers when they are shown.
    public override func layout() {
        super.layout()
        collapseEmptyHeader()
        var leading = baseInset
        if !plainScroll.isHidden, plainScroll.rulersVisible {
            leading = max(leading, lineNumbers.ruleThickness + plainText.textContainerInset.width
                + (plainText.textContainer?.lineFragmentPadding ?? 0)
                + (arrowStrip.isHidden || stripAtLeading?.isActive != true ? 0 : ComparisonArrowStrip.width))
        }
        guard headerLeading?.constant != leading || statusLeading?.constant != leading else { return }
        // Constraints changed inside a layout pass would wait for the next
        // one, so apply them right after this pass.
        DispatchQueue.main.async { [weak self] in
            self?.headerLeading?.constant = leading
            self?.statusLeading?.constant = leading
        }
    }

    private func updateVisibility() {
        needsLayout = true
        let plain = mode == .text
        let isTable: Bool
        if case .table? = formatted { isTable = true } else { isTable = false }
        plainScroll.isHidden = !plain
        richScroll.isHidden = plain || isTable
        tableScroll.isHidden = plain || !isTable
        if languagePopup.numberOfItems > 0, loadedFile != nil, !isTable, !(loadedFile?.isMarkdown ?? false) {
            languagePopup.isHidden = !plain
        }
        wrapButton.isHidden = !plain
        if plain { lineNumbers.needsDisplay = true }
    }

    private func set(_ textView: NSTextView, _ text: NSAttributedString) {
        textView.textStorage?.setAttributedString(text)
        guard let scroll = textView.enclosingScrollView else { return }
        // Scroll to the start of the text. The clip view runs underneath the
        // line numbers, so its own origin (0, 0) would hide the first
        // characters of every line behind them.
        let clip = scroll.contentView
        let insets = clip.contentInsets
        clip.scroll(to: NSPoint(x: -insets.left, y: -insets.top))
        scroll.reflectScrolledClipView(clip)
    }

    private func applyWrap() {
        // Compared lines must stay one row each to line up with the other side.
        let wrap = wrapButton.state == .on && comparison == nil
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
        lineNumbers.needsDisplay = true; needsLayout = true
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
        if let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            // Reload scans the folder again.
            Self.treemapCache[url] = nil
            if let root = treemap.root?.url { Self.treemapCache[root] = nil }
            treemap.clear()
            load()
            startTreemap()
            return
        }
        if comparison != nil {
            onReloadComparison?()
        } else {
            reload()
        }
    }

    /// Asks the owner to compare the two files again (Reload while comparing).
    public var onReloadComparison: (() -> Void)?

    @objc private func backPressed(_ sender: Any?) {
        onExitComparison?()
    }

    @objc private func savePressed(_ sender: Any?) {
        onSaveComparison?()
    }

    /// The comparison's text has the keyboard, so ⌘S and ⌘Z belong to it.
    public var comparisonHasFocus: Bool {
        comparison != nil && window?.firstResponder === plainText
    }

    // MARK: - Comparison

    /// Shows one side of a comparison: this side's lines aligned with the
    /// other file, gaps where a line exists only there, and the changes
    /// tinted red (left, old) or green (right, new).
    /// With `keepScroll` the view stays where it is (after a block was
    /// copied); otherwise it starts at the top.
    public func showComparison(_ side: ComparisonSide, keepScroll: Bool = false) {
        let clip = plainScroll.contentView
        let keptOrigin = clip.bounds.origin
        comparison = side
        reloadButton.isHidden = false
        hideImage()
        let url = side.isLeft ? side.leftURL : side.rightURL
        let other = side.isLeft ? side.rightURL : side.leftURL
        self.url = url
        pathLabel.stringValue = (side.isModified ? "● " : "") + url.lastPathComponent + (side.isLeft ? "  →  " : "  ←  ") + other.lastPathComponent
        pathLabel.toolTip = url.path

        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let text = NSMutableAttributedString()
        var numbers: [Int?] = []
        var tints: [NSColor?] = []
        /// Where each row starts in the text, for the arrows.
        var rowOffsets: [Int] = []
        let red = NSColor.systemRed
        let green = NSColor.systemGreen
        for (index, row) in side.rows.enumerated() {
            let line = side.isLeft ? row.leftText : row.rightText
            let otherLine = side.isLeft ? row.rightText : row.leftText
            let raw = line ?? ""
            let visible = raw.replacingOccurrences(of: "\t", with: "    ")
            let attributed = NSMutableAttributedString(string: visible, attributes: [.font: font, .foregroundColor: NSColor.textColor])
            if row.kind == .changed, let otherLine {
                let spans = side.isLeft
                    ? FileComparison.changedSpans(old: raw, new: otherLine).old
                    : FileComparison.changedSpans(old: otherLine, new: raw).new
                if !spans.isEmpty {
                    let characters = Array(raw)
                    let start = characters[..<spans.lowerBound].reduce(0) { $0 + ($1 == "\t" ? 4 : $1.utf16.count) }
                    let length = characters[spans].reduce(0) { $0 + ($1 == "\t" ? 4 : $1.utf16.count) }
                    attributed.addAttribute(.backgroundColor, value: (side.isLeft ? red : green).withAlphaComponent(0.45), range: NSRange(location: start, length: length))
                }
            }
            rowOffsets.append(text.length)
            text.append(attributed)
            if index < side.rows.count - 1 {
                text.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            }
            numbers.append(side.isLeft ? row.leftNumber : row.rightNumber)
            switch row.kind {
            case .same: tints.append(nil)
            case .changed: tints.append((side.isLeft ? red : green).withAlphaComponent(0.14))
            case .removed: tints.append(side.isLeft ? red.withAlphaComponent(0.14) : NSColor.separatorColor.withAlphaComponent(0.25))
            case .added: tints.append(side.isLeft ? NSColor.separatorColor.withAlphaComponent(0.25) : green.withAlphaComponent(0.14))
            }
        }

        modeControl.isHidden = true
        wrapButton.isHidden = true
        backButton.isHidden = false
        saveButton.isHidden = !side.isModified
        richScroll.isHidden = true
        plainScroll.isHidden = false
        applyWrap()
        plainText.lineTints = tints
        let hunkOfRow = Dictionary(uniqueKeysWithValues: side.hunkRows.enumerated().map { ($1, $0) })
        arrowStrip.arrows = rowOffsets.enumerated().compactMap { row, offset in
            hunkOfRow[row].map { ComparisonArrowStrip.Arrow(offset: offset, hunk: $0) }
        }
        arrowStrip.pointsRight = side.isLeft
        arrowStrip.isEnabled = side.blockedReason == nil
        showArrowStrip(atLeading: !side.isLeft)
        arrowStrip.toolTip = side.hunkRows.isEmpty ? nil : side.blockedReason ?? (side.isLeft
            ? NSLocalizedString("Click an arrow to copy that block to the right file", comment: "Compare preview tooltip")
            : NSLocalizedString("Click an arrow to copy that block to the left file", comment: "Compare preview tooltip"))
        lineNumbers.customNumbers = numbers
        // Redrawn after a copied block: neither side follows the jump to the
        // top that setting the text makes.
        if keepScroll { isSyncingScroll = true }
        set(plainText, text)
        if keepScroll {
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: keptOrigin, size: clip.bounds.size)).origin)
            plainScroll.reflectScrolledClipView(clip)
            isSyncingScroll = false
        }
        lineNumbers.needsDisplay = true; needsLayout = true
        plainText.needsDisplay = true

        let summary = side.summary
        statusLabel.stringValue = (side.isModified ? NSLocalizedString("Edited · ", comment: "Compare preview status prefix for a file with unsaved copied blocks") : "")
            + (summary.isIdentical
                ? NSLocalizedString("The files are identical.", comment: "Compare preview status")
                : String(
                    format: NSLocalizedString("%1$d changed · %2$d only left · %3$d only right", comment: "Compare preview status: changed, removed, added line counts"),
                    summary.changed, summary.removed, summary.added
                ))
    }

    /// Puts the arrows at the edge next to the other file (the right edge
    /// of the left side, the left edge of the right side); nil hides them.
    private func showArrowStrip(atLeading leading: Bool?) {
        stripAtLeading?.isActive = leading == true
        stripAtTrailing?.isActive = leading == false
        plainLeading?.constant = leading == true ? ComparisonArrowStrip.width : 0
        plainTrailing?.constant = leading == false ? -ComparisonArrowStrip.width : 0
        arrowStrip.isHidden = leading == nil
        needsLayout = true
    }

    #if DEBUG
    /// Test runs: the Save button is on screen (in the window, not hidden).
    public var testSaveButtonShown: Bool {
        saveButton.window != nil && !saveButton.isHiddenOrHasHiddenAncestor
    }

    /// Test runs: a click on block `hunk`'s arrow.
    public func testPressArrow(_ hunk: Int) {
        arrowStrip.pressArrow(hunk)
    }
    #endif

    /// Follows the other side's scroll position.
    public func syncComparisonScroll(to offset: NSPoint) {
        guard comparison != nil else { return }
        isSyncingScroll = true
        let clip = plainScroll.contentView
        var bounds = clip.bounds
        bounds.origin = NSPoint(x: offset.x - clip.contentInsets.left, y: offset.y)
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        plainScroll.reflectScrolledClipView(clip)
        isSyncingScroll = false
    }

    private func endComparisonDisplay() {
        comparison = nil
        backButton.isHidden = true
        saveButton.isHidden = true
        plainText.lineTints = []
        arrowStrip.arrows = []
        arrowStrip.toolTip = nil
        showArrowStrip(atLeading: nil)
        lineNumbers.customNumbers = nil
        applyWrap()
    }
}
