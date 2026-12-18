import AppKit
import QuickLookThumbnailing

/// Thumbnails for the icon view, made by Quick Look as Finder makes them.
///
/// Only local files get one; folders, packages and files on servers keep
/// their type icon. Thumbnails are made in the background and kept per
/// file, modification date and size step, so scrolling back or zooming
/// within a step costs nothing. A file Quick Look has no thumbnail for
/// (plain data, say) is remembered too and keeps its icon.
@MainActor
final class IconThumbnails {
    static let shared = IconThumbnails()

    private struct Key: Hashable {
        let url: URL
        let modified: Date?
        let pixels: Int
    }

    private let cache = NSCache<NSString, NSImage>()
    private var none = Set<Key>()
    private var pending = Set<Key>()

    init() {
        cache.countLimit = 2000
    }

    /// The pixel size asked for: the next power of two at or above what the
    /// tile shows, so zooming does not ask again at every step.
    static func pixels(forPoints points: CGFloat, scale: CGFloat) -> Int {
        let wanted = max(32, Int((points * scale).rounded(.up)))
        var size = 32
        while size < wanted { size *= 2 }
        return size
    }

    static func wantsThumbnail(url: URL, isDirectory: Bool) -> Bool {
        url.isFileURL && !isDirectory
    }

    /// The thumbnail at hand, or nil; when there is none yet, `ready` is
    /// called later on the main thread with the new one.
    func thumbnail(
        for url: URL,
        modified: Date?,
        points: CGFloat,
        scale: CGFloat,
        ready: @escaping @MainActor (NSImage) -> Void
    ) -> NSImage? {
        let key = Key(url: url, modified: modified, pixels: Self.pixels(forPoints: points, scale: scale))
        if let image = cache.object(forKey: cacheName(key)) { return image }
        if none.contains(key) || pending.contains(key) { return nil }
        pending.insert(key)

        let side = CGFloat(key.pixels) / scale
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: side, height: side),
            scale: scale,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let cgImage = representation?.cgImage
            Task { @MainActor in
                self.pending.remove(key)
                guard let cgImage else {
                    self.none.insert(key)
                    return
                }
                let image = NSImage(cgImage: cgImage, size: NSSize(
                    width: CGFloat(cgImage.width) / scale,
                    height: CGFloat(cgImage.height) / scale
                ))
                self.cache.setObject(image, forKey: self.cacheName(key))
                ready(image)
            }
        }
        return nil
    }

    private func cacheName(_ key: Key) -> NSString {
        "\(key.url.path)|\(key.modified?.timeIntervalSinceReferenceDate ?? 0)|\(key.pixels)" as NSString
    }
}
