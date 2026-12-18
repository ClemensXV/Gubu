import CoreGraphics
import Foundation
import GubuCore

/// The treemap's look: which family a file belongs to, the colours and their
/// label contrast, and the gaps and frames of the layout.
@MainActor
func runTreemapStyleTests() {
    // MARK: File kinds
    let expected: [(String, TreemapKind)] = [
        ("photo.JPG", .image), ("shot.heic", .image), ("icon.png", .image), ("raw.cr2", .image), ("logo.svg", .image),
        ("clip.mov", .video), ("film.mp4", .video), ("old.avi", .video),
        ("song.mp3", .audio), ("take.wav", .audio), ("voice.m4a", .audio),
        ("main.swift", .code), ("tool.py", .code), ("app.js", .code), ("notes.txt", .code), ("data.json", .code), ("README.md", .code),
        ("paper.pdf", .document), ("letter.docx", .document), ("sheet.xlsx", .document), ("talk.pptx", .document),
        ("book.pages", .document), ("draft.rtf", .document),
        ("backup.zip", .archive), ("src.tar.gz", .archive), ("Installer.dmg", .archive), ("old.7z", .archive),
        ("bracket.stl", .model3D), ("scene.usdz", .model3D), ("mesh.obj", .model3D), ("print.3mf", .model3D),
        ("Makefile", .other), ("readings.bin", .other), ("cache.dat", .other), ("blob.qqqzzz", .other)
    ]
    for (name, kind) in expected {
        check(TreemapKind.of(name: name) == kind, "treemap: \(name) is \(kind), got \(TreemapKind.of(name: name))")
    }

    // MARK: Colours
    for dark in [false, true] {
        let mode = dark ? "dark" : "light"
        var colors: [TreemapRGB] = []
        for kind in TreemapKind.allCases {
            let base = TreemapPalette.color(for: kind, dark: dark)
            let label = TreemapPalette.label(on: base)
            check(label.contrast(with: base) >= 4.5, "treemap: \(kind) labels are easy to read in \(mode) mode")
            let other: TreemapRGB = label == .black ? .white : .black
            check(label.contrast(with: base) >= other.contrast(with: base), "treemap: \(kind) labels take the better of black and white in \(mode) mode")
            colors.append(base)
        }
        // Kinds must be told apart: no two colours nearly the same.
        var closest: CGFloat = .infinity
        for i in colors.indices { for j in colors.indices where j > i {
            let a = colors[i], b = colors[j]
            closest = min(closest, abs(a.red - b.red) + abs(a.green - b.green) + abs(a.blue - b.blue))
        } }
        check(closest > 0.15, "treemap: the kinds have clearly different colours in \(mode) mode")
        for depth in 0...6 {
            let folder = TreemapPalette.folderColor(depth: depth, dark: dark)
            check(TreemapPalette.label(on: folder).contrast(with: folder) >= 7,
                  "treemap: folder titles at level \(depth) are easy to read in \(mode) mode")
        }
        let merged = TreemapPalette.mergedColor(dark: dark)
        check(TreemapPalette.label(on: merged).contrast(with: merged) >= 4.5, "treemap: the smaller items entry has a readable label in \(mode) mode")
        // A folder frame must stand apart from the map behind it and from its parent.
        let outer = TreemapPalette.folderColor(depth: 0, dark: dark), inner = TreemapPalette.folderColor(depth: 1, dark: dark)
        check(outer.contrast(with: inner) > 1.08, "treemap: nested folders get different shades in \(mode) mode")
    }
    check(TreemapPalette.labelIsDark(on: .white) && !TreemapPalette.labelIsDark(on: .black), "treemap: black text on white, white on black")
    check(abs(TreemapRGB.white.contrast(with: .black) - 21) < 0.01, "treemap: contrast of black and white is 21")

    // MARK: Gaps and frames
    let cell = CGRect(x: 10, y: 10, width: 40, height: 30)
    let tile = TreemapGeometry.tile(in: cell, gap: 3)
    check(tile == cell.insetBy(dx: 1.5, dy: 1.5), "treemap: a tile keeps half the gap off every side")
    for size in [CGSize(width: 0.5, height: 20), CGSize(width: 2, height: 2), CGSize(width: 1, height: 400), CGSize(width: 9, height: 5)] {
        let thin = CGRect(origin: CGPoint(x: 3, y: 4), size: size)
        let t = TreemapGeometry.tile(in: thin, gap: 3)
        check(t.width >= 0 && t.height >= 0 && thin.contains(t), "treemap: a thin cell (\(size)) never gets a negative or outside tile")
    }
    check(TreemapGeometry.content(of: CGRect(x: 0, y: 0, width: 5, height: 5), header: false) == nil, "treemap: no contents in a folder too small for its frame")
    if let content = TreemapGeometry.content(of: CGRect(x: 0, y: 0, width: 100, height: 80), header: true) {
        check(content.minY >= TreemapGeometry.headerHeight && content.maxY <= 80 && content.minX > 0 && content.maxX < 100,
              "treemap: a folder's contents sit below its title, inside its frame")
    } else {
        check(false, "treemap: a big folder has room for its contents")
    }
    check(TreemapGeometry.bevelWidth(for: CGRect(x: 0, y: 0, width: 3, height: 40)) == 0, "treemap: tiny tiles get no bevel")
    check(TreemapGeometry.bevelWidth(for: CGRect(x: 0, y: 0, width: 200, height: 100)) == 1, "treemap: the bevel is a thin, precise line")
    for dark in [false, true] {
        let edge = TreemapPalette.color(for: .code, dark: dark)
        check(edge.mixed(with: .white, TreemapPalette.bevelLight(dark: dark)).luminance > edge.luminance
              && edge.mixed(with: .black, TreemapPalette.bevelShadow(dark: dark)).luminance < edge.luminance,
              "treemap: the bevel is lighter at the top and darker at the bottom in \(dark ? "dark" : "light") mode")
    }

    // Labels: whole when they fit, else shortened with the extension kept,
    // else none (six points a character here).
    let measure = { (text: String) in CGFloat(text.count * 6) }
    check(TreemapGeometry.shortened("photo.jpg", fitting: 60, width: measure) == "photo.jpg", "treemap: a label that fits stays whole")
    check(TreemapGeometry.shortened("Holiday Photo.jpg", fitting: 60, width: measure) == "Holid….jpg", "treemap: a long name keeps its start and extension")
    check(TreemapGeometry.shortened("Holiday Photos", fitting: 48, width: measure) == "Holiday…", "treemap: a folder name is cut at the end")
    check(TreemapGeometry.shortened("Holiday Photo.jpg", fitting: 30, width: measure) == nil, "treemap: no scrap of a label on a small tile")
    check(TreemapGeometry.shortened("Holiday Photo.jpg", fitting: 0, width: measure) == nil, "treemap: no label without room")
    check(TreemapGeometry.shortened("My Folder", fitting: 24, width: measure) == "My…",
          "treemap: a cut never ends in a space")

    // A deep, uneven tree: every rectangle is real, inside its folder, and
    // apart from its siblings.
    var seed: UInt64 = 42
    func random(_ range: ClosedRange<Int64>) -> Int64 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return range.lowerBound + Int64((seed >> 33) % UInt64(range.upperBound - range.lowerBound + 1))
    }
    func makeTree(_ depth: Int, _ name: String) -> SizeTree {
        let url = URL(fileURLWithPath: "/map/\(name)")
        guard depth < 5 else { return SizeTree(url: url, name: name, isDirectory: false, size: random(1...5_000_000)) }
        var children: [SizeTree] = []
        for i in 0..<Int(random(1...12)) {
            children.append(random(0...2) == 0 ? makeTree(depth + 1, "\(name)/d\(i)")
                            : SizeTree(url: url.appendingPathComponent("f\(i).jpg"), name: "f\(i).jpg", isDirectory: false, size: random(1...20_000_000)))
        }
        children.sort { $0.size > $1.size }
        let size = children.reduce(Int64(0)) { $0 + $1.size }
        return SizeTree(url: url, name: name, isDirectory: true, size: size, children: children.sorted { $0.size > $1.size })
    }
    // Folder sizes must add up for the layout: rebuild them bottom-up.
    func sized(_ node: SizeTree) -> SizeTree {
        guard node.isDirectory else { return node }
        let children = node.children.map(sized).sorted { $0.size > $1.size }
        return SizeTree(url: node.url, name: node.name, isDirectory: true, size: children.reduce(0) { $0 + $1.size }, children: children)
    }
    let tree = sized(makeTree(0, "root"))
    for bounds in [CGRect(x: 0, y: 0, width: 900, height: 600), CGRect(x: 0, y: 0, width: 120, height: 700), CGRect(x: 0, y: 0, width: 37, height: 23)] {
        let placed = TreemapGeometry.layout(tree.children, in: bounds)
        var negative = false, outside = false, overlapping = false
        for (index, item) in placed.enumerated() {
            if item.rect.width < 0 || item.rect.height < 0 || item.rect.isNull { negative = true }
            let container = item.parent.map { placed[$0].rect } ?? bounds
            if !container.insetBy(dx: -0.01, dy: -0.01).contains(item.rect) { outside = true }
            if let parent = item.parent, placed[parent].hasHeader,
               item.rect.minY < placed[parent].rect.minY + TreemapGeometry.headerHeight - 0.01 { outside = true }
            for other in placed[(index + 1)...] where other.parent == item.parent {
                if item.rect.insetBy(dx: 0.01, dy: 0.01).intersects(other.rect.insetBy(dx: 0.01, dy: 0.01)) { overlapping = true }
            }
        }
        check(!placed.isEmpty, "treemap: a \(Int(bounds.width))×\(Int(bounds.height)) map shows something")
        check(!negative, "treemap: no negative rectangles in a \(Int(bounds.width))×\(Int(bounds.height)) map")
        check(!outside, "treemap: every rectangle stays inside its folder in a \(Int(bounds.width))×\(Int(bounds.height)) map")
        check(!overlapping, "treemap: neighbours never overlap in a \(Int(bounds.width))×\(Int(bounds.height)) map")
        check(placed.allSatisfy { $0.depth <= 5 }, "treemap: the map stops five levels down")
    }
}
