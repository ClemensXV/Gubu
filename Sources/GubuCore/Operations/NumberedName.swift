import Foundation
import UniformTypeIdentifiers

/// Where " 2" or " copy" goes in the name of an item whose name is taken:
/// before a file's extension, but behind a folder's whole name. The dot in
/// "Aurora-1.0" starts no extension; that of "Notes.app" does.
enum NumberedName {
    static func make(from name: String, suffix: String, isFolder: Bool) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, !isFolder || isPackageExtension(ext) else { return name + suffix }
        return (name as NSString).deletingPathExtension + suffix + "." + ext
    }

    /// Whether the item at `url` is a folder now; false when there is none.
    static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// An extension macOS knows for folders: app, framework, photoslibrary …
    private static func isPackageExtension(_ ext: String) -> Bool {
        UTType(filenameExtension: ext, conformingTo: .directory)?.isDeclared == true
    }
}
