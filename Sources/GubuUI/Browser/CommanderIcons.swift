import AppKit
import GubuCore

// The icon view in the commander selection. The list's marks and cursor
// count for both views (the hidden table keeps the cursor row); the tiles
// only show them, and this file finds the way between rows and tiles.

extension BrowserPaneViewController {
    /// The row of a tile: the same files in the same order, but the list
    /// has a row for every group title.
    func row(for path: IndexPath) -> Int? {
        let sections = iconSections
        guard path.section < sections.count, path.item < sections[path.section].items.count else { return nil }
        let titles = model.settings.group == .none ? 0 : path.section + 1
        return sections[..<path.section].reduce(0) { $0 + $1.items.count } + titles + path.item
    }

    func iconPath(ofRow row: Int) -> IndexPath? {
        let title = model.settings.group == .none ? 0 : 1
        var first = 0
        for (section, group) in iconSections.enumerated() {
            let item = row - first - title
            if item < 0 { return nil }
            if item < group.items.count { return IndexPath(item: item, section: section) }
            first += title + group.items.count
        }
        return nil
    }

    func iconPaths(ofRows rows: IndexSet) -> Set<IndexPath> { Set(rows.compactMap(iconPath(ofRow:))) }

    private func iconFrame(ofRow row: Int) -> NSRect? {
        iconPath(ofRow: row).flatMap { collectionView.layoutAttributesForItem(at: $0)?.frame }
    }

    /// The cursor is the icon view's own selection, for whatever asks it.
    func showCursorInIcons() {
        guard usesMarks else { return }
        let paths = iconPath(ofRow: tableView.selectedRow).map { Set([$0]) } ?? []
        if collectionView.selectionIndexPaths != paths { collectionView.selectionIndexPaths = paths }
        showMarksInIcons()
    }

    func showMarksInIcons() {
        for path in collectionView.indexPathsForVisibleItems() {
            if let tile = collectionView.item(at: path) as? IconItemView { showMarks(on: tile, at: path) }
        }
    }

    func showMarks(on tile: IconItemView, at path: IndexPath) {
        guard usesMarks, let row = row(for: path) else {
            tile.mark = nil
            return
        }
        tile.mark = .init(isMarked: markedRows.contains(row), isCursor: row == tableView.selectedRow,
                          color: theme.selectionColor ?? .gubuAccent)
    }

    func scrollCursorIntoView() {
        guard showsIcons, let frame = iconFrame(ofRow: tableView.selectedRow) else { return }
        collectionView.scrollToVisible(frame)
    }

    // MARK: - Moving among the tiles

    /// The tile an arrow key goes to: the one beside, or the nearest one in
    /// the line above or below.
    func iconNeighbor(of row: Int, _ keyCode: UInt16) -> Int? {
        switch keyCode {
        case 123: return neighbor(of: row, step: -1)
        case 124: return neighbor(of: row, step: 1)
        default: return iconInNextLine(of: row, step: keyCode == 125 ? 1 : -1)
        }
    }

    private func iconInNextLine(of row: Int, step: Int) -> Int? {
        guard let start = iconFrame(ofRow: row) else { return nil }
        var line: CGFloat?
        var best: (row: Int, distance: CGFloat)?
        var next = neighbor(of: row, step: step)
        while let current = next, let frame = iconFrame(ofRow: current) {
            if let line {
                if abs(frame.midY - line) > 1 { break }
            } else if abs(frame.midY - start.midY) > 1 {
                line = frame.midY
            }
            if line != nil {
                let distance = abs(frame.midX - start.midX)
                if best.map({ distance < $0.distance }) ?? true { best = (current, distance) }
            }
            next = neighbor(of: current, step: step)
        }
        return best?.row
    }

    /// Page Up and Page Down: as many lines as are in view.
    func iconAPageAway(from row: Int, step: Int) -> Int {
        guard let start = iconFrame(ofRow: row) else { return row }
        let height = max(collectionView.visibleRect.height - start.height, start.height)
        var target = row
        while let next = iconInNextLine(of: target, step: step), let frame = iconFrame(ofRow: next) {
            target = next
            if abs(frame.midY - start.midY) >= height { break }
        }
        return target
    }

    // MARK: - Typing a name

    /// Letters typed in the icon view go to the file, as in the list. The
    /// icon view has no such thing itself, so the list behind it looks.
    func typeSelectInIcons(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let first = event.characters?.unicodeScalars.first,
              first.value > 0x20, first.value != 0x7F, !(0xF700...0xF8FF).contains(first.value) else { return false }
        if usesMarks {
            tableView.keyDown(with: event)
            return true
        }
        let current = collectionView.selectionIndexPaths.min().flatMap(row(for:))
        let wasRestoring = isRestoringSelection
        isRestoringSelection = true
        tableView.selectRowIndexes(current.map { [$0] } ?? [], byExtendingSelection: false)
        tableView.keyDown(with: event)
        isRestoringSelection = wasRestoring
        let found = tableView.selectedRow
        if found != current, found >= 0, found < rows.count, case .item(let item) = rows[found] {
            applySelection([item.url], scroll: true)
            updateStatus()
        }
        return true
    }
}

extension BrowserCollectionView {
    /// A press in the commander selection. True when it is dealt with;
    /// otherwise AppKit goes on with it, to drag the files.
    func pressInCommander(_ event: NSEvent, at point: NSPoint, tile path: IndexPath?, _ commander: CommanderSelecting) -> Bool {
        commander.endContextMenu()
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let path, let row = commander.row(for: path) else {
            if commander.marksWithLeftButton, flags.isEmpty { commander.clearMarks() }
            // Total Commander has a selection frame only in this mode.
            if commander.marksWithLeftButton, event.clickCount == 1, flags.isSubset(of: [.command, .shift]) {
                trackMarkingFrame(from: point, mouseDown: event, inverting: flags == .command, commander)
            }
            return true
        }
        if flags == .command || flags == .shift {
            if flags == .command {
                commander.toggleMark(row: row)
            } else if event.clickCount == 1 {
                commander.markRange(to: row)
            }
            // The second click still opens the folder elsewhere.
            if event.clickCount == 2 { onDoubleClick?(point) }
            return true
        }
        if commander.marksWithLeftButton, flags.isEmpty, !commander.isMarked(row: row) { commander.clearMarks() }
        commander.placeCursor(row: row)
        // AppKit drags the tiles it has selected: all marked ones, or this.
        selectionIndexPaths = commander.isMarked(row: row) ? commander.iconPaths(ofRows: commander.markedRows) : [path]
        return false
    }

    /// Dragging from free space marks the files the frame touches; the ones
    /// marked before stay marked, and with ⌘ it turns marks around.
    private func trackMarkingFrame(from start: NSPoint, mouseDown: NSEvent, inverting: Bool, _ commander: CommanderSelecting) {
        guard let window else { return }
        let initial = commander.markedRows
        var frameView: SelectionFrameView?
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
        defer {
            NSEvent.stopPeriodicEvents()
            frameView?.removeFromSuperview()
        }
        var last = mouseDown.locationInWindow
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if event.type == .leftMouseUp { return }
            if event.type == .leftMouseDragged {
                last = event.locationInWindow
                autoscroll(with: event)
            } else if frameView != nil, let held = NSEvent.mouseEvent(
                with: .leftMouseDragged, location: last, modifierFlags: [], timestamp: event.timestamp,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                // Held still at the edge: keep scrolling.
                autoscroll(with: held)
            }
            let current = convert(last, from: nil)
            if frameView == nil {
                guard hypot(current.x - start.x, current.y - start.y) > 3 else { continue }
                let view = SelectionFrameView()
                addSubview(view)
                frameView = view
            }
            let rect = NSRect(x: min(start.x, current.x), y: min(start.y, current.y),
                              width: abs(current.x - start.x), height: abs(current.y - start.y))
            frameView?.frame = rect
            let touched = IndexSet((collectionViewLayout?.layoutAttributesForElements(in: rect) ?? []).compactMap { tile in
                guard tile.representedElementCategory == .item, tile.frame.intersects(rect), let path = tile.indexPath else { return nil }
                return commander.row(for: path)
            })
            let marks = inverting ? initial.symmetricDifference(touched) : initial.union(touched)
            if marks != commander.markedRows { commander.replaceMarks(rows: marks) }
        }
    }

    /// The right button marks, as in the list: a click toggles one file,
    /// dragging takes the files passed along. False when it is held still
    /// and the context menu should open.
    func markWithRightButton(_ event: NSEvent, tile path: IndexPath, _ commander: CommanderSelecting) -> Bool {
        guard let window, let row = commander.row(for: path) else { return false }
        commander.endContextMenu()
        let marking = !commander.isMarked(row: row)
        let start = event.locationInWindow
        let deadline = Date().addingTimeInterval(ActivatingTableView.rightHoldDelay)
        var last: NSPoint?
        while true {
            let next = window.nextEvent(
                matching: [.rightMouseDragged, .rightMouseUp],
                until: last == nil ? deadline : .distantFuture, inMode: .eventTracking, dequeue: true
            )
            guard let next else { return false }
            if next.type == .rightMouseUp {
                if last == nil { commander.setMark(marking, rows: [row], cursor: row) }
                return true
            }
            let location = next.locationInWindow
            if last == nil {
                if hypot(location.x - start.x, location.y - start.y) < 4 { continue }
                commander.setMark(marking, rows: [row], cursor: row)
            }
            autoscroll(with: next)
            // The pointer may have jumped over tiles between two events.
            let from = last ?? convert(start, from: nil), to = convert(location, from: nil)
            let steps = max(Int(hypot(to.x - from.x, to.y - from.y) / 8), 1)
            for step in 1...steps {
                let part = CGFloat(step) / CGFloat(steps)
                let point = NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
                if let row = tilePath(at: point).flatMap(commander.row(for:)), commander.isMarked(row: row) != marking {
                    commander.setMark(marking, rows: [row], cursor: row)
                }
            }
            last = to
        }
    }
}
