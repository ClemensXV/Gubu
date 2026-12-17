import Foundation

/// Sort keys exposed by the browser. Mirrors a useful subset of common
/// file-manager
/// column registry; more keys can be added without touching the UI.
public enum SortKey: String, Codable, CaseIterable, Sendable {
    case name
    case kind
    case size
    case modified
    case created
    case added

    public var title: String {
        switch self {
        case .name: return NSLocalizedString("Name", comment: "Sort key / column title")
        case .kind: return NSLocalizedString("Kind", comment: "Sort key / column title")
        case .size: return NSLocalizedString("Size", comment: "Sort key / column title")
        case .modified: return NSLocalizedString("Date Modified", comment: "Sort key / column title")
        case .created: return NSLocalizedString("Date Created", comment: "Sort key / column title")
        case .added: return NSLocalizedString("Date Added", comment: "Sort key / column title")
        }
    }
}

/// How a directory listing is sorted.
public struct SortDescriptor: Codable, Equatable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(key: SortKey = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.key = key
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }

    public static let `default` = SortDescriptor()
}

/// How a directory listing is grouped.
public enum GroupKey: String, Codable, CaseIterable, Sendable {
    case none
    case kind
    case name

    public var title: String {
        switch self {
        case .none: return NSLocalizedString("None", comment: "Group by: no grouping")
        case .kind: return NSLocalizedString("Kind", comment: "Sort key / column title")
        case .name: return NSLocalizedString("Name", comment: "Sort key / column title")
        }
    }
}
