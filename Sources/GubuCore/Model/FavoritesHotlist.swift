import Foundation

/// The list Go ▸ Favorites… shows, as Total Commander's directory hotlist:
/// every folder among the user's favorites and their submenus, each with
/// the first letter of its name.
public enum FavoritesHotlist {
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let path: String
        public let symbol: String?
        /// A lowercase letter or digit. Several can have the same: typed
        /// again, it goes to the next one.
        public let key: String?
        /// The folders of a submenu; nil for a folder.
        public var submenu: [Entry]?
    }

    /// The stored favorites (the `.smart` sections are built from the system
    /// and left out) in sidebar order; a group among them is a submenu, with
    /// letters of its own.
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
        func entries(_ list: [Favorite]) -> [Entry] {
            zip(list, keys(for: list.map(\.localizedName))).map { favorite, key in
                Entry(name: favorite.localizedName, path: favorite.path ?? "", symbol: favorite.symbol, key: key,
                      submenu: favorite.kind == .group ? entries(folders([favorite])) : nil)
            }
        }
        return entries(top.filter { $0.kind == .group || $0.kind == .path && $0.path != nil })
    }

    /// The first letter or digit of each name; a name without any gets a
    /// free digit. Also used by the Locations menus (⌥F1, ⌥F2).
    public static func keys(for names: [String]) -> [String?] {
        let letters = names.map(letter(in:))
        var taken = Set(letters.compactMap { $0 })
        return letters.map { letter in
            if let letter { return letter }
            let digit = "1234567890".map(String.init).first { !taken.contains($0) }
            if let digit { taken.insert(digit) }
            return digit
        }
    }

    /// The first letter or digit of a name or of a key typed, as it is
    /// compared: lowercase and without accents.
    public static func letter(in name: String) -> String? {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .first { $0.isASCII && ($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// Where a letter goes among the items that have it (`matches`, in
    /// order): to the one after the item lit if that has it too, around at
    /// the end, else to the first. In a menu just opened (`isFresh`) the
    /// item lit counts as not reached yet.
    public static func next(in matches: [Int], after lit: Int?, isFresh: Bool = false) -> Int? {
        guard let lit, let place = matches.firstIndex(of: lit) else { return matches.first }
        if isFresh { return lit }
        return matches[(place + 1) % matches.count]
    }
}
