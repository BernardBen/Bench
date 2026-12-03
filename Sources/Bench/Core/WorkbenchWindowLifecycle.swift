/// The owned workbench window boundary. Implementations supply native window
/// state; the lifecycle never uses the model's published visibility as input.
@MainActor
protocol WorkbenchWindowPresenting: AnyObject {
    var isVisible: Bool { get }
    var isMiniaturized: Bool { get }
    var isKeyWindow: Bool { get }

    /// Restores a valid autosaved frame, returning false if none can be restored.
    func restoreSavedFrame() -> Bool
    func center()
    func deminiaturize()
    func makeKeyAndOrderFront()
    func orderOut()
    func releaseContentAndDelegate()
    func close()
}

/// Owns one window at a time, including its hosting tree. All transitions are
/// synchronous so application termination can release the tree before returning.
@MainActor
final class WorkbenchWindowLifecycle {
    private let makeWindow: () -> any WorkbenchWindowPresenting
    private let activateApplication: () -> Void
    private let visibilityChanged: (Bool) -> Void
    private var window: (any WorkbenchWindowPresenting)?
    private var isShutdown = false

    init(makeWindow: @escaping () -> any WorkbenchWindowPresenting,
         activateApplication: @escaping () -> Void,
         visibilityChanged: @escaping (Bool) -> Void) {
        self.makeWindow = makeWindow
        self.activateApplication = activateApplication
        self.visibilityChanged = visibilityChanged
    }

    func show() {
        guard !isShutdown else { return }
        let window: any WorkbenchWindowPresenting
        if let existing = self.window {
            window = existing
        } else {
            window = makeWindow()
            self.window = window
            // A valid frame can have an origin of zero. Restoration success, not
            // the origin or a repeated show, decides whether centering is needed.
            if !window.restoreSavedFrame() { window.center() }
        }
        if window.isMiniaturized { window.deminiaturize() }
        activateApplication()
        window.makeKeyAndOrderFront()
        visibilityChanged(window.isVisible && !window.isMiniaturized)
    }

    func hide() {
        guard !isShutdown else { return }
        window?.orderOut()
        visibilityChanged(false)
    }

    func toggle() {
        guard !isShutdown else { return }
        if let window, window.isVisible, !window.isMiniaturized, window.isKeyWindow {
            hide()
        } else {
            show()
        }
    }

    func owns(_ candidate: any WorkbenchWindowPresenting) -> Bool {
        guard let window else { return false }
        return window === candidate
    }

    func windowDidMiniaturize(_ window: any WorkbenchWindowPresenting) {
        guard owns(window) else { return }
        visibilityChanged(false)
    }

    func windowDidDeminiaturize(_ window: any WorkbenchWindowPresenting) {
        guard owns(window) else { return }
        visibilityChanged(true)
    }

    func windowWillClose(_ window: any WorkbenchWindowPresenting) {
        guard owns(window) else { return }
        self.window = nil
        window.releaseContentAndDelegate()
        visibilityChanged(false)
    }

    /// Terminal and idempotent: queued show/toggle requests cannot recreate a
    /// window after the application has begun termination.
    func shutdown() {
        guard !isShutdown else { return }
        isShutdown = true
        let closingWindow = window
        window = nil
        closingWindow?.orderOut()
        closingWindow?.releaseContentAndDelegate()
        closingWindow?.close()
        visibilityChanged(false)
    }
}
