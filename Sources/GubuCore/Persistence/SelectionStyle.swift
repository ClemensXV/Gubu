import Foundation

/// How the file list selects: as in Finder, where the cursor is the
/// selection, or as in Total Commander, where a cursor moves over files
/// that stay marked. That one comes with either of Total Commander's mouse
/// modes: the right button marks, or the left one as in Windows.
public enum SelectionStyle: String, CaseIterable, Sendable {
    case finder
    /// The right button marks; clicks with the left one keep the marks.
    case commander
    /// The left button marks, by a frame or with ⌘ and ⇧; a plain click
    /// takes all marks away.
    case commanderLeft

    /// Cursor and marks are two things, whichever button marks.
    public var isCommander: Bool { self != .finder }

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
        case .commander: return NSLocalizedString("As in Total Commander, right mouse button", comment: "Selection style option: the right button marks files")
        case .commanderLeft: return NSLocalizedString("As in Total Commander, left mouse button", comment: "Selection style option: the left button marks files")
        }
    }
}

public extension Notification.Name {
    /// The file lists select in another style from now on.
    static let gubuSelectionStyleDidChange = Notification.Name("Gubu.selectionStyleDidChange")
}
