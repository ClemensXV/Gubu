import CryptoKit
import Foundation

/// File checksums, computed on demand for Get Info.
public enum ChecksumAlgorithm: String, CaseIterable, Sendable {
    case md5 = "MD5"
    case sha1 = "SHA-1"
    case sha256 = "SHA-256"
    case sha512 = "SHA-512"

    /// Length of the hex digest, to recognize a pasted checksum.
    public var hexLength: Int {
        switch self {
        case .md5: return 32
        case .sha1: return 40
        case .sha256: return 64
        case .sha512: return 128
        }
    }
}

public enum Checksum {
    /// The hex digest of the file at `url`, read in chunks so large files
    /// don't fill memory. Throws `CancellationError` when the task is cancelled.
    public static func compute(_ algorithm: ChecksumAlgorithm, of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        switch algorithm {
        case .md5: return try digest(Insecure.MD5(), handle)
        case .sha1: return try digest(Insecure.SHA1(), handle)
        case .sha256: return try digest(SHA256(), handle)
        case .sha512: return try digest(SHA512(), handle)
        }
    }

    private static func digest<H: HashFunction>(_ hasher: H, _ handle: FileHandle) throws -> String {
        var hasher = hasher
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Whether `text` (a pasted checksum, maybe with spaces or a file name
    /// after it, as in `shasum` output) is `digest`.
    public static func matches(_ text: String, digest: String) -> Bool {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        return !first.isEmpty && first.caseInsensitiveCompare(digest) == .orderedSame
    }
}
