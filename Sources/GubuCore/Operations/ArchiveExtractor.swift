import Foundation

/// Unpacks whole archives: zip through ditto (which handles Mac metadata),
/// everything else (tar.*, 7z, rar, xz, iso, …) through bsdtar.
/// Unpacking happens in a hidden staging folder first, so a failed or
/// cancelled extraction leaves nothing half-done behind, and nothing that
/// already exists is overwritten.
public enum ArchiveExtractor {
    /// The archive name without its archive extensions ("site.tar.gz" → "site").
    public static func baseName(of archive: URL) -> String {
        let name = archive.lastPathComponent
        let lower = name.lowercased()
        for ext in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz", ".tar.lzma"] where lower.hasSuffix(ext) {
            return String(name.dropLast(ext.count))
        }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }

    /// Unpacks next to the archive. A single top-level item comes out as it
    /// is; several items get a folder named after the archive.
    /// Returns the item that was created.
    @discardableResult
    public static func extractHere(_ archive: URL, in folder: URL? = nil) throws -> URL {
        let parent = folder ?? archive.deletingLastPathComponent()
        let staging = try unpackToStaging(archive, in: parent)
        let manager = FileManager.default
        let contents = try manager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
        if contents.count == 1, let only = contents.first {
            let target = uniqueURL(parent.appendingPathComponent(only.lastPathComponent), isFolder: NumberedName.isFolder(only))
            try manager.moveItem(at: only, to: target)
            try? manager.removeItem(at: staging)
            return target
        }
        let target = uniqueURL(parent.appendingPathComponent(baseName(of: archive)), isFolder: true)
        try manager.moveItem(at: staging, to: target)
        return target
    }

    /// Unpacks into `folder`, creating it. If it already exists the archive
    /// is unpacked into it, but existing files are never replaced: clashing
    /// items get a numbered name.
    @discardableResult
    public static func extract(_ archive: URL, into folder: URL) throws -> URL {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        if !manager.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            let staging = try unpackToStaging(archive, in: folder.deletingLastPathComponent())
            try manager.moveItem(at: staging, to: folder)
            return folder
        }
        guard isDirectory.boolValue else { throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: folder.path]) }
        let staging = try unpackToStaging(archive, in: folder)
        defer { try? manager.removeItem(at: staging) }
        for item in try manager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
            try manager.moveItem(at: item, to: uniqueURL(folder.appendingPathComponent(item.lastPathComponent), isFolder: NumberedName.isFolder(item)))
        }
        return folder
    }

    private static func unpackToStaging(_ archive: URL, in parent: URL) throws -> URL {
        let manager = FileManager.default
        let staging = parent.appendingPathComponent(".gubu-extract-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            if archive.pathExtension.lowercased() == "zip" {
                try run("/usr/bin/ditto", ["-x", "-k", archive.path, staging.path])
            } else {
                try run("/usr/bin/tar", ["-x", "-f", archive.path, "-C", staging.path])
            }
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
        return staging
    }

    /// `name`, or "name 2", "name 3", … when that is taken.
    /// `isFolder` is about the item that gets the name.
    public static func uniqueURL(_ url: URL, isFolder: Bool) -> URL {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return url }
        let parent = url.deletingLastPathComponent()
        var number = 2
        while true {
            let name = NumberedName.make(from: url.lastPathComponent, suffix: " \(number)", isFolder: isFolder)
            let candidate = parent.appendingPathComponent(name)
            if !manager.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ArchiveError.toolFailed(error.localizedDescription)
        }
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ArchiveError.toolFailed(message.isEmpty ? "exit \(process.terminationStatus)" : message)
        }
    }
}
