import AppKit

/// Edits a file's name in place, in its row or under its icon, as Finder
/// does: the name without its extension is selected, Return renames, Esc
/// and clicking elsewhere keep the old name only for Esc (clicking away
/// renames, as in Finder).
@MainActor
final class InlineRenameEditor: NSObject, NSTextFieldDelegate {
    private weak var field: NSTextField?
    private weak var returnFocus: NSResponder?
    private var saved: (value: NSAttributedString, editable: Bool, selectable: Bool, drawsBackground: Bool,
                        background: NSColor?, bezeled: Bool, bordered: Bool, delegate: NSTextFieldDelegate?,
                        lineBreak: NSLineBreakMode, scrollable: Bool)?
    private var cancelled = false
    private var onCommit: ((String) -> Void)?
    /// Runs once editing has ended, committed or not.
    var onEnd: (() -> Void)?

    var isEditing: Bool { field != nil }

    func begin(on field: NSTextField, name: String, isFolder: Bool, returnFocus: NSResponder?, onCommit: @escaping (String) -> Void) {
        end(commit: false)
        guard let window = field.window else { return }
        self.field = field
        self.returnFocus = returnFocus
        self.onCommit = onCommit
        cancelled = false
        saved = (Self.plainAttributedValue(of: field), field.isEditable, field.isSelectable, field.drawsBackground,
                 field.backgroundColor, field.isBezeled, field.isBordered, field.delegate,
                 field.lineBreakMode, field.cell?.isScrollable ?? false)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.isBordered = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.stringValue = name
        field.delegate = self
        guard window.makeFirstResponder(field) else {
            end(commit: false)
            return
        }
        // As in Finder: the name without its extension is selected.
        let ext = (name as NSString).pathExtension
        let base = isFolder || ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (base as NSString).length)
    }

    /// The field's text as it is drawn on a row that is not selected. On a
    /// selected row of the active list the cell reports its text in the
    /// selection's text color (white), and putting that back after the edit
    /// would leave the name white on a light row once another one is
    /// clicked.
    static func plainAttributedValue(of field: NSTextField) -> NSAttributedString {
        guard let cell = field.cell, cell.backgroundStyle != .normal else { return field.attributedStringValue }
        let style = cell.backgroundStyle
        cell.backgroundStyle = .normal
        defer { cell.backgroundStyle = style }
        return field.attributedStringValue
    }

    /// Stops editing; `commit` renames with what was typed.
    func end(commit: Bool) {
        guard let field else { return }
        if !commit { cancelled = true }
        if field.currentEditor() != nil {
            field.window?.makeFirstResponder(returnFocus)
        }
        // When the field was not first responder, finishing did not run.
        if self.field != nil { finish() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            end(commit: false)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            end(commit: true)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        finish()
    }

    private func finish() {
        guard let field, let saved else { return }
        let text = field.stringValue
        let commit = !cancelled
        let onCommit = self.onCommit
        self.field = nil
        self.saved = nil
        self.onCommit = nil
        field.delegate = saved.delegate
        field.isEditable = saved.editable
        field.isSelectable = saved.selectable
        field.drawsBackground = saved.drawsBackground
        field.backgroundColor = saved.background
        field.isBezeled = saved.bezeled
        field.isBordered = saved.bordered
        field.lineBreakMode = saved.lineBreak
        field.cell?.isScrollable = saved.scrollable
        field.attributedStringValue = saved.value
        if field.window?.firstResponder == nil || field.window?.firstResponder === field.window {
            field.window?.makeFirstResponder(returnFocus)
        }
        if commit { onCommit?(text) }
        onEnd?()
    }
}
