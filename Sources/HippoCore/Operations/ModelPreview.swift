import Foundation
import ModelIO

/// Facts about a 3D model for the preview's status line: its size and how
/// many triangles it has. Read with ModelIO, which handles STL, OBJ, PLY
/// and USD/USDZ.
public struct ModelInfo: Sendable, Equatable {
    /// Width, depth and height in the file's units (millimetres for STL).
    public let size: SIMD3<Float>
    public let triangles: Int
}

public enum ModelPreview {
    public static let extensions: Set<String> = ["stl", "obj", "ply", "usd", "usda", "usdc", "usdz"]

    public static func isModel(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return extensions.contains(ext) && MDLAsset.canImportFileExtension(ext)
    }

    public static func info(of asset: MDLAsset) -> ModelInfo {
        let bounds = asset.boundingBox
        var triangles = 0
        func count(_ object: MDLObject) {
            if let mesh = object as? MDLMesh {
                for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
                    switch submesh.geometryType {
                    case .triangles: triangles += submesh.indexCount / 3
                    case .triangleStrips: triangles += max(submesh.indexCount - 2, 0)
                    default: break
                    }
                }
            }
            object.children.objects.forEach(count)
        }
        for index in 0..<asset.count {
            if let object = asset.object(at: index) as MDLObject? { count(object) }
        }
        let size = bounds.maxBounds - bounds.minBounds
        return ModelInfo(size: SIMD3(max(size.x, 0), max(size.y, 0), max(size.z, 0)), triangles: triangles)
    }
}
