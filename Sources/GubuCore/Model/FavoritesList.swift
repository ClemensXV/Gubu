import Foundation

/// The user's favorites as the Configure window edits them: folders and
/// submenus, which hold folders. A submenu holds no other submenu, as the
/// sidebar shows no more than that.
public struct FavoritesList: Equatable, Sendable {
    public private(set) var items: [Favorite]

    public init(_ items: [Favorite]) {
        self.items = items
    }

    /// The Favorites of the stored tree.
    public init(roots: [Favorite]) {
        items = FavoritesEditing.groupIndex(in: roots).flatMap { roots[$0].children } ?? []
    }

    /// The stored tree with these favorites in it.
    public func stored(in roots: [Favorite]) -> [Favorite] {
        var result = roots
        if let group = FavoritesEditing.groupIndex(in: roots) {
            result[group].children = items
        } else {
            var group = Favorite.defaults[0]
            group.children = items
            result.insert(group, at: 0)
        }
        return result
    }

    public func item(_ id: UUID) -> Favorite? {
        items.first { $0.id == id } ?? items.lazy.compactMap { $0.children?.first { $0.id == id } }.first
    }

    /// The submenu an item is in, nil at the top, and its place there.
    public func place(of id: UUID) -> (parent: UUID?, index: Int)? {
        if let index = items.firstIndex(where: { $0.id == id }) { return (nil, index) }
        for item in items {
            if let index = item.children?.firstIndex(where: { $0.id == id }) { return (item.id, index) }
        }
        return nil
    }

    /// The favorite for a folder, wherever it is.
    public func item(for folder: URL) -> Favorite? {
        let path = folder.standardizedFileURL.path
        func matches(_ favorite: Favorite) -> Bool { favorite.url?.standardizedFileURL.path == path }
        return items.first(where: matches) ?? items.lazy.compactMap { $0.children?.first(where: matches) }.first
    }

    /// Where a new item goes: into the selected submenu, or after the item
    /// selected; a new submenu always at the top level.
    public func placeForNew(submenu: Bool, selected: UUID?) -> (parent: UUID?, index: Int) {
        guard let selected, let item = item(selected), let place = place(of: selected) else { return (nil, items.count) }
        if submenu {
            guard let parent = place.parent, let outer = self.place(of: parent) else { return (nil, place.index + 1) }
            return (nil, outer.index + 1)
        }
        if item.kind == .group { return (item.id, item.children?.count ?? 0) }
        return (place.parent, place.index + 1)
    }

    public mutating func insert(_ item: Favorite, in parent: UUID?, at index: Int) {
        if let parent, item.kind != .group, let outer = items.firstIndex(where: { $0.id == parent && $0.kind == .group }) {
            var children = items[outer].children ?? []
            children.insert(item, at: min(max(index, 0), children.count))
            items[outer].children = children
        } else {
            items.insert(item, at: min(max(index, 0), items.count))
        }
    }

    public mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        for index in items.indices { items[index].children?.removeAll { $0.id == id } }
    }

    /// Whether an item may go into `parent`: a submenu only to the top.
    public func canMove(_ id: UUID, to parent: UUID?) -> Bool {
        guard let item = item(id) else { return false }
        guard let parent else { return true }
        return item.kind != .group && items.contains { $0.id == parent && $0.kind == .group }
    }

    /// Moves an item to `index` in `parent`, counted before the move.
    public mutating func move(_ id: UUID, to parent: UUID?, at index: Int) {
        guard canMove(id, to: parent), let item = item(id), let from = place(of: id) else { return }
        remove(id)
        insert(item, in: parent, at: from.parent == parent && from.index < index ? index - 1 : index)
    }

    /// Another title in the list; the folder keeps its name. False when the
    /// title is empty.
    @discardableResult
    public mutating func setTitle(_ title: String, of id: UUID) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let item = item(id) else { return false }
        if title != item.localizedName { change(id) { $0.name = title } }
        return true
    }

    /// Another folder for a favorite. False when that is no full path.
    @discardableResult
    public mutating func setPath(_ path: String, of id: UUID) -> Bool {
        let full = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard full.hasPrefix("/"), item(id)?.kind == .path else { return false }
        change(id) { $0.path = URL(fileURLWithPath: full).standardizedFileURL.path }
        return true
    }

    private mutating func change(_ id: UUID, _ edit: (inout Favorite) -> Void) {
        for index in items.indices {
            if items[index].id == id { return edit(&items[index]) }
            if let inner = items[index].children?.firstIndex(where: { $0.id == id }) {
                return edit(&items[index].children![inner])
            }
        }
    }
}
