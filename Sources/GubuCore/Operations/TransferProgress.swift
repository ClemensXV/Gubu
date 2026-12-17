import Foundation

/// Cooperative cancellation flag shared between the UI and a running transfer.
///
/// The executor checks it between chunks and between files, so a cancel
/// request takes effect promptly without leaving a half-written file behind:
/// every destination is staged under a temporary name and moved into place
/// only when complete.
public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Snapshot of a running transfer, delivered on the executor's queue.
public struct TransferProgress: Sendable {
    public var itemsCompleted: Int
    public var itemCount: Int
    public var bytesCompleted: Int64
    public var totalBytes: Int64
    public var currentName: String
    public var finished: Bool

    public init(
        itemsCompleted: Int,
        itemCount: Int,
        bytesCompleted: Int64,
        totalBytes: Int64,
        currentName: String,
        finished: Bool
    ) {
        self.itemsCompleted = itemsCompleted
        self.itemCount = itemCount
        self.bytesCompleted = bytesCompleted
        self.totalBytes = totalBytes
        self.currentName = currentName
        self.finished = finished
    }

    /// Byte-based when the plan knows the total size, otherwise item-based.
    public var fraction: Double {
        if totalBytes > 0 {
            return min(1, Double(bytesCompleted) / Double(totalBytes))
        }
        guard itemCount > 0 else { return finished ? 1 : 0 }
        return min(1, Double(itemsCompleted) / Double(itemCount))
    }
}

public enum TransferError: Error, LocalizedError {
    case cancelled
    case sourceMissing(URL)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return NSLocalizedString("The operation was cancelled.", comment: "Transfer error")
        case .sourceMissing(let url):
            return String(format: NSLocalizedString("“%@” no longer exists.", comment: "Transfer error; argument is a file name"), url.lastPathComponent)
        }
    }
}

/// Speed of a running transfer, averaged over the last few seconds so the
/// number does not jump with every chunk.
public struct TransferSpeedMeter: Sendable {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    private let window: TimeInterval

    public init(window: TimeInterval = 3) {
        self.window = window
    }

    /// Adds a reading; `time` is seconds on any steady clock.
    public mutating func add(bytes: Int64, at time: TimeInterval) {
        samples.append((time, bytes))
        // Keep one sample older than the window as the starting point.
        while samples.count > 2, samples[1].time < time - window {
            samples.removeFirst()
        }
    }

    /// Bytes per second, or nil until there is half a second of readings.
    public var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let elapsed = last.time - first.time
        guard elapsed >= 0.5 else { return nil }
        return Double(max(0, last.bytes - first.bytes)) / elapsed
    }

    /// Seconds left at the current speed, or nil when unknown.
    public func secondsLeft(totalBytes: Int64) -> Double? {
        guard let speed = bytesPerSecond, speed > 0, let last = samples.last else { return nil }
        return Double(max(0, totalBytes - last.bytes)) / speed
    }
}

public extension TransferProgress {
    /// Details for the status line: "3 of 10 items · 1,2 GB of 3,4 GB ·
    /// 215 MB/s · about 12 s left". Parts that are not known yet are left out.
    /// The pieces of the detail text, each on its own so a view can give
    /// every piece a steady column. Sizes keep their trailing zeros
    /// ("1.50 GB"), so a number does not change width as it counts.
    public struct DetailParts: Sendable {
        public var items: String?
        public var bytes: String?
        public var speed: String?
        public var timeLeft: String?
        public var all: [String] { [items, bytes, speed, timeLeft].compactMap { $0 } }
    }

    public func detailParts(bytesPerSecond: Double?, secondsLeft: Double?) -> DetailParts {
        var parts = DetailParts()
        if itemCount > 1 {
            parts.items = String(format: NSLocalizedString("%1$ld of %2$ld items", comment: "Transfer detail; done and total item count"), min(itemsCompleted + 1, itemCount), itemCount)
        }
        let bytes = ByteCountFormatter()
        bytes.countStyle = .file
        bytes.zeroPadsFractionDigits = true
        if totalBytes > 0 {
            parts.bytes = String(
                format: NSLocalizedString("%1$@ of %2$@", comment: "Transfer detail; bytes done and total"),
                bytes.string(fromByteCount: bytesCompleted),
                bytes.string(fromByteCount: totalBytes)
            )
        }
        if let speed = bytesPerSecond, speed > 0 {
            parts.speed = String(
                format: NSLocalizedString("%@/s", comment: "Transfer speed; %@ is a byte count like 215 MB"),
                bytes.string(fromByteCount: Int64(speed))
            )
        }
        if let left = secondsLeft, left.isFinite, left >= 1 {
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .abbreviated
            formatter.allowedUnits = left >= 3600 ? [.hour, .minute] : (left >= 60 ? [.minute, .second] : [.second])
            formatter.maximumUnitCount = 2
            if let text = formatter.string(from: left.rounded()) {
                parts.timeLeft = String(format: NSLocalizedString("about %@ left", comment: "Transfer time left; %@ is a duration like 12s"), text)
            }
        }
        return parts
    }

    func detailText(bytesPerSecond: Double?, secondsLeft: Double?) -> String {
        detailParts(bytesPerSecond: bytesPerSecond, secondsLeft: secondsLeft).all.joined(separator: " · ")
    }
}
