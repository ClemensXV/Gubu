import Foundation

/// What the user wants when quitting while transfers are open.
public enum QuitChoice: Sendable {
    /// Stay; the transfers go on.
    case stay
    /// Quit by itself once the last transfer has finished.
    case quitWhenDone
    /// Cancel every transfer, clean up, then quit.
    case cancelAndQuit
}

/// Decides when copies and moves may start. By default every transfer starts
/// at once (in parallel). With "one after another" switched on, all transfers
/// of both panes share one queue: a new one waits until the running ones are
/// done, so two transfers never write to the disks at the same time.
@MainActor
public final class TransferQueue {
    public static let shared = TransferQueue()
    public static let modeDidChange = Notification.Name("Gubu.TransferQueue.modeDidChange")
    private static let defaultsKey = "Gubu.transfersOneAfterAnother"

    private let defaults: UserDefaults
    private var running: Set<ObjectIdentifier> = []
    private var waiting: [(token: CancellationToken, resume: CheckedContinuation<Void, Never>)] = []

    /// Every transfer from its start until its last clean-up is done,
    /// waiting ones included. Quitting looks here.
    private var open: [ObjectIdentifier: CancellationToken] = [:]
    /// True once the user chose to cancel everything and quit: the usual
    /// questions after a cancel are skipped then.
    public private(set) var isQuitting = false
    /// Called when the last open transfer has closed.
    public var onAllClosed: (() -> Void)?

    public var openCount: Int { open.count }

    /// `defaults` holds the one-after-another switch; tests pass their own.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func opened(_ token: CancellationToken) {
        open[ObjectIdentifier(token)] = token
    }

    public func closed(_ token: CancellationToken) {
        open.removeValue(forKey: ObjectIdentifier(token))
        if open.isEmpty {
            isQuitting = false
            onAllClosed?()
        }
    }

    /// Cancels every transfer, running or waiting, for a quit.
    public func cancelAllForQuit() {
        isQuitting = true
        for token in open.values {
            token.cancel()
            cancelled(token)
        }
    }

    /// Quitting (or closing the window) while transfers are open: `ask`
    /// gets their number and returns the user's choice; `terminate` runs
    /// once the last one has closed. True when the app may quit right away.
    public func mayQuitNow(ask: (Int) -> QuitChoice, terminate: @escaping () -> Void) -> Bool {
        let count = openCount
        guard count > 0 else { return true }
        switch ask(count) {
        case .quitWhenDone:
            onAllClosed = terminate
        case .cancelAndQuit:
            onAllClosed = terminate
            cancelAllForQuit()
        case .stay:
            onAllClosed = nil
        }
        // The transfers may have ended while the question was open.
        if openCount == 0, onAllClosed != nil {
            onAllClosed = nil
            return true
        }
        return false
    }

    /// True: one transfer at a time. False (default): all at once.
    public var isSequential: Bool {
        get { defaults.bool(forKey: Self.defaultsKey) }
        set {
            defaults.set(newValue, forKey: Self.defaultsKey)
            NotificationCenter.default.post(name: Self.modeDidChange, object: self)
            startWaiting()
        }
    }

    /// Returns when the transfer may start; calls `onWait` first if it has
    /// to wait for others.
    public func waitForTurn(_ token: CancellationToken, onWait: () -> Void) async {
        if !isSequential || running.isEmpty {
            running.insert(ObjectIdentifier(token))
            return
        }
        onWait()
        await withCheckedContinuation { waiting.append((token, $0)) }
    }

    /// The transfer has finished (or was cancelled): let the next one go.
    public func finished(_ token: CancellationToken) {
        running.remove(ObjectIdentifier(token))
        startWaiting()
    }

    /// A waiting transfer that is cancelled leaves the queue at once: it
    /// "starts", sees the cancel and ends without copying anything.
    public func cancelled(_ token: CancellationToken) {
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
