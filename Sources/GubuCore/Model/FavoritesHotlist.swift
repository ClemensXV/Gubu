import Foundation

/// The list Go ▸ Favorites… shows, as Total Commander's directory hotlist:
/// every folder among the user's favorites, each with a letter that opens
/// it straight away, and their submenus.
public enum FavoritesHotlist {
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let path: String
        public let symbol: String?
        /// A lowercase letter or digit, unique in the list; `nil` once all
        /// of them are taken.
        public let key: String?
        /// The folders of a submenu; nil for a folder.
        public var submenu: [Entry]?
    }

    /// The stored favorites (the `.smart` sections are built from the system
    /// and left out) in sidebar order; a group among them is a submenu. Each
    /// letter is there once in the whole menu, submenus included.
    public static func entries(from favorites: [Favorite]) -> [Entry] {
        var top: [Favorite] = []
        for favorite in favorites where favorite.kind != .smart {
            top += favorite.kind == .group ? favorite.children ?? [] : [favorite]
        }
        func folders(_ list: [Favorite]) -> [Favorite] {
            list.flatMap { favorite -> [Favorite] in
                if favorite.kind == .path, favorite.path != nil { return [favorite] }
                return favorite.kind == .group ? folders(favorite.children ?? []) : []
            }
        }
        // What is in sight first gets the first letter of its name.
        let ordered = top.filter { $0.kind == .path && $0.path != nil } + top.filter { $0.kind == .group }.flatMap { folders([$0]) }
        let keys = Dictionary(zip(ordered.map(\.id), keys(for: ordered.map(\.localizedName))), uniquingKeysWith: { first, _ in first })
        func entry(_ favorite: Favorite) -> Entry {
            Entry(name: favorite.localizedName, path: favorite.path ?? "", symbol: favorite.symbol, key: keys[favorite.id] ?? nil)
        }
        return top.compactMap { favorite in
            if favorite.kind == .path, favorite.path != nil { return entry(favorite) }
            guard favorite.kind == .group else { return nil }
            return Entry(name: favorite.localizedName, path: "", symbol: favorite.symbol, key: nil, submenu: folders([favorite]).map(entry))
        }
    }

    /// A letter or digit for each name, unique in the list, as the hotlist
    /// gives them; also used by the Locations menus (⌥F1, ⌥F2).
    public static func keys(for names: [String]) -> [String?] {
        var taken = Set<Character>()
        return names.map { name in
            let key = Self.key(for: name, taken: taken)
            if let key { taken.insert(key) }
            return key.map(String.init)
        }
    }

    /// The first letter of the name if it is free, else the next free
    /// letter or digit of the name, else a free digit.
    static func key(for name: String, taken: Set<Character>) -> Character? {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let candidates = folded.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if let free = candidates.first(where: { !taken.contains($0) }) { return free }
        return "1234567890".first { !taken.contains($0) }
    }
}
