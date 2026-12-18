import AppKit

/// A short message in the middle of a window that goes away by itself, like
/// the one macOS shows for the volume: nothing to click, nothing to confirm.
@MainActor
public enum HUDMessage {
    private static var panel: NSPanel?
    private static let titleLabel = NSTextField(labelWithString: "")
    private static let detailLabel = NSTextField(labelWithString: "")
    private static var hideWork: DispatchWorkItem?

    /// How long the message stays before it fades.
    public static var duration: TimeInterval = 1.6

    /// The text shown last, for tests.
    public private(set) static var lastTitle: String?

    /// Shows `title`, with `detail` in small print above it, over `window`.
    /// A message that is still up changes its text and stays that much longer.
    public static func show(_ title: String, detail: String, over window: NSWindow) {
        lastTitle = title
        let panel = self.panel ?? makePanel()
        self.panel = panel
        titleLabel.stringValue = title
        detailLabel.stringValue = detail

        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? NSSize(width: 260, height: 80)
        let frame = window.frame
        panel.setFrame(
            NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height),
            display: true
        )
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.alphaValue = 1
        panel.orderFront(nil)
        NSAccessibility.post(
            element: NSApp.mainWindow ?? window,
            notification: .announcementRequested,
            userInfo: [.announcement: detail + ": " + title, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
        )

        hideWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.35
                    panel.animator().alphaValue = 0
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        // Shown again in the meantime: leave it.
                        guard panel.alphaValue == 0 else { return }
                        panel.parent?.removeChildWindow(panel)
                        panel.orderOut(nil)
                    }
                })
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.blendingMode = .behindWindow
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true

        detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        titleLabel.font = .systemFont(ofSize: 20, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [detailLabel, titleLabel])
        stack.orientation = .vertical
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 28, bottom: 18, right: 28)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            background.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            background.widthAnchor.constraint(lessThanOrEqualToConstant: 520)
        ])
        panel.contentView = background
        return panel
    }
}
