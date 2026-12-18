import Foundation

/// Ranks commands against what was typed into the command palette.
///
/// Every word typed has to be found. A word that stands in the name as
/// typed counts more than the first letters of several words ("nf" for
/// "New Folder"), the start of a word more than its middle, and the
/// command's own name more than the menu it is in.
public enum CommandMatcher {
    /// The score of a command for a query, higher is better, or `nil` if
    /// the command does not match. An empty query matches everything with 0.
    public static func score(query: String, name: String, menu: String = "") -> Int? {
        let words = fold(query).split(separator: " ").map(Array.init)
        guard !words.isEmpty else { return 0 }
        let name = Array(fold(name))
        let menu = Array(fold(menu))
        var total = 0
        for word in words {
            if let score = score(word: word, in: name) {
                total += score
            } else if let score = score(word: word, in: menu) {
                total += score / 4
            } else {
                return nil
            }
        }
        // Of two names that match as well, the shorter is the closer one.
        return total * 100 - min(name.count, 99)
    }

    /// The commands that match, best first; equal scores keep their order.
    public static func rank<Item>(_ items: [Item], query: String, name: (Item) -> String, menu: (Item) -> String) -> [Item] {
        items.enumerated()
            .compactMap { index, item in
                score(query: query, name: name(item), menu: menu(item)).map { (item, $0, index) }
            }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func isWordStart(_ index: Int, in text: [Character]) -> Bool {
        index == 0 || !(text[index - 1].isLetter || text[index - 1].isNumber)
    }

    private static func score(word: [Character], in text: [Character]) -> Int? {
        guard !word.isEmpty, word.count <= text.count else { return nil }
        // The word as typed: best at the start of the name, then at the
        // start of a word, then anywhere.
        var best: Int?
        for start in 0...(text.count - word.count) where Array(text[start..<start + word.count]) == word {
            let score = start == 0 ? 100 : (isWordStart(start, in: text) ? 80 : 50)
            best = max(best ?? 0, score)
            if start == 0 { break }
        }
        if let best { return best + word.count }

        // Its letters as the starts of words, each start followed by as
        // many of the next letters as were typed: "nf" and "nefo" find
        // "New Folder". Letters scattered inside words find nothing, or
        // "new" would find "Network".
        func match(_ wordIndex: Int, from position: Int, after previous: Int) -> Int? {
            guard wordIndex < word.count else { return 0 }
            guard position < text.count else { return nil }
            var best: Int?
            for found in position..<text.count where text[found] == word[wordIndex] {
                let atStart = isWordStart(found, in: text)
                guard atStart || found == previous + 1 else { continue }
                if let rest = match(wordIndex + 1, from: found + 1, after: found) {
                    best = max(best ?? 0, rest + (atStart ? 6 : 3))
                }
            }
            return best
        }
        return match(0, from: 0, after: -2).map { min($0, 45) }
    }
}
