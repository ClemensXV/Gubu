import AppKit

/// Turns Markdown into styled text for the viewer, using Foundation's parser.
///
/// `AttributedString(markdown:)` only tags runs with their block structure
/// (heading, list item, code block …) and leaves out the line breaks between
/// blocks, so this walks the runs, inserts the breaks and applies fonts,
/// indentation and list markers.
@MainActor
enum MarkdownRenderer {
    static let bodySize: CGFloat = 14

    static func render(_ markdown: String) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return NSAttributedString(string: markdown, attributes: [.font: NSFont.systemFont(ofSize: bodySize), .foregroundColor: NSColor.textColor])
        }

        let output = NSMutableAttributedString()
        var previousBlock: [Int]?
        var previousRow: Int?
        var previousItem: Int?

        for run in parsed.runs {
            var text = String(parsed[run.range].characters)
            let components = run.presentationIntent?.components ?? []
            let block = components.map(\.identity)

            if let previous = previousBlock, previous != block {
                let row = components.first(where: { if case .tableRow = $0.kind { return true }; if case .tableHeaderRow = $0.kind { return true }; return false })?.identity
                if row != nil, row == previousRow {
                    output.append(NSAttributedString(string: "\t", attributes: [.font: NSFont.systemFont(ofSize: bodySize)]))
                } else {
                    output.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: bodySize)]))
                }
            }

            // List marker at the start of each new list item.
            if let item = components.first(where: { if case .listItem = $0.kind { return true }; return false }),
               item.identity != previousItem {
                var marker = "•"
                if case .listItem(let ordinal) = item.kind,
                   components.contains(where: { if case .orderedList = $0.kind { return true }; return false }),
                   isInnermostList(components, ordered: true) {
                    marker = "\(ordinal)."
                }
                output.append(NSAttributedString(string: marker + "\t", attributes: attributes(for: components, inline: nil, link: nil)))
                previousItem = item.identity
            } else if !components.contains(where: { if case .listItem = $0.kind { return true }; return false }) {
                previousItem = nil
            }

            if components.contains(where: { if case .codeBlock = $0.kind { return true }; return false }),
               text.hasSuffix("\n") {
                text.removeLast()
            }

            output.append(NSAttributedString(
                string: text,
                attributes: attributes(for: components, inline: run.inlinePresentationIntent, link: run.link)
            ))
            previousBlock = block
            previousRow = components.first(where: { if case .tableRow = $0.kind { return true }; if case .tableHeaderRow = $0.kind { return true }; return false })?.identity
        }
        return output
    }

    /// True when the innermost list around a run is ordered (or unordered).
    private static func isInnermostList(_ components: [PresentationIntent.IntentType], ordered: Bool) -> Bool {
        for component in components {
            switch component.kind {
            case .orderedList: return ordered
            case .unorderedList: return !ordered
            default: continue
            }
        }
        return false
    }

    private static func attributes(
        for components: [PresentationIntent.IntentType],
        inline: InlinePresentationIntent?,
        link: URL?
    ) -> [NSAttributedString.Key: Any] {
        var font = NSFont.systemFont(ofSize: bodySize)
        var color = NSColor.textColor
        var background: NSColor?
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 8
        paragraph.lineSpacing = 2

        var listDepth = 0
        var quoteDepth = 0
        for component in components {
            switch component.kind {
            case .header(let level):
                let sizes: [CGFloat] = [26, 21, 18, 16, 15, 14]
                font = .systemFont(ofSize: sizes[min(max(level, 1), 6) - 1], weight: .bold)
                paragraph.paragraphSpacingBefore = level <= 2 ? 10 : 6
            case .codeBlock:
                font = .monospacedSystemFont(ofSize: bodySize - 2, weight: .regular)
                background = NSColor.quaternaryLabelColor.withAlphaComponent(0.12)
                paragraph.paragraphSpacing = 10
            case .blockQuote:
                quoteDepth += 1
                color = .secondaryLabelColor
            case .orderedList, .unorderedList:
                listDepth += 1
            case .tableHeaderRow:
                font = .systemFont(ofSize: bodySize, weight: .semibold)
            default:
                break
            }
        }

        let indent = CGFloat(quoteDepth) * 18 + CGFloat(listDepth) * 22
        if listDepth > 0 {
            paragraph.firstLineHeadIndent = indent - 22 + 4
            paragraph.headIndent = indent
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            paragraph.paragraphSpacing = 3
        } else {
            paragraph.firstLineHeadIndent = indent
            paragraph.headIndent = indent
            paragraph.tabStops = (1...8).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 160) }
        }

        if let inline {
            let manager = NSFontManager.shared
            if inline.contains(.code) {
                font = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                background = NSColor.quaternaryLabelColor.withAlphaComponent(0.18)
            }
            if inline.contains(.stronglyEmphasized) { font = manager.convert(font, toHaveTrait: .boldFontMask) }
            if inline.contains(.emphasized) { font = manager.convert(font, toHaveTrait: .italicFontMask) }
        }

        var result: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        if let background { result[.backgroundColor] = background }
        if inline?.contains(.strikethrough) == true { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link {
            result[.link] = link
            result[.foregroundColor] = NSColor.linkColor
        }
        return result
    }
}
