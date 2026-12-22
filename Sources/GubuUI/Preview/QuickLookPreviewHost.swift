import AppKit
import QuickLookThumbnailing
import QuickLookUI

/// Quick Look inside the preview area, for documents Gubu has no renderer
/// of its own for (Office, iWork, fonts, RTF, …).
///
/// One QLPreviewView per preview area, made on first use and reused for
/// every file after that. It is emptied whenever another renderer takes
/// over or the area is hidden, and closed with its window.
@MainActor
final class QuickLookPreviewHost: NSView {
    private var previewView: QLPreviewView?
    /// The file to show while this host is in use.
    private(set) var url: URL?
    /// The file the Quick Look view holds right now.
    private var shownURL: URL?
    private var windowObservers: [NSObjectProtocol] = []

    /// True once Quick Look shows `url`; for the tests.
    var isShowing: Bool { url != nil && shownURL == url && previewView != nil }

    /// How a middle-button drag moves the document: `scrollView` when
    /// Quick Look's scroll view is in this process, else `wheel`; for the tests.
    var panMode: String {
        guard let previewView else { return "none" }
        return Self.firstScrollView(in: previewView) != nil ? "scrollView" : "wheel"
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ url: URL) {
        self.url = url
        isHidden = false
        attach()
    }

    /// Another renderer takes over: Quick Look lets go of the file.
    func clear() {
        url = nil
        isHidden = true
        detach()
    }

    // MARK: - Showing

    private func attach() {
        guard let url, let window, !isHiddenOrHasHiddenAncestor else { return }
        guard shownURL != url || previewView == nil else { return }
        let view = previewView ?? makePreviewView()
        guard let view else { return }
        // Quick Look must not take the keyboard from the file list.
        let responder = window.firstResponder
        view.previewItem = url as NSURL
        shownURL = url
        if window.firstResponder !== responder,
           let now = window.firstResponder as? NSView, now.isDescendant(of: self) {
            window.makeFirstResponder(responder)
        }
    }

    private func detach() {
        guard shownURL != nil else { return }
        shownURL = nil
        previewView?.previewItem = nil
    }

    private func makePreviewView() -> QLPreviewView? {
        guard let view = QLPreviewView(frame: bounds, style: .normal) else { return nil }
        // Closed by `closePreviewView` when the window closes, so the
        // window can come back with a fresh one.
        view.shouldCloseWithWindow = false
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        previewView = view
        return view
    }

    private func closePreviewView() {
        guard let view = previewView else { return }
        view.previewItem = nil
        view.close()
        view.removeFromSuperview()
        previewView = nil
        shownURL = nil
    }

    // MARK: - Hiding and windows

    override func viewDidHide() {
        super.viewDidHide()
        detach()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        attach()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow !== window else { return }
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        if newWindow == nil { detach() }
    }

    /// Drag with the middle mouse button to move the document, as in the
    /// other previews. Quick Look's own scroll view, where there is one in
    /// this process, is moved directly; otherwise the drag goes to Quick
    /// Look as scroll-wheel events.
    private lazy var panner = MiddleDragPanner(view: self, scrollsWithWheelEvents: true) { [weak self] in
        guard let self, self.url != nil, let previewView = self.previewView else { return nil }
        return Self.firstScrollView(in: previewView)
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        for subview in view.subviews {
            if let scroll = subview as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor { return scroll }
            if let found = firstScrollView(in: subview) { return found }
        }
        return nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        panner.update()
        guard let window, windowObservers.isEmpty else { return }
        let center = NotificationCenter.default
        windowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePreviewView() }
        })
        // A closed window that comes back (the search window is reused)
        // gets its preview again.
        windowObservers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, window.occlusionState.contains(.visible) else { return }
                self.attach()
            }
        })
        attach()
    }

    // MARK: - Does Quick Look have a preview?

    /// Whether Quick Look has a preview of its own for the file, and not
    /// just its icon: asked by making a small thumbnail, which fails at
    /// once for types no Quick Look extension knows.
    static func hasOwnPreview(_ url: URL) async -> Bool {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 64, height: 64),
            scale: 1,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation != nil)
            }
        }
    }
}
