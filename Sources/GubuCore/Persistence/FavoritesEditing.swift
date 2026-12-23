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
                // One in a submenu comes out of it, with its title.
                let known = FavoritesList(children).item(for: url)
                if let known {
                    for submenu in children.indices { children[submenu].children?.removeAll { $0.id == known.id } }
                }
                let name = FileManager.default.displayName(atPath: path)
                children.insert(known ?? Favorite(name: name, path: path, symbol: "folder"), at: position)
            }
            position += 1
        }
        result[group].children = children
        return result
    }

    /// Whether the folder is among the favorites, in a group of its own too.
    public static func contains(_ url: URL, in roots: [Favorite]) -> Bool {
        FavoritesList(roots: roots).item(for: url) != nil
    }

    /// For the welcome window: true while the Favorites are empty, false
    /// while they are the ones Gubu starts with, nil once the user has made
    /// them their own. Only the first two may be exchanged without asking.
    public static func startsEmpty(_ roots: [Favorite]) -> Bool? {
        guard roots.filter({ $0.kind == .group }).count == 1, let group = groupIndex(in: roots) else { return nil }
        let children = roots[group].children ?? []
        if children.isEmpty { return true }
        return children == Favorite.defaults[0].children ? false : nil
    }

    /// Empties untouched Favorites, or fills empty ones with the folders Gubu
    /// starts with. The user's own stay as they are.
    public static func setStartsEmpty(_ empty: Bool, in roots: [Favorite]) -> [Favorite] {
        guard let now = startsEmpty(roots), now != empty, let group = groupIndex(in: roots) else { return roots }
        var result = roots
        result[group].children = empty ? [] : Favorite.defaults[0].children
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
        var list = FavoritesList(roots: roots)
        list.remove(id)
        result[group].children = list.items
        return result
    }
}
