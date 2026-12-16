import Foundation

/// Where Compare Files shows two files: side by side in the two preview
/// areas at the bottom of the panes, or in its own window.
public enum ComparePlacement: String, CaseIterable, Sendable {
    case previewAreas
    case window

    public static let storageKey = "Hippo.compare.placement"

    public static func current(_ defaults: UserDefaults = .standard) -> ComparePlacement {
        defaults.string(forKey: storageKey).flatMap(ComparePlacement.init(rawValue:)) ?? .previewAreas
    }

    public static func setCurrent(_ placement: ComparePlacement, _ defaults: UserDefaults = .standard) {
        defaults.set(placement.rawValue, forKey: storageKey)
    }

    public var title: String {
        switch self {
        case .previewAreas: return NSLocalizedString("In the Preview Areas", comment: "Compare placement option")
        case .window: return NSLocalizedString("In a Window", comment: "Viewer placement option")
        }
    }
}
