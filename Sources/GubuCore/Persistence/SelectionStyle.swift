import Foundation

/// How the file list selects: as in Finder, where the cursor is the
/// selection, or as in Total Commander, where a cursor moves over files
/// that stay marked.
public enum SelectionStyle: String, CaseIterable, Sendable {
    case finder
    case commander

    public static let storageKey = "Gubu.selectionStyle"

    public static func current(_ defaults: UserDefaults = .standard) -> SelectionStyle {
        defaults.string(forKey: storageKey).flatMap(SelectionStyle.init(rawValue:)) ?? .finder
    }

    public static func setCurrent(_ style: SelectionStyle, _ defaults: UserDefaults = .standard) {
        defaults.set(style.rawValue, forKey: storageKey)
        NotificationCenter.default.post(name: .gubuSelectionStyleDidChange, object: nil)
    }

    public var title: String {
        switch self {
        case .finder: return NSLocalizedString("As in Finder", comment: "Selection style option")
        case .commander: return NSLocalizedString("As in Total Commander", comment: "Selection style option")
        }
    }
}

public extension Notification.Name {
    /// The file lists select in another style from now on.
    static let gubuSelectionStyleDidChange = Notification.Name("Gubu.selectionStyleDidChange")
}
