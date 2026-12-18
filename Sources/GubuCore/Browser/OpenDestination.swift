import Foundation

/// Where a folder opens when it is opened with keys held: the same rule
/// for a double-click in the list, a sidebar row, a folder of the path bar
/// and the Back, Forward and Enclosing Folder buttons.
///
/// ⌘ opens a new tab in the other pane: as a ⌘-click in a browser, the
/// list clicked in stays as it is and the folder opens beside it. ⌥ opens
/// in the other pane's current tab, the side the commanders' ⌥ key points
/// to; both together open a new tab on this side.
public enum OpenDestination: String, Equatable, Sendable, CaseIterable {
    /// Where it was clicked: the pane goes there.
    case here
    /// A new tab on the same side.
    case newTab
    /// The other pane's current tab goes there.
    case otherPane
    /// A new tab on the other side.
    case newTabInOtherPane

    /// The destination for the keys held. ⇧ and ⌃ do not count: ⇧ extends
    /// the selection and ⌃-click is a right-click.
    public static func from(command: Bool, option: Bool) -> OpenDestination {
        switch (command, option) {
        case (false, false): return .here
        case (true, false): return .newTabInOtherPane
        case (false, true): return .otherPane
        case (true, true): return .newTab
        }
    }

    /// In Single Pane mode there is no other pane to open in, so ⌥ opens
    /// here and ⌘ a new tab here, rather than doing nothing.
    public func resolved(hasOtherPane: Bool) -> OpenDestination {
        guard !hasOtherPane else { return self }
        switch self {
        case .here, .otherPane: return .here
        case .newTab, .newTabInOtherPane: return .newTab
        }
    }

    /// Whether the folder opens on the other side.
    public var isOtherPane: Bool { self == .otherPane || self == .newTabInOtherPane }
    /// Whether the folder gets a tab of its own.
    public var isNewTab: Bool { self == .newTab || self == .newTabInOtherPane }
}
