import Foundation
import UniformTypeIdentifiers

/// The way the preview area shows a file.
public enum PreviewRenderer: String, Sendable, CaseIterable {
    /// A folder: the treemap prompt, or its treemap.
    case folder
    case svg
    case media
    case image
    case model
    case archive
    case pdf
    /// Quick Look, for documents Gubu has no renderer of its own for
    /// (Office, iWork, fonts, RTF, …).
    case quickLook
    /// Read as text. A local file that turns out not to be text may still
    /// go to Quick Look, if Quick Look has a preview of its own for it
    /// (see `PreviewRouting.quickLookForBinary`).
    case text
}

/// Picks the renderer for a file in the preview area. Gubu's own renderers
/// come first; Quick Look only takes what none of them shows, and only for
/// files on this Mac: files on servers keep their usual preview.
public enum PreviewRouting {
    /// The facts about a file the choice depends on. Kept apart from the
    /// file system, so the choice can be checked without real files.
    public struct Facts: Sendable {
        public var isDirectory: Bool
        /// On a local volume: not SFTP, FTP, WebDAV or a mounted network share.
        public var isLocal: Bool
        /// A format AVFoundation plays.
        public var isMedia: Bool
        /// From the file system when known, else from the extension.
        public var contentType: UTType?

        public init(isDirectory: Bool = false, isLocal: Bool = true, isMedia: Bool = false, contentType: UTType? = nil) {
            self.isDirectory = isDirectory
            self.isLocal = isLocal
            self.isMedia = isMedia
            self.contentType = contentType
        }
    }

    /// Document types Quick Look shows better than any of Gubu's renderers
    /// would (RTF would otherwise show as its source text).
    static let quickLookParents: [UTType] = [.compositeContent, .presentation, .spreadsheet, .font, .rtf, .rtfd, .flatRTFD]
    /// Extensions without a registered type on every Mac.
    static let quickLookExtensions: Set<String> = ["rtfd", "woff", "woff2"]

    /// True for documents that go straight to Quick Look.
    public static func prefersQuickLook(_ url: URL, contentType: UTType? = nil) -> Bool {
        let ext = url.pathExtension.lowercased()
        if quickLookExtensions.contains(ext) { return true }
        guard let type = contentType ?? UTType(filenameExtension: ext) else { return false }
        return quickLookParents.contains { type.conforms(to: $0) }
    }

    public static func renderer(for url: URL, _ facts: Facts) -> PreviewRenderer {
        let ext = url.pathExtension.lowercased()
        let quickLook = facts.isLocal && prefersQuickLook(url, contentType: facts.contentType)
        if facts.isDirectory {
            // Packages such as RTFD or older Pages files are folders on
            // disk but documents to the user.
            return quickLook ? .quickLook : .folder
        }
        if ext == "svg" { return .svg }
        if facts.isMedia { return .media }
        if ImagePreview.isImage(url) { return .image }
        if ModelPreview.isModel(url) { return .model }
        if ArchiveFormat.detect(url) != nil { return .archive }
        if ext == "pdf" { return .pdf }
        return quickLook ? .quickLook : .text
    }

    /// After the text reader found a file is not text: try Quick Look, but
    /// only for local files. Quick Look then still has to show it has a
    /// preview of its own for the type; otherwise the usual message stays.
    public static func quickLookForBinary(isLocal: Bool) -> Bool {
        isLocal
    }

    /// Whether a file URL lies on a local volume (not a network share).
    /// Unknown counts as local, as for a freshly made file.
    public static func isLocal(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey])
        return values?.volumeIsLocal ?? true
    }
}
