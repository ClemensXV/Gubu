import AppKit

/// Shared helpers for the "Open With" menus (menu bar and context menu).
@MainActor
public enum OpenWithMenu {
    /// Applications that can open `url`, sorted by display name.
    public static func applications(for url: URL) -> [URL] {
        NSWorkspace.shared
            .urlsForApplications(toOpen: url)
            .filter { $0.pathExtension == "app" }
            .sorted {
                displayName(for: $0).localizedCaseInsensitiveCompare(displayName(for: $1)) == .orderedAscending
            }
    }

    public static func displayName(for application: URL) -> String {
        application.deletingPathExtension().lastPathComponent
    }

    /// The submenu that makes its application the one the file always
    /// opens with, told apart by this identifier where the menu is filled.
    public static let alwaysIdentifier = NSUserInterfaceItemIdentifier("alwaysOpenWith")

    /// Makes `application` the one this file opens with from now on (this
    /// file only, as Finder's Always Open With), then opens it. Says so if
    /// macOS refuses.
    public static func alwaysOpen(_ url: URL, with application: URL) {
        NSWorkspace.shared.setDefaultApplication(at: application, toOpenFileAt: url) { error in
            DispatchQueue.main.async {
                if let error {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = String(
                        format: NSLocalizedString("“%1$@” could not be set to always open with %2$@.", comment: "Alert title; file name, application name"),
                        url.lastPathComponent, displayName(for: application)
                    )
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                    return
                }
                open(url, with: application)
            }
        }
    }

    /// Opens one file (or folder) with an explicit application.
    public static func open(_ url: URL, with application: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration)
    }
}
