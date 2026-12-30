import Foundation
import SwiftUI
import AppKit
import ApplicationServices

// MARK: - Panel model

@MainActor
final class ClipboardPanelModel: ObservableObject {
    @Published var query = ""
    @Published var filter: ClipFilter.Kind = .all
    @Published var selection: UUID?
    @Published var focusTicket = 0
    @Published var blurTicket = 0
    @Published var scrollTicket = 0

    let store: ClipboardStore
    private var cachedSnapshot: ClipboardPanelSnapshot?
    private(set) var keyboardNavigationAnchor: NSPoint?

    init(store: ClipboardStore) {
        self.store = store
    }

    // Lazy and not @Published: cache hits or fills during rendering must not cause
    // another render. The panel observes the store, and keyboard actions check the
    // same generation synchronously (including between a mutation and a redraw).
    var snapshot: ClipboardPanelSnapshot {
        let key = ClipboardPanelSnapshot.Key(revision: store.itemsRevision, query: query, filter: filter)
        if let cachedSnapshot, cachedSnapshot.key == key { return cachedSnapshot }
        let next = ClipboardPanelSnapshot(key: key, items: store.filtered(query, filter: filter))
        cachedSnapshot = next
        return next
    }

    var results: [ClipItem] { snapshot.items }
    var selectedItem: ClipItem? { snapshot.selectedItem(for: selection) }

    func resetSelection() {
        let current = snapshot
        guard current.offset(of: selection) == nil, selection != current.items.first?.id else { return }
        selection = current.items.first?.id
        scrollTicket += 1
    }

    func move(by delta: Int, mouseLocation: NSPoint = NSEvent.mouseLocation) {
        let current = snapshot
        guard !current.items.isEmpty else { return }
        let index = current.offset(of: selection) ?? 0
        let next = index + min(max(delta, -index), current.items.count - 1 - index)
        let id = current.items[next].id
        if selection != id { selection = id }
        keyboardNavigationAnchor = mouseLocation
        scrollTicket += 1
    }

    func shouldAcceptHover(at mouseLocation: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let anchor = keyboardNavigationAnchor else { return true }
        let distance = hypot(mouseLocation.x - anchor.x, mouseLocation.y - anchor.y)
        guard distance >= 4.0 else { return false }
        keyboardNavigationAnchor = nil
        return true
    }

    func quickPasteItem(at index: Int) -> ClipItem? { snapshot.quickPasteItem(at: index) }

    static func quickPasteIndex(
        characters: String?,
        modifiers: NSEvent.ModifierFlags,
        isSearching: Bool = false
    ) -> Int? {
        guard !isSearching else { return nil }
        let blocked: NSEvent.ModifierFlags = [.command, .shift, .option, .control, .function]
        guard modifiers.intersection(blocked).isEmpty,
              let characters, characters.count == 1, let digit = Int(characters),
              (1...5).contains(digit) else { return nil }
        return digit - 1
    }

    func selectFirst(mouseLocation: NSPoint = NSEvent.mouseLocation) {
        selection = results.first?.id
        keyboardNavigationAnchor = mouseLocation
        scrollTicket += 1
    }
}

// MARK: - Floating panel

final class ClipPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ClipboardPanelController: NSObject {
    let store: ClipboardStore
    let model: ClipboardPanelModel
    private let monitor: ClipboardMonitor

    var onPinImageToDesktop: ((CGImage, CGFloat) -> Void)?

    private var panel: ClipPanel?
    private lazy var lightbox: ClipboardImageLightboxController = {
        let controller = ClipboardImageLightboxController()
        controller.onCopy = { [weak self] item in self?.copyOnly(item) }
        controller.onPaste = { [weak self] item in self?.paste(item, plain: false) }
        controller.onPinToDesktop = { [weak self] item in self?.pinImageToDesktop(for: item) }
        controller.onDidClose = { [weak self] in
            if let panel = self?.panel, panel.isVisible {
                panel.makeKeyAndOrderFront(nil)
            }
        }
        return controller
    }()
    private var keyMonitor: Any?
    private var lastExternalApp: NSRunningApplication?
    private var openedFromBench = false
    private var suspendedBackgroundWindows: [NSWindow] = []
    private var pasteGeneration = 0

    var isVisible: Bool { panel?.isVisible ?? false }
    private var isSearchFieldFocused: Bool { panel?.firstResponder is NSTextView }

    init(store: ClipboardStore, monitor: ClipboardMonitor) {
        self.store = store
        self.model = ClipboardPanelModel(store: store)
        self.monitor = monitor
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applicationActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        rememberExternal(NSWorkspace.shared.frontmostApplication)
    }

    @objc private func applicationActivated(_ notification: Notification) {
        rememberExternal(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }

    private func rememberExternal(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !app.isTerminated else { return }
        lastExternalApp = app
    }

    private func pasteDestination() -> NSRunningApplication? {
        rememberExternal(NSWorkspace.shared.frontmostApplication)
        guard let app = lastExternalApp, !app.isTerminated else { return nil }
        return app
    }

    func toggle() {
        isVisible ? hide(restoreFocus: true) : show()
    }

    func show() {
        pasteGeneration += 1
        let frontmost = NSWorkspace.shared.frontmostApplication
        openedFromBench = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        rememberExternal(frontmost)
        if let panel, panel.isVisible {
            suspendBackgroundWindowsIfNeeded(excluding: panel)
            activateForPanel(panel)
            panel.makeFirstResponder(nil)
            model.blurTicket += 1
            return
        }
        if !model.query.isEmpty { model.query = "" }
        if model.filter != .all { model.filter = .all }
        model.selectFirst()
        model.blurTicket += 1

        let panel = panel ?? makePanel()
        self.panel = panel
        // Content size is set at construction; this panel is not resizable.
        position(panel)
        suspendBackgroundWindowsIfNeeded(excluding: panel)
        activateForPanel(panel)
        panel.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible else { return }
            if !panel.isKeyWindow {
                panel.makeKeyAndOrderFront(nil)
            }
            if panel.firstResponder is NSTextView {
                panel.makeFirstResponder(nil)
            }
        }
        installKeyMonitor()
    }

    func hide(restoreFocus: Bool = true) {
        pasteGeneration += 1
        lightbox.close()
        guard let panel, panel.isVisible else { return }
        let shouldRestoreExternal = restoreFocus && !openedFromBench && panel.isKeyWindow
        let target = shouldRestoreExternal ? pasteDestination() : nil
        let toRestoreBehind = suspendedBackgroundWindows
        suspendedBackgroundWindows = []
        openedFromBench = false
        panel.orderOut(nil)
        removeKeyMonitor()
        if let target, !target.isActive { target.activate(options: []) }
        if !toRestoreBehind.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                for window in toRestoreBehind where !window.isVisible && !window.isMiniaturized {
                    window.orderBack(nil)
                }
            }
        }
    }

    private func suspendBackgroundWindowsIfNeeded(excluding panel: NSPanel) {
        guard !openedFromBench else { return }
        let background = NSApp.windows.filter { window in
            window !== panel &&
            !(window is NSPanel) &&
            window.level == .normal &&
            window.isVisible &&
            !window.isMiniaturized
        }
        guard !background.isEmpty else { return }
        for window in background {
            window.orderOut(nil)
            if !suspendedBackgroundWindows.contains(where: { $0 === window }) {
                suspendedBackgroundWindows.append(window)
            }
        }
    }

    private func activateForPanel(_ panel: NSPanel) {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func makePanel() -> ClipPanel {
        let panel = ClipPanel(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 572),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.autorecalculatesKeyViewLoop = false
        panel.initialFirstResponder = nil
        panel.animationBehavior = .utilityWindow
        panel.contentView = NSHostingView(rootView: panelContent())
        return panel
    }

    private func panelContent() -> some View {
        ClipboardPanelView(
            model: model,
            store: store,
            onPaste: { [weak self] item, plain in
                self?.paste(item, plain: plain)
            },
            onCopy: { [weak self] item in
                self?.copyOnly(item)
            },
            onTogglePin: { [weak self] id in
                self?.store.togglePin(id)
            },
            onDelete: { [weak self] id in
                self?.store.remove(id)
                self?.model.resetSelection()
            },
            onClose: { [weak self] in
                self?.hide(restoreFocus: true)
            },
            onPreviewImage: { [weak self] item in
                self?.toggleImagePreview(for: item)
            },
            onPinToDesktop: { [weak self] item in
                self?.pinImageToDesktop(for: item)
            }
        )
    }

    func pinImageToDesktop(for item: ClipItem) {
        guard item.kind == .image, let url = store.imageURL(for: item) else { return }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        let screen = panel?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let backing = max(1.0, screen?.backingScaleFactor ?? 2.0)
        // Fit comfortably inside 75% of visible screen if the copied image is huge.
        var effectiveScale = backing
        if let visible = screen?.visibleFrame {
            let maxW = max(240, visible.width * 0.72)
            let maxH = max(180, visible.height * 0.72)
            let rawW = CGFloat(cgImage.width) / effectiveScale
            let rawH = CGFloat(cgImage.height) / effectiveScale
            if rawW > maxW || rawH > maxH {
                let ratio = max(rawW / maxW, rawH / maxH)
                effectiveScale *= ratio
            }
        }
        hide(restoreFocus: false)
        onPinImageToDesktop?(cgImage, effectiveScale)
    }

    func toggleImagePreview(for item: ClipItem) {
        guard item.kind == .image else { return }
        if lightbox.activeItemID == item.id {
            lightbox.close()
            return
        }
        guard let image = store.image(for: item) else { return }
        lightbox.show(item: item, image: image, relativeTo: panel?.screen)
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            panel.center()
            return
        }
        let size = panel.frame.size
        var x = mouse.x - size.width / 2
        var y = mouse.y - size.height + 50
        x = min(max(x, visible.minX + 20), visible.maxX - size.width - 20)
        y = min(max(y, visible.minY + 20), visible.maxY - size.height - 20)
        let origin = NSPoint(x: x, y: y)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        // Ordering the window schedules its first display. Don't force a second
        // synchronous full-content display while the panel is still hidden.
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            guard let panel = self.panel, panel.isVisible, panel.isKeyWindow,
                  event.window === panel else { return event }
            return self.handle(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let actionFlags = flags.intersection([.command, .option, .control, .shift])

        if actionFlags == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            model.focusTicket += 1
            return nil
        }

        if !isSearchFieldFocused, actionFlags.isEmpty, event.charactersIgnoringModifiers == "/" {
            model.focusTicket += 1
            return nil
        }

        switch event.keyCode {
        case 49: // space -> Maccy-style image zoom preview when not typing in search
            if !isSearchFieldFocused, actionFlags.isEmpty,
               let item = model.selectedItem, item.kind == .image {
                toggleImagePreview(for: item)
                return nil
            }
            return event
        case 53: // esc
            if isSearchFieldFocused || !model.query.isEmpty {
                if !model.query.isEmpty { model.query = "" }
                panel?.makeFirstResponder(nil)
                model.blurTicket += 1
                return nil
            }
            hide(restoreFocus: true)
            return nil
        case 125: // down
            model.move(by: 1)
            return nil
        case 126: // up
            model.move(by: -1)
            return nil
        case 36, 76: // return / enter
            if let item = model.selectedItem {
                paste(item, plain: flags.contains(.shift) && item.supportsPlainTextVariant)
            }
            return nil
        case 51, 117: // delete
            if !isSearchFieldFocused, let item = model.selectedItem {
                store.remove(item.id)
                model.resetSelection()
                return nil
            }
            return event
        default:
            break
        }

        if let index = ClipboardPanelModel.quickPasteIndex(characters: event.charactersIgnoringModifiers,
                                                          modifiers: flags,
                                                          isSearching: isSearchFieldFocused) {
            if !event.isARepeat, let item = model.quickPasteItem(at: index) { paste(item, plain: false) }
            return nil
        }

        if flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "p",
           let item = model.selectedItem {
            store.togglePin(item.id)
            model.resetSelection()
            return nil
        }

        return event
    }

    // MARK: Pasteboard

    func paste(_ item: ClipItem, plain: Bool) {
        ClipboardPasteboardWriter.write(item, store: store, to: .general, forcePlain: plain,
                                        plainByDefault: Defaults.clipboardPastePlainByDefault)
        monitor.markOwnWrite()

        let target = pasteDestination()
        hide(restoreFocus: false)

        guard AXIsProcessTrusted() else {
            NotificationCenter.default.post(
                name: .benchToast,
                object: ToastMessage(
                    text: "已复制到剪贴板，授权辅助功能后可自动粘贴",
                    icon: "doc.on.clipboard",
                    tint: BenchTheme.clipboard
                )
            )
            target?.activate(options: [])
            return
        }

        guard let target, target.isActive || target.activate(options: []) else {
            notifyCopyFallback()
            return
        }
        let generation = pasteGeneration
        let changeCount = NSPasteboard.general.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.pasteGeneration == generation,
                  NSPasteboard.general.changeCount == changeCount else { return }
            guard !target.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
                self.notifyCopyFallback()
                return
            }
            Self.synthesizePaste(to: target.processIdentifier)
        }
    }

    private func notifyCopyFallback() {
        NotificationCenter.default.post(name: .benchToast, object: ToastMessage(
            text: "已复制到剪贴板，请在目标窗口按 ⌘V", icon: "doc.on.clipboard", tint: BenchTheme.clipboard))
    }

    private func copyOnly(_ item: ClipItem) {
        // Copy-only preserves all representations regardless of the paste default.
        ClipboardPasteboardWriter.write(item, store: store, to: .general,
                                        forcePlain: false, plainByDefault: false)
        monitor.markOwnWrite()
        NotificationCenter.default.post(
            name: .benchToast,
            object: ToastMessage(text: "已复制", icon: "doc.on.clipboard", tint: BenchTheme.clipboard)
        )
    }

    private static func synthesizePaste(to pid: pid_t) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.postToPid(pid)
        keyUp?.postToPid(pid)
    }


}

// MARK: - Pasteboard payloads

@MainActor
enum ClipboardPasteboardWriter {
    static func write(_ item: ClipItem, store: ClipboardStore, to pasteboard: NSPasteboard,
                      forcePlain: Bool, plainByDefault: Bool) {
        pasteboard.clearContents()
        // The default strips text formatting, not image/file representations.
        // An explicit plain action retains its previous behavior for every kind.
        let plain = (forcePlain && item.kind != .image) || (plainByDefault && (item.kind == .text || item.kind == .rich))
        if plain {
            pasteboard.setString(item.text, forType: .string)
            return
        }
        switch item.kind {
        case .text:
            pasteboard.setString(item.text, forType: .string)
        case .rich:
            pasteboard.setString(item.text, forType: .string)
            if let rtf = item.rtf { pasteboard.setData(rtf, forType: .rtf) }
            if let html = item.html { pasteboard.setString(html, forType: .html) }
        case .image:
            if let url = store.imageURL(for: item), let data = try? Data(contentsOf: url) {
                pasteboard.setData(data, forType: .png)
                if let image = NSImage(data: data), let tiff = image.tiffRepresentation {
                    pasteboard.setData(tiff, forType: .tiff)
                }
            }
        case .files:
            let urls = item.files.map { URL(fileURLWithPath: $0) as NSURL }
            if !urls.isEmpty {
                pasteboard.writeObjects(urls)
                if !item.text.isEmpty { pasteboard.setString(item.text, forType: .string) }
            }
        }
    }
}

// MARK: - Module

@MainActor
final class ClipboardModule: BaseModule {
    let store: ClipboardStore
    let monitor: ClipboardMonitor
    let panel: ClipboardPanelController

    init() {
        let store = ClipboardStore()
        self.store = store
        self.monitor = ClipboardMonitor(store: store)
        self.panel = ClipboardPanelController(store: store, monitor: monitor)
        super.init(id: .clipboard, defaultEnabled: true)
        monitor.onCapture = { [weak self] item in
            guard let self else { return }
            self.store.add(item)
        }
    }

    override var requiredPermissions: [PermissionKind] { [.accessibility] }

    override func start() {
        guard isEnabled, !monitor.isRunning else { return }
        ShortcutCenter.shared.setClipboardModuleActive(true)
        monitor.start()
        setStatus("监听中")
    }

    override func stop() {
        ShortcutCenter.shared.setClipboardModuleActive(false)
        panel.hide(restoreFocus: false)
        monitor.stop()
        store.saveNow()
        setStatus("已暂停")
    }

    func togglePanel() {
        if isEnabled {
            panel.toggle()
        } else {
            isEnabled = true
            panel.show()
        }
    }

    func hidePanel() {
        panel.hide(restoreFocus: false)
    }

    func openPanelFromMain() {
        panel.show()
    }
}
