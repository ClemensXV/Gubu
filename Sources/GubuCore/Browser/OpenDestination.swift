import Foundation

/// Where a folder opens when it is opened with keys held: the same rule
/// for a double-click in the list, a sidebar row, a folder of the path bar
/// and the Back, Forward and Enclosing Folder buttons.
///
/// Which key leads where is a setting (`OpenKeyRules`).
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
    public static func from(command: Bool, option: Bool, rules: OpenKeyRules = .standard) -> OpenDestination {
        switch (command, option) {
        case (false, false): return .here
        case (true, false): return rules.command
        case (false, true): return rules.option
        case (true, true): return rules.both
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

/// Where ⌘, ⌥ and ⌥⌘ open a folder. `.here` for a key means the key does
/// nothing special.
public struct OpenKeyRules: Equatable, Sendable {
    public var command: OpenDestination
    public var option: OpenDestination
    public var both: OpenDestination

    public init(command: OpenDestination, option: OpenDestination, both: OpenDestination) {
        self.command = command
        self.option = option
        self.both = both
    }

    /// ⌘ opens a new tab in the other pane: as a ⌘-click in a browser, the
    /// list clicked in stays as it is and the folder opens beside it. ⌥
    /// opens in the other pane's current tab, the side the commanders' ⌥
    /// key points to; both together open a new tab on this side.
    public static let standard = OpenKeyRules(command: .newTabInOtherPane, option: .otherPane, both: .newTab)
}

public extension Notification.Name {
    /// Posted by `OpenKeyRulesStore` when a key gets another destination,
    /// so tooltips that name the keys follow.
    static let gubuOpenKeyRulesDidChange = Notification.Name("Gubu.openKeyRulesDidChange")
}

/// Remembers the rules in `UserDefaults`, one entry per key; a key left at
/// its standard destination has no entry.
@MainActor
public final class OpenKeyRulesStore {
    public static let shared = OpenKeyRulesStore()

    /// The three keys, in the order the settings list them.
    public enum Key: String, CaseIterable, Sendable {
        case command, option, both
    }

    public private(set) var current: OpenKeyRules

    private let defaults: UserDefaults
    private let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "Gubu.openKeys.") {
        self.defaults = defaults
        self.prefix = prefix
        func stored(_ key: Key, _ standard: OpenDestination) -> OpenDestination {
            defaults.string(forKey: prefix + key.rawValue).flatMap(OpenDestination.init(rawValue:)) ?? standard
        }
        let standard = OpenKeyRules.standard
        current = OpenKeyRules(command: stored(.command, standard.command),
                               option: stored(.option, standard.option),
                               both: stored(.both, standard.both))
    }

    public func destination(for key: Key) -> OpenDestination {
        switch key {
        case .command: return current.command
        case .option: return current.option
        case .both: return current.both
        }
    }

    public func set(_ destination: OpenDestination, for key: Key) {
        guard destination != self.destination(for: key) else { return }
        let standard: OpenDestination
        switch key {
        case .command: current.command = destination; standard = OpenKeyRules.standard.command
        case .option: current.option = destination; standard = OpenKeyRules.standard.option
        case .both: current.both = destination; standard = OpenKeyRules.standard.both
        }
        if destination == standard {
            defaults.removeObject(forKey: prefix + key.rawValue)
        } else {
            defaults.set(destination.rawValue, forKey: prefix + key.rawValue)
        }
        NotificationCenter.default.post(name: .gubuOpenKeyRulesDidChange, object: self)
    }
}
