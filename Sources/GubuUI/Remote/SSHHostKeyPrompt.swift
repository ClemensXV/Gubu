import AppKit
import GubuCore

/// Before the first SFTP connection to a server: show its key fingerprint
/// and connect only after a yes. The password is not sent before that.
@MainActor
public enum SSHHostKeyPrompt {
    /// True when the connection may go ahead.
    public static func confirm(_ connection: RemoteConnection) async -> Bool {
        guard connection.proto == .sftp else { return true }
        let host = connection.host
        let port = connection.port
        let keys = await Task.detached(priority: .userInitiated) { () -> [SSHHostKeys.HostKey]? in
            SSHHostKeys.isKnown(host: host, port: port) ? nil : SSHHostKeys.scan(host: host, port: port)
        }.value
        // Known already, or not reachable for a scan (then sftp reports why:
        // it refuses any server whose key is not known).
        guard let keys, !keys.isEmpty else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(format: NSLocalizedString("“%@” is a new server", comment: "Host key alert title; %@ is the host name"), host)
        let list = keys.map { "\($0.type)  \($0.fingerprint)" }.joined(separator: "\n")
        alert.informativeText = NSLocalizedString("Gubu has not connected to this server before. Compare its fingerprint with the one your provider or administrator gave you. Your password is only sent after you trust it.", comment: "Host key alert text") + "\n\n" + list
        alert.addButton(withTitle: NSLocalizedString("Trust and Connect", comment: "Host key alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            try SSHHostKeys.trust(keys)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }
}
