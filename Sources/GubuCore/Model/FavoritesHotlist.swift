import Foundation

/// The list Go ▸ Favorites… shows, as Total Commander's directory hotlist:
/// every folder among the user's favorites, each with a letter that opens
/// it straight away.
public enum FavoritesHotlist {
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let path: String
        public let symbol: String?
        /// A lowercase letter or digit, unique in the list; `nil` once all
        /// of them are taken.
        public let key: String?
    }

    /// The folders of the stored favorites (the `.smart` sections are built
    /// from the system and left out), groups flattened, in sidebar order.
    public static func entries(from favorites: [Favorite]) -> [Entry] {
        var folders: [Favorite] = []
        func collect(_ list: [Favorite]) {
            for favorite in list where favorite.kind != .smart {
                if favorite.kind == .path, favorite.path != nil {
                    folders.append(favorite)
                }
                collect(favorite.children ?? [])
            }
        }
        collect(favorites)

        var taken = Set<Character>()
        return folders.map { favorite in
            let name = favorite.localizedName
            let key = Self.key(for: name, taken: taken)
            if let key { taken.insert(key) }
            return Entry(name: name, path: favorite.path!, symbol: favorite.symbol, key: key.map(String.init))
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
