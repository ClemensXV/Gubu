import Foundation

/// Where View as Text shows a file: in its own window, or in the preview
/// area at the bottom of the active pane.
public enum ViewerPlacement: String, CaseIterable, Sendable {
    case window
    case pane

    public static let storageKey = "Hippo.viewer.placement"

    public static func current(_ defaults: UserDefaults = .standard) -> ViewerPlacement {
        defaults.string(forKey: storageKey).flatMap(ViewerPlacement.init(rawValue:)) ?? .window
    }

    public static func setCurrent(_ placement: ViewerPlacement, _ defaults: UserDefaults = .standard) {
        defaults.set(placement.rawValue, forKey: storageKey)
    }

    public var title: String {
        switch self {
        case .window: return NSLocalizedString("In a Window", comment: "Viewer placement option")
        case .pane: return NSLocalizedString("In the Pane's Preview Area", comment: "Viewer placement option")
        }
    }
}
