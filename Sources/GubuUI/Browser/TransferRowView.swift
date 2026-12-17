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

        addSubview(label)
        addSubview(bar)
        addSubview(cancelButton)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -6),

            bar.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 6),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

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
