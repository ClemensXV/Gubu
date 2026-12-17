import Foundation
import GubuCore

/// Decides when copies and moves may start. By default every transfer starts
/// at once (in parallel). With "one after another" switched on, all transfers
/// of both panes share one queue: a new one waits until the running ones are
/// done, so two transfers never write to the disks at the same time.
@MainActor
public final class TransferQueue {
    public static let shared = TransferQueue()
    public static let modeDidChange = Notification.Name("Gubu.TransferQueue.modeDidChange")
    private static let defaultsKey = "Gubu.transfersOneAfterAnother"

    private var running: Set<ObjectIdentifier> = []
    private var waiting: [(token: CancellationToken, resume: CheckedContinuation<Void, Never>)] = []

    /// True: one transfer at a time. False (default): all at once.
    public var isSequential: Bool {
        get { UserDefaults.standard.bool(forKey: Self.defaultsKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.defaultsKey)
            NotificationCenter.default.post(name: Self.modeDidChange, object: self)
            startWaiting()
        }
    }

    /// Returns when the transfer may start; calls `onWait` first if it has
    /// to wait for others.
    func waitForTurn(_ token: CancellationToken, onWait: () -> Void) async {
        if !isSequential || running.isEmpty {
            running.insert(ObjectIdentifier(token))
            return
        }
        onWait()
        await withCheckedContinuation { waiting.append((token, $0)) }
    }

    /// The transfer has finished (or was cancelled): let the next one go.
    func finished(_ token: CancellationToken) {
        running.remove(ObjectIdentifier(token))
        startWaiting()
    }

    /// A waiting transfer that is cancelled leaves the queue at once: it
    /// "starts", sees the cancel and ends without copying anything.
    func cancelled(_ token: CancellationToken) {
        guard let index = waiting.firstIndex(where: { $0.token === token }) else { return }
        let entry = waiting.remove(at: index)
        running.insert(ObjectIdentifier(token))
        entry.resume.resume()
    }

    private func startWaiting() {
        while !waiting.isEmpty, !isSequential || running.isEmpty {
            let entry = waiting.removeFirst()
            running.insert(ObjectIdentifier(entry.token))
            entry.resume.resume()
        }
    }
}
