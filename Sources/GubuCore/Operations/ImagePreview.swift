import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A downscaled image for the preview area, read with ImageIO so even huge
/// photos load quickly. Covers everything macOS can decode (JPEG, PNG, HEIC,
/// GIF, TIFF, WebP, RAW, …).
public struct ImagePreview: @unchecked Sendable {
    public let image: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let typeName: String?

    public static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image)
    }

    /// Reads the image, scaled so its longer side is at most `maxPixels`
    /// and turned the right way up.
    public static func load(_ url: URL, maxPixels: Int = 2400) -> ImagePreview? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        // Orientations 5–8 are rotated by 90°, so width and height swap.
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int, orientation >= 5 {
            swap(&width, &height)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let typeName = UTType(filenameExtension: url.pathExtension.lowercased())?.localizedDescription
        return ImagePreview(
            image: image,
            pixelWidth: width > 0 ? width : image.width,
            pixelHeight: height > 0 ? height : image.height,
            typeName: typeName
        )
    }
}
