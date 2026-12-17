import Foundation

/// File name patterns for Select by Pattern, as in two-pane commanders:
/// `*.jpg; *.png` or `IMG_2024*`. Case is ignored. A pattern without
/// wildcards matches names that contain it.
public struct SelectionPattern: Equatable, Sendable {
    public let patterns: [String]

    public init(_ text: String) {
        patterns = text
            .components(separatedBy: CharacterSet(charactersIn: ";,"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { pattern in
                pattern.contains(where: { "*?[".contains($0) }) ? pattern : "*" + pattern + "*"
            }
    }

    public var isEmpty: Bool { patterns.isEmpty }

    public func matches(_ name: String) -> Bool {
        patterns.contains { pattern in
            fnmatch(pattern, name, FNM_CASEFOLD) == 0
        }
    }
}
