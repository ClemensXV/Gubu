import Foundation
import UniformTypeIdentifiers

/// Immutable snapshot of a filesystem entry.
///
/// `FileItem` is a value type on purpose: the browser can hand it across
/// concurrency domains (listing happens off the main thread) without sharing
/// mutable state. The tree/list wiring lives in `BrowserNode`.
public struct FileItem: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let isHidden: Bool
    public let isPackage: Bool
    public let isAlias: Bool
    /// Logical size in bytes. `nil` for entries the provider could not stat.
    public let size: Int64?
    public let modified: Date?
    public let created: Date?
    /// When the item was put into its folder (local files only).
    public let added: Date?
    public let contentTypeIdentifier: String?
    public let permissions: String?
    public let owner: String?
    /// Finder tags, read for local files.
    public let tags: [FileTag]
    /// Only a placeholder is on this Mac; the content is in iCloud or another
    /// cloud service until it is downloaded.
    public let isCloudOnly: Bool

    public var id: URL { url }

    public init(
        url: URL,
        name: String,
        isDirectory: Bool,
        isSymlink: Bool = false,
        isHidden: Bool = false,
        isPackage: Bool = false,
        isAlias: Bool = false,
        size: Int64? = nil,
        modified: Date? = nil,
        created: Date? = nil,
        added: Date? = nil,
        contentTypeIdentifier: String? = nil,
        permissions: String? = nil,
        owner: String? = nil,
        tags: [FileTag] = [],
        isCloudOnly: Bool = false
    ) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.isHidden = isHidden
        self.isPackage = isPackage
        self.isAlias = isAlias
        self.size = size
        self.modified = modified
        self.created = created
        self.added = added
        self.contentTypeIdentifier = contentTypeIdentifier
        self.permissions = permissions
        self.owner = owner
        self.tags = tags
        self.isCloudOnly = isCloudOnly
    }

    /// A directory the browser may descend into. Packages (`.app`, bundles)
    /// are treated as files in the list, matching Finder defaults.
    public var isBrowsableDirectory: Bool { isDirectory && !isPackage }

    /// Human readable kind, e.g. `Folder`, `PNG image`, `Plain text`.
    public var kind: String {
        if isDirectory {
            return isPackage
                ? NSLocalizedString("Package", comment: "File kind")
                : NSLocalizedString("Folder", comment: "File kind")
        }
        if isSymlink { return NSLocalizedString("Alias", comment: "File kind") }
        guard let id = contentTypeIdentifier else { return NSLocalizedString("Document", comment: "File kind") }
        if let label = FileItem.kindLabels[id] { return label }
        // Anything else: the system's name for the type ("STL 3D model"),
        // or "STL file" for types the system only knows as dynamic ids.
        if let type = UTType(id), !id.hasPrefix("dyn."), let description = type.localizedDescription, !description.isEmpty {
            return description
        }
        let ext = url.pathExtension
        return ext.isEmpty
            ? NSLocalizedString("Document", comment: "File kind")
            : String(format: NSLocalizedString("%@ file", comment: "File kind for an unknown type; %@ is the extension in capitals"), ext.uppercased())
    }

    private static let kindLabels: [String: String] = [
        "public.png": NSLocalizedString("PNG image", comment: "File kind"),
        "public.jpeg": NSLocalizedString("JPEG image", comment: "File kind"),
        "public.tiff": NSLocalizedString("TIFF image", comment: "File kind"),
        "public.heic": NSLocalizedString("HEIC image", comment: "File kind"),
        "com.compuserve.gif": NSLocalizedString("GIF image", comment: "File kind"),
        "public.svg-image": NSLocalizedString("SVG image", comment: "File kind"),
        "public.plain-text": NSLocalizedString("Plain text", comment: "File kind"),
        "public.rtf": NSLocalizedString("Rich text", comment: "File kind"),
        "public.html": NSLocalizedString("HTML document", comment: "File kind"),
        "public.json": NSLocalizedString("JSON document", comment: "File kind"),
        "public.xml": NSLocalizedString("XML document", comment: "File kind"),
        "public.source-code": NSLocalizedString("Source code", comment: "File kind"),
        "net.daringfireball.markdown": NSLocalizedString("Markdown", comment: "File kind"),
        "public.c-source": NSLocalizedString("Source code", comment: "File kind"),
        "public.objective-c-source": NSLocalizedString("Source code", comment: "File kind"),
        "public.swift-source": NSLocalizedString("Swift source", comment: "File kind"),
        "public.shell-script": NSLocalizedString("Shell script", comment: "File kind"),
        "com.apple.property-list": NSLocalizedString("Property list", comment: "File kind"),
        "public.movie": NSLocalizedString("Movie", comment: "File kind"),
        "public.audio": NSLocalizedString("Audio", comment: "File kind"),
        "com.adobe.pdf": NSLocalizedString("PDF document", comment: "File kind"),
        "public.zip-archive": NSLocalizedString("ZIP archive", comment: "File kind"),
        "com.apple.bundle": NSLocalizedString("Bundle", comment: "File kind"),
        "public.executable": NSLocalizedString("Unix executable", comment: "File kind"),
        "public.unix-executable": NSLocalizedString("Unix executable", comment: "File kind"),
        "com.apple.application-bundle": NSLocalizedString("Application", comment: "File kind"),
        "public.folder": NSLocalizedString("Folder", comment: "File kind")
    ]
}
