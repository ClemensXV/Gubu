import Foundation

/// Holds block-based notification observers and removes them when its owner
/// goes away. Without this every closed tab would leave its observers
/// registered for good.
final class ObserverBag {
    private var entries: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    func add(_ token: NSObjectProtocol, center: NotificationCenter = .default) {
        entries.append((center, token))
    }

    deinit {
        for entry in entries {
            entry.center.removeObserver(entry.token)
        }
    }
}
