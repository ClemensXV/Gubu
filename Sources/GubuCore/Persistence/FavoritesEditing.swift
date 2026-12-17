import Foundation

/// Edits the user's Favorites group: the first `.group` root of the tree.
public enum FavoritesEditing {
    /// Index of the Favorites group among the roots.
    public static func groupIndex(in roots: [Favorite]) -> Int? {
        roots.firstIndex { $0.kind == .group }
    }

    /// Adds folders at `index` (nil = end). A folder that is already a
    /// favorite moves to that place instead of appearing twice.
    public static func add(_ urls: [URL], at index: Int?, in roots: [Favorite]) -> [Favorite] {
        guard let group = groupIndex(in: roots) else { return roots }
        var result = roots
        var children = result[group].children ?? []
        var position = min(max(index ?? children.count, 0), children.count)
        for url in urls {
            let path = url.standardizedFileURL.path
            if let existing = children.firstIndex(where: { $0.path.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == path }) {
                let item = children.remove(at: existing)
                if existing < position { position -= 1 }
                children.insert(item, at: position)
            } else {
                let name = FileManager.default.displayName(atPath: path)
                children.insert(Favorite(name: name, path: path, symbol: "folder"), at: position)
            }
            position += 1
        }
        result[group].children = children
        return result
    }

    /// Moves a favorite to `index`, counted in the list before the move.
    public static func move(_ id: UUID, to index: Int, in roots: [Favorite]) -> [Favorite] {
        guard let group = groupIndex(in: roots),
              var children = roots[group].children,
              let from = children.firstIndex(where: { $0.id == id }) else { return roots }
        let item = children.remove(at: from)
        let target = min(max(index > from ? index - 1 : index, 0), children.count)
        children.insert(item, at: target)
        var result = roots
        result[group].children = children
        return result
    }

    public static func remove(_ id: UUID, in roots: [Favorite]) -> [Favorite] {
        guard let group = groupIndex(in: roots) else { return roots }
        var result = roots
        result[group].children?.removeAll { $0.id == id }
        return result
    }
}
