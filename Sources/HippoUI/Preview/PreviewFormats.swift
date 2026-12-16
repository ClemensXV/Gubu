import AppKit
import HippoCore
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
