import Foundation
import CoreGraphics
import UniformTypeIdentifiers

/// What a file in the treemap is, for its colour: one family per kind of
/// content, found from the file's type (UTType conformance).
public enum TreemapKind: Int, CaseIterable, Sendable {
    case image, video, audio, code, document, archive, model3D, other

    /// The kind of a file by its name (its extension). Unknown types are `other`.
    public static func of(name: String) -> TreemapKind {
        of(extension: (name as NSString).pathExtension)
    }

    /// The kind for a file extension ("jpg", without the dot).
    public static func of(extension: String) -> TreemapKind {
        let ext = `extension`.lowercased()
        guard !ext.isEmpty else { return .other }
        if model3DExtensions.contains(ext) { return .model3D }
        // Raw data: macOS calls .bin a MacBinary archive, which it rarely is.
        if ext == "bin" || ext == "dat" { return .other }
        guard let type = UTType(filenameExtension: ext), !type.identifier.hasPrefix("dyn.") else {
            return codeExtensions.contains(ext) ? .code : .other
        }
        return of(type: type)
    }

    /// The kind for a type: the first family it conforms to.
    public static func of(type: UTType) -> TreemapKind {
        if type.conforms(to: .threeDContent) || type.conforms(to: .usd) || type.conforms(to: .usdz) { return .model3D }
        if type.conforms(to: .image) { return .image }
        // Audio before audiovisual content: sound files conform to both.
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .audiovisualContent) { return .video }
        // Documents before archives (Office and iWork files are zip
        // containers underneath) and before text (RTF conforms to text).
        if type.conforms(to: .pdf) || type.conforms(to: .epub) || type.conforms(to: .rtf) || type.conforms(to: .rtfd)
            || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet)
            || documentTypes.contains(where: { type.conforms(to: $0) }) {
            return .document
        }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .sourceCode) || type.conforms(to: .text) || type.conforms(to: .script)
            || type.conforms(to: .json) || type.conforms(to: .xml) || type.conforms(to: .propertyList) {
            return .code
        }
        return .other
    }

    /// Shown in the treemap's legend.
    public var displayName: String {
        switch self {
        case .image: return NSLocalizedString("Images", comment: "Treemap legend: image files")
        case .video: return NSLocalizedString("Video", comment: "Treemap legend: video files")
        case .audio: return NSLocalizedString("Audio", comment: "Treemap legend: audio files")
        case .code: return NSLocalizedString("Code & Text", comment: "Treemap legend: source code and text files")
        case .document: return NSLocalizedString("Documents", comment: "Treemap legend: PDF and office documents")
        case .archive: return NSLocalizedString("Archives", comment: "Treemap legend: zip, disk images and other archives")
        case .model3D: return NSLocalizedString("3D Models", comment: "Treemap legend: 3D model files")
        case .other: return NSLocalizedString("Other", comment: "Treemap legend: files of any other kind")
        }
    }

    /// Model formats macOS does not always know as 3D content.
    static let model3DExtensions: Set<String> = ["stl", "obj", "ply", "usd", "usda", "usdc", "usdz", "3mf", "fbx", "gltf", "glb", "dae", "blend", "step", "stp", "f3d", "scad"]
    /// Common source files with no system type on every Mac.
    static let codeExtensions: Set<String> = ["swift", "rs", "go", "kt", "ts", "tsx", "jsx", "vue", "md", "toml", "yaml", "yml", "gradle", "lua", "zig", "dart"]
    /// Office and iWork formats.
    static let documentTypes: [UTType] = [
        "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc",
        "org.openxmlformats.presentationml.presentation", "org.openxmlformats.spreadsheetml.sheet",
        "com.microsoft.powerpoint.ppt", "com.microsoft.excel.xls",
        "com.apple.iwork.pages.sffpages", "com.apple.iwork.pages.pages",
        "com.apple.iwork.numbers.sffnumbers", "com.apple.iwork.keynote.sffkey",
        "org.oasis-open.opendocument.text", "org.oasis-open.opendocument.spreadsheet",
        "org.oasis-open.opendocument.presentation"
    ].compactMap { UTType($0) }
}

/// An sRGB colour as plain numbers, so colour choices can be checked
/// without AppKit.
public struct TreemapRGB: Equatable, Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat

    public init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(hex: UInt32) {
        self.init(CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
    }

    public static let black = TreemapRGB(0, 0, 0)
    public static let white = TreemapRGB(1, 1, 1)

    /// Relative luminance as WCAG defines it.
    public var luminance: CGFloat {
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.039_28 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, 1 to 21.
    public func contrast(with other: TreemapRGB) -> CGFloat {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This colour with `other` laid over it at `amount` (0…1).
    public func mixed(with other: TreemapRGB, _ amount: CGFloat) -> TreemapRGB {
        let t = min(max(amount, 0), 1)
        return TreemapRGB(red + (other.red - red) * t, green + (other.green - green) * t, blue + (other.blue - blue) * t)
    }
}

/// The colours of the treemap, for light and dark appearance: clear hues in
/// the spirit of the system colours, one per kind.
public enum TreemapPalette {
    /// The bevel that makes each tile look raised: a light edge on the top
    /// and left, a dark one on the bottom and right (white or black at this
    /// strength over the fill).
    public static func bevelLight(dark: Bool) -> CGFloat { dark ? 0.30 : 0.55 }
    public static func bevelShadow(dark: Bool) -> CGFloat { dark ? 0.50 : 0.28 }

    public static func color(for kind: TreemapKind, dark: Bool) -> TreemapRGB {
        switch (kind, dark) {
        case (.image, false): return TreemapRGB(hex: 0x34C759)
        case (.video, false): return TreemapRGB(hex: 0xBF5AF2)
        case (.audio, false): return TreemapRGB(hex: 0xFF9F0A)
        case (.code, false): return TreemapRGB(hex: 0x4A9DFF)
        case (.document, false): return TreemapRGB(hex: 0xFF5A6E)
        case (.archive, false): return TreemapRGB(hex: 0xFFCC00)
        case (.model3D, false): return TreemapRGB(hex: 0x00C7BE)
        case (.other, false): return TreemapRGB(hex: 0xA1A1A6)
        case (.image, true): return TreemapRGB(hex: 0x26B04C)
        case (.video, true): return TreemapRGB(hex: 0x8A3FD1)
        case (.audio, true): return TreemapRGB(hex: 0xF08C00)
        case (.code, true): return TreemapRGB(hex: 0x2F7FE0)
        case (.document, true): return TreemapRGB(hex: 0xE5404F)
        case (.archive, true): return TreemapRGB(hex: 0xE0B800)
        case (.model3D, true): return TreemapRGB(hex: 0x1FB8B0)
        case (.other, true): return TreemapRGB(hex: 0x6A6A70)
        }
    }

    /// The "N smaller items" entry: plain gray, it is a mix of everything.
    public static func mergedColor(dark: Bool) -> TreemapRGB {
        dark ? TreemapRGB(hex: 0x48484C) : TreemapRGB(hex: 0xD1D1D6)
    }

    /// A folder's frame: a cool neutral, a step darker (light) or lighter
    /// (dark) with every level, so nesting shows without competing with the kinds.
    public static func folderColor(depth: Int, dark: Bool) -> TreemapRGB {
        let step = CGFloat(min(max(depth, 0), 5))
        return dark
            ? TreemapRGB(0.13 + step * 0.03, 0.135 + step * 0.03, 0.15 + step * 0.03)
            : TreemapRGB(0.94 - step * 0.035, 0.945 - step * 0.035, 0.96 - step * 0.035)
    }

    /// Black or white, whichever reads better on `background`.
    public static func labelIsDark(on background: TreemapRGB) -> Bool {
        TreemapRGB.black.contrast(with: background) >= TreemapRGB.white.contrast(with: background)
    }

    /// The label colour for a background.
    public static func label(on background: TreemapRGB) -> TreemapRGB {
        labelIsDark(on: background) ? .black : .white
    }
}

/// Where things go inside the treemap: the gaps between neighbours and the
/// space a folder keeps for its title and frame.
public enum TreemapGeometry {
    /// Space between two folders side by side, and between two files.
    public static let folderGap: CGFloat = 3
    public static let fileGap: CGFloat = 1
    /// Frame of a folder around its contents, and the title strip on top.
    public static let folderPadding: CGFloat = 3
    public static let headerHeight: CGFloat = 15

    /// The rectangle an entry is drawn in, inside the cell the layout gave
    /// it: half the gap off every side, never less than nothing and never
    /// outside the cell. A cell too thin for the gap keeps its full size on
    /// that side.
    public static func tile(in cell: CGRect, gap: CGFloat) -> CGRect {
        let dx = cell.width > gap * 3 ? gap / 2 : 0
        let dy = cell.height > gap * 3 ? gap / 2 : 0
        let inset = cell.insetBy(dx: dx, dy: dy)
        return inset.width >= 0 && inset.height >= 0 ? inset : cell
    }

    /// Whether a folder tile is big enough for its name strip.
    public static func hasHeader(_ tile: CGRect) -> Bool {
        tile.height >= 34 && tile.width >= 40
    }

    /// Where a folder's contents go: below its title strip, inside its frame.
    /// nil when there is no room worth drawing.
    public static func content(of tile: CGRect, header: Bool) -> CGRect? {
        let top = header ? headerHeight : folderPadding
        let rect = CGRect(x: tile.minX + folderPadding, y: tile.minY + top,
                          width: tile.width - folderPadding * 2, height: tile.height - top - folderPadding)
        guard rect.width >= 3, rect.height >= 3 else { return nil }
        return rect
    }

    /// One entry of a laid-out map.
    public struct Placed {
        public let rect: CGRect
        public let node: SizeTree
        public let depth: Int
        /// Index of the enclosing folder's entry in the result, nil at the top.
        public let parent: Int?
        /// A folder with a title strip at the top of `rect`.
        public let hasHeader: Bool
    }

    /// Lays out `nodes` in `bounds` and every folder's contents inside it,
    /// down to `maxDepth` levels. Parents come before their children.
    public static func layout(_ nodes: [SizeTree], in bounds: CGRect, maxDepth: Int = 5) -> [Placed] {
        var result: [Placed] = []
        func add(_ nodes: [SizeTree], in rect: CGRect, depth: Int, parent: Int?) {
            guard rect.width >= 3, rect.height >= 3 else { return }
            let cells = TreemapLayout.rects(for: nodes.map { Double($0.size) }, in: rect)
            for (node, cell) in zip(nodes, cells) {
                guard cell.width >= 1, cell.height >= 1 else { continue }
                let folder = node.isDirectory && !node.children.isEmpty
                let rect = tile(in: cell, gap: node.isDirectory ? folderGap : fileGap)
                let header = folder && hasHeader(rect)
                result.append(Placed(rect: rect, node: node, depth: depth, parent: parent, hasHeader: header))
                if folder, depth < maxDepth, let inner = content(of: rect, header: header) {
                    add(node.children, in: inner, depth: depth + 1, parent: result.count - 1)
                }
            }
        }
        add(nodes, in: bounds, depth: 0, parent: nil)
        return result
    }

    /// A label for `available` points: the name itself when it fits,
    /// otherwise its start with "…" and the extension kept (`Holiday Ph….jpg`).
    /// nil when fewer than `minimumKept` characters of it would be left, so
    /// small tiles get no label instead of a scrap of one.
    public static func shortened(_ name: String, fitting available: CGFloat, minimumKept: Int = 3,
                                 width: (String) -> CGFloat) -> String? {
        if width(name) <= available { return name }
        let ext = (name as NSString).pathExtension
        let keepsExtension = !ext.isEmpty && ext.count <= 6 && name.count > ext.count + 1
        let stem = Array(keepsExtension ? String(name.dropLast(ext.count + 1)) : name)
        let suffix = "…" + (keepsExtension ? "." + ext : "")
        func label(_ count: Int) -> String {
            String(stem.prefix(count)).trimmingCharacters(in: .whitespaces) + suffix
        }
        // The longest start that fits.
        var low = 0, high = stem.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if width(label(mid)) <= available { low = mid } else { high = mid - 1 }
        }
        guard low >= minimumKept, width(label(low)) <= available else { return nil }
        return label(low)
    }

    /// Width of a tile's bevel: one point, none on tiles too small to show it.
    public static func bevelWidth(for tile: CGRect) -> CGFloat {
        min(tile.width, tile.height) >= 4 ? 1 : 0
    }
}
