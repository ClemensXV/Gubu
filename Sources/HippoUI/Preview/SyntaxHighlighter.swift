import AppKit
import Highlightr

/// Syntax colors for code in the preview, through Highlightr (highlight.js
/// in JavaScriptCore). One engine on its own queue, since a JavaScript
/// context must not be used from two threads at once.
final class SyntaxHighlighter: @unchecked Sendable {
    static let shared = SyntaxHighlighter()

    /// Larger files stay plain: coloring them would take too long.
    static let maxBytes = 1_000_000

    private let queue = DispatchQueue(label: "dev.hippo.syntax", qos: .userInitiated)
    private var engine: Highlightr?
    private var theme = ""
    private var cachedLanguages: [String]?

    /// highlight.js language names for file extensions and names it does not
    /// resolve by itself.
    private static let byExtension: [String: String] = [
        "py": "python", "pyw": "python", "js": "javascript", "mjs": "javascript", "cjs": "javascript",
        "jsx": "javascript", "ts": "typescript", "tsx": "typescript", "mts": "typescript", "rb": "ruby",
        "rs": "rust", "h": "c", "c": "c", "cc": "cpp", "cpp": "cpp", "cxx": "cpp", "hpp": "cpp", "hh": "cpp",
        "m": "objectivec", "mm": "objectivec", "kt": "kotlin", "kts": "kotlin", "sh": "bash", "zsh": "bash",
        "command": "bash", "yml": "yaml", "toml": "ini", "cfg": "ini", "conf": "ini", "properties": "properties",
        "htm": "xml", "html": "xml", "xhtml": "xml", "vue": "xml", "plist": "xml", "svg": "xml", "storyboard": "xml",
        "xib": "xml", "cs": "csharp", "pl": "perl", "pm": "perl", "ex": "elixir", "exs": "elixir", "erl": "erlang",
        "hs": "haskell", "clj": "clojure", "ps1": "powershell", "bat": "dos", "cmd": "dos", "patch": "diff",
        "tex": "latex", "proto": "protobuf", "gql": "graphql", "jsonc": "json", "geojson": "json",
        "ino": "arduino", "gcode": "gcode", "nc": "gcode", "scad": "c", "v": "verilog", "sv": "verilog", "vhd": "vhdl"
    ]
    private static let byName: [String: String] = [
        "dockerfile": "dockerfile", "makefile": "makefile", "gnumakefile": "makefile", "cmakelists.txt": "cmake",
        "podfile": "ruby", "gemfile": "ruby", "rakefile": "ruby", "package.swift": "swift", ".zshrc": "bash",
        ".bashrc": "bash", ".bash_profile": "bash", ".profile": "bash", ".gitconfig": "ini", ".editorconfig": "ini"
    ]

    /// Every language highlight.js knows, sorted.
    func languages() -> [String] {
        queue.sync {
            if let cachedLanguages { return cachedLanguages }
            let list = (makeEngine()?.supportedLanguages() ?? []).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            cachedLanguages = list
            return list
        }
    }

    /// The language a file is written in, judged by its name; nil for plain text.
    func language(for url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        let guess = Self.byName[name] ?? Self.byExtension[ext] ?? (ext.isEmpty ? nil : ext)
        guard let guess else { return nil }
        return languages().contains(guess) ? guess : nil
    }

    /// Colors `text` as `language`; the result holds (range, color) runs for
    /// the same text, or nil when highlighting failed.
    func colors(for text: String, language: String, dark: Bool, completion: @escaping @MainActor ([(NSRange, NSColor)]?) -> Void) {
        queue.async { [self] in
            var runs: [(NSRange, NSColor)]?
            if let engine = makeEngine() {
                let wanted = dark ? "atom-one-dark" : "atom-one-light"
                if theme != wanted, engine.setTheme(to: wanted) { theme = wanted }
                if let result = engine.highlight(text, as: language),
                   result.length == (text as NSString).length {
                    var found: [(NSRange, NSColor)] = []
                    result.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: result.length)) { value, range, _ in
                        if let color = value as? NSColor { found.append((range, color)) }
                    }
                    runs = found
                }
            }
            let finished = runs
            DispatchQueue.main.async { completion(finished) }
        }
    }

    private func makeEngine() -> Highlightr? {
        if engine == nil {
            engine = Highlightr()
            engine?.ignoreIllegals = true
        }
        return engine
    }
}
