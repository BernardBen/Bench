import SwiftUI
import AppKit

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    // Separate request-token namespace and lifetime from the Launchpad overlay.
    private let foreground = LaunchpadActivationCoordinator(reopenMarker: LaunchpadActivationReopen.settingsMarker,
        readyToPresent: { NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier })
    private lazy var lifecycle = WorkbenchWindowLifecycle(
        makeWindow: { [unowned self] in self.makeWindow() },
        activateApplication: {
            if #available(macOS 14.0, *) {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
        },
        visibilityChanged: { [weak self] in self?.model.mainWindowVisible = $0 }
    )

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func show() { lifecycle.show() }

    func showFromUserAction() {
        foreground.activate { [weak self] _ in
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            self?.lifecycle.show()
        }
    }
    func resumeShow(_ token: UUID) { foreground.resume(markedRequest: token) }
    func cancelPendingShow() { foreground.cancel() }
    func hide() { cancelPendingShow(); lifecycle.hide() }
    func toggle() { cancelPendingShow(); lifecycle.toggle() }
    func shutdown() { cancelPendingShow(); lifecycle.shutdown() }

    private func makeWindow() -> BenchMainWindow {
        let window = BenchMainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Bench 设置"
        window.identifier = NSUserInterfaceItemIdentifier("BenchSettings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 740, height: 500)
        window.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(hex: 0x10141B)
                : NSColor(hex: 0xF3F6F9)
        }
        window.isOpaque = true
        window.hasShadow = true
        window.delegate = self
        // An explicit Settings request brings this one ordinary window to the
        // current desktop; it neither follows every Space nor floats above apps.
        window.collectionBehavior = [.moveToActiveSpace]
        window.level = .normal
        let hosting = NSHostingView(rootView: MainWindowView().environmentObject(model))
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? BenchMainWindow else { return }
        if lifecycle.owns(window) { cancelPendingShow() }
        lifecycle.windowWillClose(window)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let window = notification.object as? BenchMainWindow else { return }
        if lifecycle.owns(window) { cancelPendingShow() }
        lifecycle.windowDidMiniaturize(window)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let window = notification.object as? BenchMainWindow else { return }
        lifecycle.windowDidDeminiaturize(window)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? BenchMainWindow,
              lifecycle.owns(window) else { return }
        model.permissions.refresh()
    }
}

/// The AppKit adapter uses standard miniaturization on every screen. Its state is
/// read directly by the lifecycle, and no application operations live in tests.
@MainActor
private final class BenchMainWindow: NSWindow, WorkbenchWindowPresenting {
    private static let autosaveName = "BenchSettingsWindow.v1"

    func restoreSavedFrame() -> Bool {
        // Let AppKit validate/restore its autosaved frame, including screen
        // placement. Register autosaving afterwards; never center a restored frame.
        let name = RuntimeConfiguration.isUIInspection ? Self.autosaveName + ".inspection" : Self.autosaveName
        let restored = setFrameUsingName(name)
        setFrameAutosaveName(name)
        return restored
    }

    func deminiaturize() { deminiaturize(nil) }
    func makeKeyAndOrderFront() { makeKeyAndOrderFront(nil) }
    func orderOut() { orderOut(nil) }

    func releaseContentAndDelegate() {
        delegate = nil
        contentView = nil
    }
}

// MARK: - Root view

struct MainWindowView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        SettingsWindowView()
            .environmentObject(app)
    }
}
