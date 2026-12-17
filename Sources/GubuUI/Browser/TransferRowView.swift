import AppKit
import GubuCore

/// One running copy or move, shown above a pane's status line: what it is
/// doing, a thin progress bar and its own cancel button. A pane stacks one
/// row per running transfer, so each can be followed and cancelled alone.
@MainActor
final class TransferRowView: NSView {
    let token: CancellationToken
    private let verb: String
    private var speed = TransferSpeedMeter()
    private let label = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let cancelButton = NSButton()
    /// Switches all transfers between at once and one after another.
    private let modeButton = NSButton()

    init(verb: String, token: CancellationToken, onCancel: @escaping (CancellationToken) -> Void) {
        self.verb = verb
        self.token = token
        self.onCancel = onCancel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.stringValue = "\(verb)…"
        label.translatesAutoresizingMaskIntoConstraints = false

        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 100
        bar.doubleValue = 0
        bar.translatesAutoresizingMaskIntoConstraints = false

        cancelButton.image = NSImage(
            systemSymbolName: "xmark.circle.fill",
            accessibilityDescription: NSLocalizedString("Cancel", comment: "Button that cancels a running file transfer")
        )
        cancelButton.isBordered = false
        cancelButton.imagePosition = .imageOnly
        cancelButton.contentTintColor = .secondaryLabelColor
        cancelButton.toolTip = NSLocalizedString("Cancel this transfer", comment: "Tooltip of a transfer's cancel button")
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        modeButton.isBordered = false
        modeButton.imagePosition = .imageOnly
        modeButton.contentTintColor = .secondaryLabelColor
        modeButton.target = self
        modeButton.action = #selector(toggleMode(_:))
        modeButton.translatesAutoresizingMaskIntoConstraints = false
        updateModeButton()
        NotificationCenter.default.addObserver(
            self, selector: #selector(modeChanged(_:)), name: TransferQueue.modeDidChange, object: nil
        )

        addSubview(label)
        addSubview(bar)
        addSubview(modeButton)
        addSubview(cancelButton)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: modeButton.leadingAnchor, constant: -6),

            bar.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 6),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            modeButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -4),
            modeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            modeButton.widthAnchor.constraint(equalToConstant: 16),
            modeButton.heightAnchor.constraint(equalToConstant: 16),

            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            cancelButton.widthAnchor.constraint(equalToConstant: 16),
            cancelButton.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private let onCancel: (CancellationToken) -> Void

    @objc private func cancel(_ sender: Any?) {
        onCancel(token)
    }

    @objc private func toggleMode(_ sender: Any?) {
        TransferQueue.shared.isSequential.toggle()
    }

    @objc private func modeChanged(_ note: Notification) {
        updateModeButton()
    }

    private func updateModeButton() {
        let sequential = TransferQueue.shared.isSequential
        let title = sequential
            ? NSLocalizedString("One after another", comment: "Transfer mode")
            : NSLocalizedString("All at once", comment: "Transfer mode")
        modeButton.image = NSImage(
            systemSymbolName: sequential ? "list.number" : "arrow.triangle.branch",
            accessibilityDescription: title
        )
        modeButton.toolTip = sequential
            ? NSLocalizedString("Transfers run one after another. Click to run them all at once.", comment: "Transfer mode button tooltip")
            : NSLocalizedString("Transfers run all at once. Click to run them one after another.", comment: "Transfer mode button tooltip")
    }

    /// Queued behind other transfers.
    func showWaiting() {
        label.stringValue = String(
            format: NSLocalizedString("%@ — waiting for the other transfers", comment: "Transfer row while queued; %@ is the verb"),
            verb
        )
    }

    /// Shown after cancel until the transfer has stopped.
    func showCancelling() {
        cancelButton.isEnabled = false
        label.stringValue = NSLocalizedString("Cancelling…", comment: "Transfer row while a cancel takes effect")
    }

    func show(_ value: TransferProgress) {
        guard !token.isCancelled else { return }
        bar.doubleValue = value.fraction * 100
        let percent = Int((value.fraction * 100).rounded())
        speed.add(bytes: value.bytesCompleted, at: ProcessInfo.processInfo.systemUptime)
        let head = value.currentName.isEmpty
            ? String(format: NSLocalizedString("%1$@ — %2$ld%%", comment: "Transfer progress; verb and percentage"), verb, percent)
            : String(format: NSLocalizedString("%1$@ “%2$@” — %3$ld%%", comment: "Transfer progress; verb, item name and percentage"), verb, value.currentName, percent)
        let details = value.detailText(
            bytesPerSecond: speed.bytesPerSecond,
            secondsLeft: speed.secondsLeft(totalBytes: value.totalBytes)
        )
        label.stringValue = details.isEmpty ? head : head + " · " + details
        label.toolTip = label.stringValue
    }
}
