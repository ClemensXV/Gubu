import Foundation

/// What a drop does, decided the way Finder decides it.
public enum DropAction: Sendable, Equatable {
    case copy
    case move
    case alias
}

public enum DropRules {
    /// Option+Command makes aliases, Option copies, Command moves. With no
    /// key, items move within one volume and are copied to another one.
    public static func action(
        sources: [URL],
        destination: URL,
        option: Bool,
        command: Bool
    ) -> DropAction {
        if option && command { return .alias }
        if option { return .copy }
        if command { return .move }
        let target = volume(of: destination)
        let allSameVolume = target != nil && sources.allSatisfy { volume(of: $0).map { isEqual($0, target!) } ?? false }
        return allSameVolume ? .move : .copy
    }

    private static func volume(of url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    private static func isEqual(_ lhs: NSObject, _ rhs: NSObject) -> Bool {
        lhs.isEqual(rhs)
    }

    /// Creates Finder aliases ("Name alias") for the sources in `folder`.
    /// Returns the alias files that were made.
    @discardableResult
    public static func makeAliases(for sources: [URL], in folder: URL) throws -> [URL] {
        var made: [URL] = []
        for source in sources {
            let data = try source.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
            let name = String(format: NSLocalizedString("%@ alias", comment: "Name of a new alias file; %@ is the original name"), source.lastPathComponent)
            let target = ArchiveExtractor.uniqueURL(folder.appendingPathComponent(name))
            try URL.writeBookmarkData(data, to: target)
            made.append(target)
        }
        return made
    }
}
