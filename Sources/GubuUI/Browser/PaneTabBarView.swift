import AppKit

extension NSPasteboard.PasteboardType {
    /// A tab being dragged between the two sides: "<tab bar id>|<index>".
    static let gubuTab = NSPasteboard.PasteboardType("dev.gubu.tab")
}

/// One tab in a pane's tab bar: a flat, full-height segment with a title and a
/// close button. Tabs are rectangular and share the strip's width evenly.
final class TabItemView: NSView, NSDraggingSource {
    let index: Int
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    /// The right-click menu for this tab.
    var onMenu: ((Int) -> NSMenu?)?
    /// Identifies the tab bar the tab belongs to, for drags to the other side.
    var barIdentifier = ""
    private var mouseDownPoint: NSPoint?

    private let titleLabel = NSTextField(labelWithString: "")
    /// The Safety Net mark before the title.
    private let markView = NSImageView()
    private var titleLeading: NSLayoutConstraint?

    private let highlight = NSView()
    /// The selected tab's mark in a bar of underlined tabs: a line under
    /// the title in place of a filled tab.
    private let underline = NSView()
    private let isUnderlined: Bool
    private let closeButton = NSButton()
    private let separator = NSView()

    init(index: Int, title: String, showsCloseButton: Bool, showsSeparator: Bool, underlined: Bool = false) {
        self.index = index
        isUnderlined = underlined
        super.init(frame: .zero)
        wantsLayer = true

        titleLabel.stringValue = title
        toolTip = title
        titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        titleLabel.lineBreakMode = .byTruncatingTail
        // Long names truncate: with tabs of equal width, a long title would
        // otherwise make every tab, the pane and the window wider.
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        // Rounded fill for the selected tab, inset so neighbours stay apart.
        highlight.wantsLayer = true
        highlight.layer?.cornerRadius = 6
        highlight.translatesAutoresizingMaskIntoConstraints = false
        addSubview(highlight)
        addSubview(titleLabel)

        markView.image = NSImage(systemSymbolName: "lifepreserver", accessibilityDescription: NSLocalizedString("Safety Net on", comment: "Accessibility label of the Safety Net mark on a tab"))
        markView.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        markView.contentTintColor = .systemGreen
        markView.isHidden = true
        markView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(markView)

        underline.wantsLayer = true
        underline.layer?.cornerRadius = 1
        underline.isHidden = true
        underline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(underline)

        closeButton.isBordered = false
        closeButton.bezelStyle = .inline
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: NSLocalizedString("Close Tab", comment: "Accessibility label of a tab's close button"))
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = NSLocalizedString("Close this tab", comment: "Tooltip of a tab's close button")
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.isHidden = !showsCloseButton
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.cgColor
        separator.isHidden = !showsSeparator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        let closeWidth: CGFloat = showsCloseButton ? 14 : 0
        let leading = titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        titleLeading = leading
        NSLayoutConstraint.activate([
            leading,
            markView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            markView.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -2),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: closeWidth),
            closeButton.heightAnchor.constraint(equalToConstant: 12),

            highlight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            highlight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            highlight.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            highlight.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),

            underline.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            underline.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            underline.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            underline.heightAnchor.constraint(equalToConstant: 2),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            separator.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        onSelect?(index)
    }

    /// Dragging a tab a few points starts moving it, e.g. to the other side.
    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 4 else { return }
        mouseDownPoint = nil

        let item = NSPasteboardItem()
        item.setString("\(barIdentifier)|\(index)", forType: .gubuTab)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        draggingItem.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onMenu?(index)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy] : []
    }

    /// The title label would otherwise swallow clicks, so the whole tab
    /// selects. The close button and the controls put into the tab keep
    /// their own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === closeButton { return closeButton }
        if let accessory, hit !== accessory, hit.isDescendant(of: accessory) { return hit }
        return self
    }

    private weak var accessory: NSView?

    private var isSelectedTab = false

    /// True while this tab's side is the active pane.
    var paneIsActive = false {
        didSet { if paneIsActive != oldValue { setSelected(isSelectedTab) } }
    }

    func refreshAccent() { setSelected(isSelectedTab) }

    /// Outline while files are dragged over this tab.
    func setDropTarget(_ on: Bool) {
        highlight.layer?.borderWidth = on ? 2 : 0
        highlight.layer?.borderColor = NSColor.gubuAccent.cgColor
    }

    /// Puts small buttons right after the title, inside the tab.
    func setAccessory(_ accessory: NSView) {
        guard accessory.superview !== self else { return }
        self.accessory = accessory
        accessory.removeFromSuperview()
        accessory.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accessory)
        // The tab is as wide as its title and controls need. Both give way
        // before the window would be made wider for them, the controls
        // first: what does not fit is cut off at the tab's end.
        layer?.masksToBounds = true
        accessory.setContentCompressionResistancePriority(.init(490), for: .horizontal)
        (accessory as? NSStackView)?.setClippingResistancePriority(.init(490), for: .horizontal)
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.init(499), for: .horizontal)
        let narrow = widthAnchor.constraint(equalToConstant: 0)
        narrow.priority = .init(240)
        accessoryConstraints = [
            narrow,
            accessory.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            accessory.centerYAnchor.constraint(equalTo: centerYAnchor),
            accessory.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -2)
        ]
        NSLayoutConstraint.activate(accessoryConstraints)
    }

    private var accessoryConstraints: [NSLayoutConstraint] = []

    /// Takes the buttons out again: the tab is an ordinary one.
    func removeAccessory(_ accessory: NSView) {
        guard accessory.superview === self else { return }
        NSLayoutConstraint.deactivate(accessoryConstraints)
        accessoryConstraints = []
        accessory.removeFromSuperview()
        titleLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }

    /// The selected tab of the active pane gets the accent tint; the selected
    /// tab of the other side only a faint gray, so the two sides differ.
    func setSelected(_ selected: Bool) {
        isSelectedTab = selected
        underline.isHidden = !(isUnderlined && selected)
        underline.layer?.backgroundColor = NSColor.gubuAccent.withAlphaComponent(paneIsActive ? 1 : 0.35).cgColor
        if isUnderlined {
            // The line marks the tab; a theme's tab fill stays as it is.
            highlight.layer?.backgroundColor = (GubuAccent.tab ?? .clear).cgColor
        } else if let fill = GubuAccent.tab {
            // A theme fill for the tabs: the selected one blends in the
            // accent, strongly on the active side and lightly on the other.
            let color = !selected ? fill
                : (fill.blended(withFraction: paneIsActive ? 0.30 : 0.12, of: .gubuAccent) ?? fill)
            highlight.layer?.backgroundColor = color.cgColor
        } else {
            highlight.layer?.backgroundColor = !selected
                ? NSColor.clear.cgColor
                : paneIsActive
                    ? NSColor.gubuAccent.withAlphaComponent(0.20).cgColor
                    : NSColor.gubuAccent.withAlphaComponent(0.08).cgColor
        }
        titleLabel.textColor = selected ? .labelColor : .secondaryLabelColor
        titleLabel.font = .systemFont(
            ofSize: NSFont.smallSystemFontSize,
            weight: selected ? .medium : .regular
        )
    }

    @objc private func closeTapped() {
        onClose?(index)
    }

    /// Changes the title in place, so a tab being dragged keeps its view.
    func setTitle(_ title: String, hint: String) {
        titleLabel.stringValue = title
        toolTip = title + "\n" + hint
        if isMarked { toolTip = (toolTip ?? "") + "\n" + Self.markHint }
    }

    private static let markHint = NSLocalizedString("Safety Net is on: each command typed into a Gubu terminal can be undone with ⌘Z.", comment: "Tooltip line of a tab protected by Safety Net")

    private var isMarked = false

    /// Shows the Safety Net mark before the title.
    func setMarked(_ marked: Bool) {
        guard marked != isMarked else { return }
        isMarked = marked
        markView.isHidden = !marked
        titleLeading?.constant = marked ? 24 : 10
        let lines = (toolTip ?? "").components(separatedBy: "\n").filter { $0 != Self.markHint }
        toolTip = (lines + (marked ? [Self.markHint] : [])).joined(separator: "\n")
    }
}

/// Horizontal tab strip shown at the top of each pane.
///
/// Tabs are rectangular and divide the strip evenly, so one tab fills it
/// completely. A short orange accent bar along the bottom edge marks the active pane.
public final class PaneTabBarView: NSView {
    public var onSelect: ((Int) -> Void)?
    public var onClose: ((Int) -> Void)?
    /// Builds the right-click menu of the tab at an index.
    public var onTabMenu: ((Int) -> NSMenu?)?
    public var onNew: (() -> Void)?
    /// A tab from the other side was dropped here: (its bar id, its index,
    /// where to insert it).
    /// A tab from the other side was dropped here: (its bar id, its index,
    /// where to insert it, copy instead of move).
    public var onDropTabCopying: ((String, Int, Int, Bool) -> Void)?
    public var onDropTab: ((String, Int, Int) -> Void)?
    /// One of this bar's tabs was dragged to a new place: (from, to), where
    /// `to` counts positions before the move.
    public var onMoveTab: ((Int, Int) -> Void)?
    private let insertionLine = NSView()
    private var insertionX: NSLayoutConstraint?
    /// Stable id of this tab bar, carried by dragged tabs.
    public let barIdentifier = UUID().uuidString
    private let dropHighlight = NSView()

    private let stack = NSStackView()
    private let newButton = NSButton()

    /// Where the + draws its symbol, in window coordinates.
    public var newButtonSymbolRectInWindow: NSRect? {
        guard newButton.window != nil, !isHidden, let cell = newButton.cell else { return nil }
        return newButton.convert(cell.imageRect(forBounds: newButton.bounds), to: nil)
    }
    private let accentBar = NSView()
    private var isActive = false
    /// Every tab has a close button, also a single one (the bottom area's
    /// tabs: closing the last one closes the area).
    public var alwaysShowsCloseButtons = false
    /// The quiet look of the bottom area's tabs: a lower bar, and a line in
    /// the accent color under the selected tab's title in place of a
    /// filled tab. The line is faint on the side that is not active, so the
    /// bar needs no accent bar of its own.
    public var usesUnderlinedTabs = false {
        didSet {
            guard usesUnderlinedTabs != oldValue else { return }
            barHeight.constant = usesUnderlinedTabs ? Self.underlinedHeight : Self.filledHeight
            accentBar.isHidden = usesUnderlinedTabs || !isActive
        }
    }
    public static let filledHeight: CGFloat = 30
    public static let underlinedHeight: CGFloat = 24
    private lazy var barHeight = heightAnchor.constraint(equalToConstant: Self.filledHeight)
    /// The first tab is fixed: no close button (the bottom area's Preview).
    public var firstTabIsPinned = false
    /// Files dropped on tabs or the + are handled (the folder tab bars).
    public var acceptsFileDrops = true
    /// The tab tooltip's second line.
    public var tabHint = NSLocalizedString("Drag to the other side to move this tab there", comment: "Tab tooltip")
    /// The + button's tooltip.
    public func setNewButtonToolTip(_ tip: String) { newButton.toolTip = tip }

    /// The + adds a terminal (the bottom area): one symbol, a small + right
    /// against the terminal icon.
    public func showNewButtonAsAddTerminal() {
        let label = NSLocalizedString("Add Terminal", comment: "Bottom area + button")
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let plusConfig = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
        guard let terminal = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)?.withSymbolConfiguration(config),
              let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(plusConfig) else { return }
        // The symbols carry their own side margins; overlap them a little.
        let gap: CGFloat = -2
        let size = NSSize(width: plus.size.width + gap + terminal.size.width,
                          height: max(plus.size.height, terminal.size.height))
        let combined = NSImage(size: size, flipped: false) { _ in
            plus.draw(in: NSRect(x: 0, y: (size.height - plus.size.height) / 2,
                                 width: plus.size.width, height: plus.size.height))
            terminal.draw(in: NSRect(x: plus.size.width + gap, y: (size.height - terminal.size.height) / 2,
                                     width: terminal.size.width, height: terminal.size.height))
            return true
        }
        // A template, so it takes the button's tint like the other symbols.
        combined.isTemplate = true
        combined.accessibilityDescription = label
        newButton.image = combined
        newButton.title = ""
        newButton.imagePosition = .imageOnly
        newButton.setAccessibilityLabel(label)
        newButtonWidth.constant = 30
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        stack.orientation = .horizontal
        stack.spacing = 0
        stack.distribution = .fillEqually
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        newButton.isBordered = false
        newButton.bezelStyle = .inline
        newButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: NSLocalizedString("New Tab", comment: "Accessibility label of the new tab button"))
        newButton.imagePosition = .imageOnly
        newButton.contentTintColor = .secondaryLabelColor
        newButton.toolTip = NSLocalizedString("Open a new tab", comment: "Tooltip of the new tab button")
        newButton.target = self
        newButton.action = #selector(newTapped)
        newButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(newButton)

        dropHighlight.wantsLayer = true
        dropHighlight.layer?.backgroundColor = NSColor.gubuAccent.withAlphaComponent(0.18).cgColor
        dropHighlight.layer?.cornerRadius = 6
        dropHighlight.isHidden = true
        dropHighlight.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dropHighlight)
        registerForDraggedTypes([.gubuTab, .fileURL])

        insertionLine.wantsLayer = true
        insertionLine.layer?.backgroundColor = NSColor.gubuAccent.cgColor
        insertionLine.layer?.cornerRadius = 1
        insertionLine.isHidden = true
        insertionLine.translatesAutoresizingMaskIntoConstraints = false
        addSubview(insertionLine)
        let lineX = insertionLine.centerXAnchor.constraint(equalTo: stack.leadingAnchor)
        insertionX = lineX
        NSLayoutConstraint.activate([
            lineX,
            insertionLine.widthAnchor.constraint(equalToConstant: 3),
            insertionLine.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            insertionLine.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])

        accentBar.wantsLayer = true
        accentBar.layer?.backgroundColor = NSColor.gubuAccent.cgColor
        accentBar.isHidden = true
        accentBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accentBar)

        NSLayoutConstraint.activate([
            barHeight,

            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.trailingAnchor.constraint(equalTo: newButton.leadingAnchor),
            stack.bottomAnchor.constraint(equalTo: accentBar.topAnchor),

            newButtonTrailing,
            newButton.centerYAnchor.constraint(equalTo: stack.centerYAnchor),
            newButtonWidth,
            newButton.heightAnchor.constraint(equalToConstant: 22),

            dropHighlight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            dropHighlight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            dropHighlight.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            dropHighlight.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            accentBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            accentBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            accentBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            accentBar.heightAnchor.constraint(equalToConstant: 2)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Buttons shown inside the first tab, after its title: the bottom
    /// area's Preview tab carries the preview's own buttons there.
    /// That tab is as wide as it needs to be, not one share among equals;
    /// the other tabs share the rest.
    public var firstTabAccessory: NSView? {
        didSet {
            guard firstTabAccessory !== oldValue else { return }
            if let oldValue { (stack.arrangedSubviews.first as? TabItemView)?.removeAccessory(oldValue) }
            stack.distribution = firstTabAccessory == nil ? .fillEqually : .fill
            attachFirstTabAccessory()
        }
    }

    private var equalTabWidths: [NSLayoutConstraint] = []

    private func attachFirstTabAccessory() {
        NSLayoutConstraint.deactivate(equalTabWidths)
        equalTabWidths = []
        let tabs = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        guard let firstTabAccessory, let first = tabs.first else { return }
        first.setAccessory(firstTabAccessory)
        let others = tabs.dropFirst()
        if let reference = others.first {
            equalTabWidths = others.dropFirst().map { $0.widthAnchor.constraint(equalTo: reference.widthAnchor) }
            // The other tabs take all the room the first one does not need.
            let wide = reference.widthAnchor.constraint(equalToConstant: 10_000)
            wide.priority = .init(245)
            // ... and keep room for a close button and the start of a name.
            let readable = reference.widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
            readable.priority = .init(497)
            equalTabWidths += [wide, readable]
            NSLayoutConstraint.activate(equalTabWidths)
        }
    }

    public func update(titles: [String], activeIndex: Int, marked: Set<Int> = []) {
        defer {
            attachFirstTabAccessory()
            for (index, tab) in stack.arrangedSubviews.compactMap({ $0 as? TabItemView }).enumerated() {
                tab.setMarked(marked.contains(index))
            }
        }
        let hint = tabHint
        // Same number of tabs: update them in place. Rebuilding would take
        // the mouse away from a tab that is clicked and then dragged.
        let existing = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        if existing.count == titles.count, existing.count == stack.arrangedSubviews.count {
            for (index, tab) in existing.enumerated() {
                tab.setTitle(titles[index], hint: hint)
                tab.paneIsActive = isActive
                tab.setSelected(index == activeIndex)
            }
            return
        }
        stack.arrangedSubviews.forEach { view in
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let showsClose = titles.count > 1 || alwaysShowsCloseButtons
        for (index, title) in titles.enumerated() {
            let tab = TabItemView(
                index: index,
                title: title,
                showsCloseButton: showsClose && !(firstTabIsPinned && index == 0),
                showsSeparator: index > 0,
                underlined: usesUnderlinedTabs
            )
            tab.barIdentifier = barIdentifier
            tab.toolTip = title + "\n" + tabHint
            tab.onSelect = { [weak self] index in self?.onSelect?(index) }
            tab.onClose = { [weak self] index in self?.onClose?(index) }
            tab.onMenu = { [weak self] index in self?.onTabMenu?(index) }
            tab.paneIsActive = isActive
            tab.setSelected(index == activeIndex)
            stack.addArrangedSubview(tab)
        }
    }

    /// Repaints everything that uses the accent, after a theme change.
    public func refreshAccent() {
        dropHighlight.layer?.backgroundColor = NSColor.gubuAccent.withAlphaComponent(0.18).cgColor
        insertionLine.layer?.backgroundColor = NSColor.gubuAccent.cgColor
        accentBar.layer?.backgroundColor = NSColor.gubuAccent.cgColor
        let tabs = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        for tab in tabs { tab.refreshAccent() }
    }

    /// Shows or hides the accent bar that marks the active pane.
    public func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        for tab in stack.arrangedSubviews.compactMap({ $0 as? TabItemView }) {
            tab.paneIsActive = active
        }
        accentBar.isHidden = usesUnderlinedTabs || !active
    }

    @objc private func newTapped() {
        onNew?()
    }

    // MARK: - Dropping tabs from the other side

    private func draggedTab(_ info: NSDraggingInfo) -> (String, Int)? {
        guard let text = info.draggingPasteboard.string(forType: .gubuTab) else { return nil }
        let parts = text.split(separator: "|")
        guard parts.count == 2, let index = Int(parts[1]) else { return nil }
        return (String(parts[0]), index)
    }

    /// The gap between tabs nearest to the mouse: 0 before the first tab,
    /// `count` after the last.
    private func insertionIndex(_ info: NSDraggingInfo) -> Int {
        let count = stack.arrangedSubviews.count
        guard count > 0, stack.bounds.width > 0 else { return 0 }
        let x = stack.convert(info.draggingLocation, from: nil).x
        let width = stack.bounds.width / CGFloat(count)
        // A tab of this bar takes the place of the tab under the mouse, as
        // in Safari: over a tab to its right it goes after that tab.
        if let (bar, index) = draggedTab(info), bar == barIdentifier {
            let over = min(max(Int(x / width), 0), count - 1)
            return over > index ? over + 1 : over
        }
        return min(max(Int((x / width).rounded()), 0), count)
    }

    /// Option copies the tab (a green plus on the cursor), as in Finder.
    private var isCopying: Bool { NSEvent.modifierFlags.contains(.option) }

    /// Files dragged onto a tab: which operation the tab's folder accepts.
    public var onFileDragOperation: ((NSDraggingInfo, Int) -> NSDragOperation)?
    /// Files dropped onto a tab.
    public var onFileDrop: ((NSDraggingInfo, Int) -> Bool)?
    /// Files dropped onto the + button: each opens as a new tab (a folder
    /// itself, a file in its folder).
    public var onOpenAsTabs: (([URL]) -> Void)?
    private var overNewButton = false
    private lazy var newButtonWidth = newButton.widthAnchor.constraint(equalToConstant: 20)
    private lazy var newButtonTrailing = newButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
    private lazy var newButtonWideWidth = newButton.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.25)
    private var newButtonIsWide = false

    /// During a file drag the + grows to a quarter of the bar and says
    /// "New Tab", a target for opening the dragged folders as tabs.
    /// A drag from one of Gubu's panes is under way: the + stays wide
    /// until it ends, also when the mouse leaves the bar.
    public func setPaneDragActive(_ active: Bool) {
        paneDragActive = active
        setNewTabDropTargetShown(active)
        if !active { resetDropFeedback() }
    }
    private var paneDragActive = false

    public override func draggingEnded(_ sender: NSDraggingInfo) {
        resetDropFeedback()
    }

    /// After a drop on the bar no "exited" follows, and "ended" does not
    /// reach every view: the bar puts itself back here too.
    public override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        resetDropFeedback()
    }

    /// Takes back every mark a drag left on the bar: the marked tab and
    /// its spring-open timer, the gap line, the highlight, the hovered +,
    /// and the wide + unless a drag from a pane is still under way. A bar
    /// left marked would still read as a target for the next drag.
    private func resetDropFeedback() {
        setOverNewButton(false)
        setFileDropIndex(nil)
        dropHighlight.isHidden = true
        insertionLine.isHidden = true
        if !paneDragActive { setNewTabDropTargetShown(false) }
    }

    public func setNewTabDropTargetShown(_ shown: Bool) {
        guard shown != newButtonIsWide else { return }
        newButtonIsWide = shown
        newButton.wantsLayer = true
        newButton.layer?.cornerRadius = 6
        newButton.layer?.borderWidth = shown ? 1 : 0
        newButton.layer?.borderColor = NSColor.gubuAccent.withAlphaComponent(0.6).cgColor
        newButton.layer?.backgroundColor = shown ? NSColor.gubuAccent.withAlphaComponent(0.10).cgColor : nil
        newButton.title = shown ? NSLocalizedString("New Tab", comment: "Drop target on the tab bar while dragging files") : ""
        newButton.imagePosition = shown ? .imageLeading : .imageOnly
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.allowsImplicitAnimation = true
            newButtonWidth.isActive = !shown
            newButtonWideWidth.isActive = shown
            layoutSubtreeIfNeeded()
        }
        if !shown { setOverNewButton(false) }
    }

    /// The file URLs on the pasteboard of a drag.
    private func draggedFileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// The drag is over the + button, past the last tab.
    private func isOverNewButton(_ info: NSDraggingInfo) -> Bool {
        let point = convert(info.draggingLocation, from: nil)
        return point.x >= stack.frame.maxX
    }

    private func setOverNewButton(_ over: Bool) {
        guard over != overNewButton else { return }
        overNewButton = over
        newButton.contentTintColor = over ? .gubuAccent : .secondaryLabelColor
        if newButtonIsWide {
            newButton.layer?.backgroundColor = NSColor.gubuAccent.withAlphaComponent(over ? 0.25 : 0.10).cgColor
        }
        if over {
            insertionX?.constant = stack.bounds.width
            insertionLine.isHidden = false
        } else {
            insertionLine.isHidden = true
        }
    }
    private var fileDropIndex: Int?
    private var springTimer: Timer?

    /// The tab under the mouse.
    private func tabIndex(at info: NSDraggingInfo) -> Int? {
        let tabs = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        let point = stack.convert(info.draggingLocation, from: nil)
        return tabs.firstIndex { $0.frame.contains(point) }
    }

    private func setFileDropIndex(_ index: Int?) {
        guard index != fileDropIndex else { return }
        let tabs = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        if let old = fileDropIndex, tabs.indices.contains(old) { tabs[old].setDropTarget(false) }
        fileDropIndex = index
        springTimer?.invalidate()
        springTimer = nil
        guard let index, tabs.indices.contains(index) else { return }
        tabs[index].setDropTarget(true)
        // Resting on a tab opens it, so the files can go into a subfolder.
        springTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSelect?(index) }
        }
    }

    private func updateDropFeedback(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let (bar, index) = draggedTab(info) else {
            guard acceptsFileDrops else { return [] }
            // A drag from outside Gubu widens the + once it reaches the bar.
            if !draggedFileURLs(info).isEmpty { setNewTabDropTargetShown(true) }
            if isOverNewButton(info), !draggedFileURLs(info).isEmpty {
                setFileDropIndex(nil)
                setOverNewButton(true)
                return .link
            }
            setOverNewButton(false)
            guard let tab = tabIndex(at: info) else {
                setFileDropIndex(nil)
                return []
            }
            let operation = onFileDragOperation?(info, tab) ?? []
            setFileDropIndex(operation.isEmpty ? nil : tab)
            return operation
        }
        let target = insertionIndex(info)
        let fromHere = bar == barIdentifier
        if fromHere, isCopying {
            // Copy within the same side: a duplicate at the gap.
            let count = max(stack.arrangedSubviews.count, 1)
            insertionX?.constant = stack.bounds.width / CGFloat(count) * CGFloat(target)
            insertionLine.isHidden = false
            dropHighlight.isHidden = true
            return .copy
        }
        // Over its own place a tab stays where it is.
        if fromHere, target == index || target == index + 1 {
            insertionLine.isHidden = true
            dropHighlight.isHidden = true
            return .move
        }
        let count = max(stack.arrangedSubviews.count, 1)
        insertionX?.constant = stack.bounds.width / CGFloat(count) * CGFloat(target)
        insertionLine.isHidden = false
        dropHighlight.isHidden = fromHere
        return isCopying ? .copy : .move
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDropFeedback(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDropFeedback(sender)
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        resetDropFeedback()
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHighlight.isHidden = true
        insertionLine.isHidden = true
        guard let (bar, index) = draggedTab(sender) else {
            guard acceptsFileDrops else { return false }
            if overNewButton {
                setOverNewButton(false)
                let urls = draggedFileURLs(sender)
                guard !urls.isEmpty else { return false }
                DispatchQueue.main.async { [weak self] in self?.onOpenAsTabs?(urls) }
                return true
            }
            let tab = fileDropIndex ?? tabIndex(at: sender)
            setFileDropIndex(nil)
            guard let tab else { return false }
            return onFileDrop?(sender, tab) ?? false
        }
        let target = insertionIndex(sender)
        let copying = isCopying
        // Let the drag session finish before the tab views are rebuilt.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if bar == self.barIdentifier, !copying {
                if target != index, target != index + 1 { self.onMoveTab?(index, target) }
            } else {
                self.onDropTabCopying?(bar, index, target, copying)
            }
        }
        return true
    }
}
