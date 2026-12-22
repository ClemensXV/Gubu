import AppKit
import GubuCore

// Selecting as in Total Commander, an option in the settings. The list's
// AppKit selection is then only the cursor, always one row; the files a
// command acts on are marked separately and stay marked while the cursor
// moves. With nothing marked, commands act on the file under the cursor.
// The icon view shares marks and cursor (see `CommanderIcons.swift`).

/// What the list and the icon view ask of their pane while they select as in Total Commander.
@MainActor
protocol CommanderSelecting: AnyObject {
    var markedRows: IndexSet { get }
    var marksWithLeftButton: Bool { get }
    func clearMarks()
    func isMarked(row: Int) -> Bool
    func toggleMark(row: Int)
    func setMark(_ marked: Bool, rows: IndexSet, cursor: Int)
    func markRange(to row: Int)
    func replaceMarks(rows: IndexSet)
    func markAll()
    func performMarkKey(_ event: NSEvent) -> Bool
    func selectMarksForDrag(_ press: () -> Void)
    func beginContextMenu(row: Int)
    func endContextMenu()
    func placeCursor(row: Int)
    func row(for path: IndexPath) -> Int?
    func iconPaths(ofRows rows: IndexSet) -> Set<IndexPath>
    func showCursorInIcons()
}

extension BrowserPaneViewController: CommanderSelecting {
    /// Files are selected as in Total Commander.
    var usesMarks: Bool { selectionStyle.isCommander }
    var marksWithLeftButton: Bool { selectionStyle == .commanderLeft }

    /// The rows commands act on.
    var actionRows: IndexSet {
        guard usesMarks else { return tableView.selectedRowIndexes }
        if let contextRows { return contextRows }
        return markedRows.isEmpty ? tableView.selectedRowIndexes : markedRows
    }

    /// What the preview area shows: the file under the cursor, whatever is
    /// marked, or the selection as in Finder.
    var previewItems: [FileItem] {
        guard usesMarks else { return selectedItems }
        return focusedItem.map { [$0] } ?? []
    }

    func configureCommanderSelection() {
        tableView.allowsMultipleSelection = selectionStyle == .finder
        tableView.commander = selectionStyle.isCommander ? self : nil
        collectionView.commander = tableView.commander
        observers.add(NotificationCenter.default.addObserver(forName: .gubuSelectionStyleDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.selectionStyleChanged() }
        })
        // The command chosen in a context menu runs right after the menu
        // closes; only then is the usual selection back in charge.
        for menu in [tableView.menu, collectionView.menu].compactMap({ $0 }) {
            observers.add(NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: menu, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.endContextMenu() }
            })
        }
    }

    private func selectionStyleChanged() {
        let style = SelectionStyle.current()
        guard style != selectionStyle else { return }
        if style.isCommander, selectionStyle.isCommander {
            // Only the mouse works differently; marks and cursor stay.
            selectionStyle = style
            return
        }
        // Several selected files become marks, and marks a selection.
        let selected = Set(selectedItems.map(\.url))
        clearMarkState()
        selectionStyle = style
        isRestoringSelection = true
        tableView.allowsMultipleSelection = style == .finder
        tableView.commander = style.isCommander ? self : nil
        collectionView.commander = tableView.commander
        isRestoringSelection = false
        tableView.reloadData()
        applySelection(selected, scroll: false)
        showMarksInIcons()
        updateStatus()
    }

    // MARK: - Marks

    /// The remembered selection is what commands act on, so a switch back
    /// to Finder's way goes on with it.
    private func syncSelectionCache() {
        let rows = markedRows.isEmpty ? tableView.selectedRowIndexes : markedRows
        rememberSelection(Set(rows.compactMap { url(atRow: $0) }))
    }

    private func url(atRow row: Int) -> URL? {
        let rows = self.rows
        guard row >= 0, row < rows.count, case .item(let item) = rows[row] else { return nil }
        return item.url
    }

    private func rowIndexes(of urls: Set<URL>) -> IndexSet {
        guard !urls.isEmpty else { return [] }
        var indexes = IndexSet()
        for (index, row) in rows.enumerated() {
            if case .item(let item) = row, urls.contains(item.url) { indexes.insert(index) }
        }
        return indexes
    }

    func isMarked(row: Int) -> Bool { markedRows.contains(row) }

    func setMark(_ marked: Bool, rows: IndexSet, cursor: Int) {
        for row in rows {
            guard let url = url(atRow: row) else { continue }
            if marked {
                markedRows.insert(row)
                markedURLs.insert(url)
            } else {
                markedRows.remove(row)
                markedURLs.remove(url)
            }
        }
        if url(atRow: cursor) != nil { moveCursor(to: cursor) }
        rangeAnchor = cursorURL
        marksChanged()
    }

    /// ⌘-click. With the left button marking, the file clicked before
    /// counts as selected, as in Windows, so it is marked along.
    func toggleMark(row: Int) {
        if marksWithLeftButton, markedURLs.isEmpty, let url = cursorURL, url != self.url(atRow: row) {
            markedURLs = [url]
            markedRows = rowIndexes(of: [url])
        }
        setMark(!isMarked(row: row), rows: [row], cursor: row)
    }

    /// ⇧-click: marks everything from the cursor to the row. With the left
    /// button marking, the next ⇧-click changes that range, as in Windows.
    func markRange(to row: Int) {
        if marksWithLeftButton {
            let start = rangeAnchor.flatMap { rowIndexes(of: [$0]).first } ?? max(tableView.selectedRow, 0)
            markedURLs = []
            markedRows = []
            for index in min(start, row)...max(start, row) {
                guard let url = url(atRow: index) else { continue }
                markedRows.insert(index)
                markedURLs.insert(url)
            }
            moveCursor(to: row)
            marksChanged()
            return
        }
        let start = tableView.selectedRow >= 0 ? tableView.selectedRow : row
        setMark(true, rows: IndexSet(integersIn: min(start, row)...max(start, row)), cursor: row)
    }

    func replaceMarks(rows: IndexSet) {
        // Marks a filter hides stay as they are.
        let shown = Set(markedRows.compactMap { url(atRow: $0) })
        markedURLs.subtract(shown)
        markedURLs.formUnion(rows.compactMap { url(atRow: $0) })
        markedRows = rows
        marksChanged()
    }

    func markAll() {
        setMarks(Set(rows.indices.compactMap { url(atRow: $0) }))
    }

    func clearMarks() {
        if !markedURLs.isEmpty { setMarks([]) }
    }

    /// Marks exactly these files.
    func setMarks(_ urls: Set<URL>) {
        markedURLs = urls
        markedRows = rowIndexes(of: urls)
        marksChanged()
    }

    private func marksChanged() {
        marksAreCurrent = true
        syncSelectionCache()
        showMarks()
        updateStatus()
    }

    private func showMarks() {
        tableView.enumerateAvailableRowViews { rowView, row in
            guard let rowView = rowView as? ThemedRowView else { return }
            rowView.separatesCursor = self.usesMarks
            rowView.isMarked = self.usesMarks && self.markedRows.contains(row)
        }
        showCursorInIcons()
    }

    // MARK: - Cursor

    /// Moves the cursor as a click does.
    func placeCursor(row: Int) {
        tableView.selectRowIndexes([row], byExtendingSelection: false)
    }

    private func moveCursor(to row: Int) {
        isRestoringSelection = true
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        isRestoringSelection = false
        tableView.scrollRowToVisible(row)
        cursorRow = row
        cursorURL = url(atRow: row)
        showCursorInIcons()
        scrollCursorIntoView()
    }

    /// AppKit moved the cursor: an arrow key, a click, a typed letter.
    func cursorDidMove() {
        let row = tableView.selectedRow
        guard let url = url(atRow: row) else { return }
        cursorRow = row
        cursorURL = url
        rangeAnchor = url
        marksAreCurrent = true
        syncSelectionCache()
        showCursorInIcons()
        scrollCursorIntoView()
        updateStatus()
        activate()
    }

    /// The next file above or below, past the title of a group.
    func neighbor(of row: Int, step: Int) -> Int? {
        var next = row + step
        while next >= 0, next < rows.count {
            if url(atRow: next) != nil { return next }
            next += step
        }
        return nil
    }

    // MARK: - After a reload

    /// Selects files from outside (a folder just opened, a file revealed):
    /// one file takes the cursor, several are marked.
    func placeSelection(_ urls: Set<URL>, scroll: Bool) {
        if urls.count > 1 {
            markedURLs = urls
        } else if let url = urls.first {
            cursorURL = url
        }
        restoreMarks()
        if scroll, tableView.selectedRow >= 0 {
            tableView.scrollRowToVisible(tableView.selectedRow)
            if showsIcons {
                // The tiles just reloaded have no place yet.
                collectionView.layoutSubtreeIfNeeded()
                scrollCursorIntoView()
            }
        }
    }

    /// Puts marks and cursor back on their files. When the file under the
    /// cursor is gone, the cursor stays at its place in the list.
    func restoreMarks() {
        marksAreCurrent = true
        if !model.isLoading, model.searchQuery.isEmpty, !model.items.isEmpty, !markedURLs.isEmpty {
            markedURLs.formIntersection(model.items.map(\.url))
        }
        markedRows = rowIndexes(of: markedURLs)
        var row = cursorURL.flatMap { rowIndexes(of: [$0]).first }
        if row == nil, !rows.isEmpty {
            let near = min(max(cursorRow, 0), rows.count - 1)
            row = url(atRow: near) != nil ? near : neighbor(of: near, step: 1) ?? neighbor(of: near, step: -1)
        }
        isRestoringSelection = true
        tableView.selectRowIndexes(row.map { [$0] } ?? [], byExtendingSelection: false)
        isRestoringSelection = false
        if let row {
            cursorRow = row
            // While a folder still loads, its cursor file may yet come.
            if !model.isLoading { cursorURL = url(atRow: row) }
        }
        syncSelectionCache()
        showMarks()
    }

    func clearMarkState() {
        markedURLs = []
        markedRows = []
        cursorURL = nil
        rangeAnchor = nil
        cursorRow = 0
        contextRows = nil
        marksAreCurrent = false
    }

    /// A renamed file keeps its mark and the cursor.
    func moveMark(from old: URL, to new: URL) {
        guard usesMarks else { return }
        if markedURLs.remove(old) != nil { markedURLs.insert(new) }
        cursorURL = new
    }

    // MARK: - Keys

    /// Space marks the file under the cursor; Insert, ⇧↓ and ⇧↑ mark it
    /// and move on. Among icons ⇧ with any arrow does, and ⇧↓ and ⇧↑ take
    /// all files on the way to the next line.
    func performMarkKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if showsIcons, (123...126).contains(event.keyCode), flags.isEmpty || flags == .shift {
            let row = tableView.selectedRow
            guard row >= 0 else { return true }
            let target = iconNeighbor(of: row, event.keyCode) ?? row
            if flags.isEmpty {
                placeCursor(row: target)
            } else {
                var passed = IndexSet(integersIn: min(row, target)...max(row, target))
                if target != row { passed.remove(target) }
                setMark(!isMarked(row: row), rows: passed, cursor: target)
            }
            return true
        }
        let step: Int?
        switch (event.keyCode, flags) {
        case (49, []): step = 0
        // Insert on a PC keyboard is Help to a Mac.
        case (114, []), (125, .shift): step = 1
        case (126, .shift): step = -1
        case (115, []), (119, []), (116, []), (121, []),
             (115, .shift), (119, .shift), (116, .shift), (121, .shift): step = nil
        default: return false
        }
        let row = tableView.selectedRow
        guard row >= 0 else { return true }
        guard let step else { return jump(from: row, event.keyCode, marking: flags == .shift) }
        setMark(!isMarked(row: row), rows: [row], cursor: step == 0 ? row : neighbor(of: row, step: step) ?? row)
        return true
    }

    /// Home, End, Page Up and Page Down move the cursor, where AppKit only
    /// scrolls; with ⇧ they mark everything on the way.
    private func jump(from row: Int, _ keyCode: UInt16, marking: Bool) -> Bool {
        let last = rows.count - 1
        let page = max(tableView.rows(in: tableView.visibleRect).length - 1, 1)
        let target: Int
        switch keyCode {
        case 115: target = 0
        case 119: target = last
        case 116: target = showsIcons ? iconAPageAway(from: row, step: -1) : max(row - page, 0)
        default: target = showsIcons ? iconAPageAway(from: row, step: 1) : min(row + page, last)
        }
        let back = target < row
        guard let end = url(atRow: target) != nil ? target
            : neighbor(of: target, step: back ? 1 : -1) ?? neighbor(of: target, step: back ? -1 : 1) else { return true }
        if marking {
            setMark(true, rows: IndexSet(integersIn: min(row, end)...max(row, end)), cursor: end)
        } else {
            tableView.selectRowIndexes([end], byExtendingSelection: false)
            tableView.scrollRowToVisible(end)
        }
        return true
    }

    // MARK: - Mouse

    func selectMarksForDrag(_ press: () -> Void) {
        isRestoringSelection = true
        tableView.allowsMultipleSelection = true
        tableView.selectRowIndexes(markedRows, byExtendingSelection: false)
        press()
        // One row again, before AppKit is told that only one may be.
        tableView.selectRowIndexes([], byExtendingSelection: false)
        tableView.allowsMultipleSelection = false
        isRestoringSelection = false
    }

    /// A context menu on a marked file acts on all marked ones, on another
    /// file only on that one, and on free space on the folder shown.
    func beginContextMenu(row: Int) {
        guard url(atRow: row) != nil else {
            contextRows = []
            return
        }
        contextRows = isMarked(row: row) ? nil : [row]
        moveCursor(to: row)
        syncSelectionCache()
        updateStatus()
    }

    func endContextMenu() { contextRows = nil }
}
