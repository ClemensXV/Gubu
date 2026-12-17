import AppKit
import GubuUI

/// Quitting (or closing the window) in the middle of a copy or move: say so
/// and let the user choose what happens to the transfers.
@MainActor
enum QuitGuard {
    /// True when the app may quit right away. False when the user wants to
    /// stay, or when the quit follows by itself once the transfers have
    /// finished or have been cancelled and cleaned up.
    static func mayQuitNow() -> Bool {
        let queue = TransferQueue.shared
        let count = queue.openCount
        guard count > 0 else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Transfers are still running", comment: "Quit alert title")
        let lead = count == 1
            ? NSLocalizedString("This is not a good moment to quit: one transfer has not finished.", comment: "Quit alert text")
            : String(format: NSLocalizedString("This is not a good moment to quit: %ld transfers have not finished.", comment: "Quit alert text; argument is a count"), count)
        alert.informativeText = lead + "\n\n" + NSLocalizedString("“Cancel and Quit” keeps what has already been transferred and drops what is unfinished; the originals of that stay untouched.", comment: "Quit alert explanation")
        alert.addButton(withTitle: NSLocalizedString("Don’t Quit", comment: "Quit alert button"))
        alert.addButton(withTitle: NSLocalizedString("Quit When Done", comment: "Quit alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel and Quit", comment: "Quit alert button"))

        switch alert.runModal() {
        case .alertSecondButtonReturn:
            queue.onAllClosed = { NSApp.terminate(nil) }
        case .alertThirdButtonReturn:
            queue.onAllClosed = { NSApp.terminate(nil) }
            queue.cancelAllForQuit()
        default:
            queue.onAllClosed = nil
        }
        // The transfers may have ended while the question was open.
        if queue.openCount == 0, queue.onAllClosed != nil {
            queue.onAllClosed = nil
            return true
        }
        return false
    }
}
