import CryptoKit
import Foundation

/// The host keys of SSH servers: is a server already known, what keys does
/// it present, and remembering them once the user has confirmed the
/// fingerprint. Uses the system's `ssh-keygen` and `ssh-keyscan`, and the
/// same `~/.ssh/known_hosts` that `ssh` and `sftp` read.
public enum SSHHostKeys {
    /// One public key a server presented.
    public struct HostKey: Sendable, Equatable {
        /// The line as it goes into `known_hosts`.
        public let line: String
        /// "ED25519", "ECDSA", "RSA", …
        public let type: String
        /// "SHA256:…", as `ssh` prints it.
        public let fingerprint: String
    }

    public static var defaultKnownHosts: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh/known_hosts")
    }

    /// The name a server has in `known_hosts`: the host, or "[host]:port"
    /// for any port but 22.
    public static func knownHostsName(host: String, port: Int) -> String {
        port == 22 ? host : "[\(host)]:\(port)"
    }

    /// True when `known_hosts` already has a key for the server.
    public static func isKnown(host: String, port: Int, in file: URL = defaultKnownHosts) -> Bool {
        guard !host.isEmpty, !host.hasPrefix("-"), FileManager.default.fileExists(atPath: file.path) else { return false }
        let result = run("/usr/bin/ssh-keygen", ["-F", knownHostsName(host: host, port: port), "-f", file.path])
        return result?.status == 0
    }

    /// Asks the server for its public keys. Empty when it cannot be reached
    /// (or the name is an alias only `ssh` itself can resolve).
    public static func scan(host: String, port: Int) -> [HostKey] {
        guard !host.isEmpty, !host.hasPrefix("-") else { return [] }
        let result = run("/usr/bin/ssh-keyscan", ["-T", "10", "-p", String(port), "-t", "ed25519,ecdsa,rsa", "--", host])
        return parse(scanOutput: result?.output ?? "")
    }

    /// Reads `ssh-keyscan` output: one "name type base64key" line per key.
    public static func parse(scanOutput: String) -> [HostKey] {
        scanOutput.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count == 3, let blob = Data(base64Encoded: String(fields[2])) else { return nil }
            let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
                .trimmingCharacters(in: CharacterSet(charactersIn: "="))
            return HostKey(line: fields.joined(separator: " "), type: typeName(String(fields[1])), fingerprint: "SHA256:" + digest)
        }
    }

    /// Remembers the keys, as `ssh` does after a "yes" to its own question.
    public static func trust(_ keys: [HostKey], in file: URL = defaultKnownHosts) throws {
        guard !keys.isEmpty else { return }
        let manager = FileManager.default
        let folder = file.deletingLastPathComponent()
        if !manager.fileExists(atPath: folder.path) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Appended in place, so the file keeps its owner-only permissions
        // and nothing already in it is rewritten.
        var addition = keys.map(\.line).joined(separator: "\n") + "\n"
        if !manager.fileExists(atPath: file.path) {
            guard manager.createFile(atPath: file.path, contents: Data(addition.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
            return
        }
        let existing = try Data(contentsOf: file)
        if let last = existing.last, last != UInt8(ascii: "\n") { addition = "\n" + addition }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(addition.utf8))
    }

    private static func typeName(_ algorithm: String) -> String {
        if algorithm == "ssh-ed25519" { return "ED25519" }
        if algorithm == "ssh-rsa" { return "RSA" }
        if algorithm.hasPrefix("ecdsa-") { return "ECDSA" }
        return algorithm
    }

    private static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
