import AppKit
import HippoCore

/// The Tags submenu: Finder's seven color tags plus any other tags on the
/// selection, each toggled with a click, then Edit Tags… and Remove All Tags.
/// Items use nil targets so they reach the window controller.
@MainActor
public enum TagsMenu {
    public static func makeItem() -> NSMenuItem {
        let menu = NSMenu(title: NSLocalizedString("Tags", comment: "Menu item"))
        menu.delegate = Delegate.shared
        let item = NSMenuItem(title: NSLocalizedString("Tags", comment: "Menu item"), action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// A filled circle in the tag's Finder color (hollow for tags without one).
    public static func swatch(for tag: FileTag) -> NSImage {
        let colors = NSWorkspace.shared.fileLabelColors
        let color = tag.color > 0 && tag.color < colors.count ? colors[tag.color] : NSColor.tertiaryLabelColor
        return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            if tag.color == 0 {
                color.setStroke()
                circle.lineWidth = 1.2
                circle.stroke()
            } else {
                color.setFill()
                circle.fill()
            }
            return true
        }
    }

    /// Display name: Finder's translated name for the standard color tags.
    public static func title(for tag: FileTag) -> String {
        guard FileTags.standard.contains(tag) else { return tag.name }
        let labels = NSWorkspace.shared.fileLabels
        return tag.color < labels.count ? labels[tag.color] : tag.name
    }

    /// Fills the menu each time it opens, so tags already on the selection show up.
    final class Delegate: NSObject, NSMenuDelegate {
        @MainActor static let shared = Delegate()
        /// Supplies the selected files' tags; set by the window controller.
        @MainActor static var selectionTags: () -> [FileTag] = { [] }

        func menuNeedsUpdate(_ menu: NSMenu) {
            MainActor.assumeIsolated {
                menu.removeAllItems()
                var tags = FileTags.standard
                for tag in Self.selectionTags() where !tags.contains(where: { $0.name.caseInsensitiveCompare(tag.name) == .orderedSame }) {
                    tags.append(tag)
                }
                for tag in tags {
                    let item = NSMenuItem(title: TagsMenu.title(for: tag), action: Selector(("toggleTag:")), keyEquivalent: "")
                    item.representedObject = "\(tag.name)\n\(tag.color)"
                    item.image = TagsMenu.swatch(for: tag)
                    menu.addItem(item)
                }
                menu.addItem(.separator())
                let edit = NSMenuItem(title: NSLocalizedString("Add Tag…", comment: "Tags menu item"), action: Selector(("addCustomTag:")), keyEquivalent: "")
                edit.toolTip = NSLocalizedString("Give the selected items a tag with a name of your own", comment: "Tags menu tooltip")
                menu.addItem(edit)
                let remove = NSMenuItem(title: NSLocalizedString("Remove All Tags", comment: "Tags menu item"), action: Selector(("removeAllTags:")), keyEquivalent: "")
                menu.addItem(remove)
            }
        }
    }

    public static func setSelectionTagsProvider(_ provider: @escaping @MainActor () -> [FileTag]) {
        Delegate.selectionTags = provider
    }
}
