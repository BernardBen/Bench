import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import SwiftUI
#if canImport(Translation)
import Translation
#endif

// MARK: - Opt-in Carbon global hotkey (⌥T) for selection translation

@MainActor
final class CaptureSelectionTranslateHotKey {
    private static let signature: OSType = 0x424E5452 // 'BNTR'
    private static let hotKeyID: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var onTrigger: (() -> Void)?

    private static weak var activeInstance: CaptureSelectionTranslateHotKey?

    var isRegistered: Bool { hotKeyRef != nil }

    func register(onTrigger: @escaping () -> Void) {
        unregister()
        self.onTrigger = onTrigger
        Self.activeInstance = self

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hkID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                guard err == noErr,
                      hkID.signature == CaptureSelectionTranslateHotKey.signature,
                      hkID.id == CaptureSelectionTranslateHotKey.hotKeyID else {
                    return OSStatus(eventNotHandledErr)
                }
                Task { @MainActor in
                    CaptureSelectionTranslateHotKey.activeInstance?.onTrigger?()
                }
                return noErr
            },
            1,
            &spec,
            nil,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        let hkID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        var ref: EventHotKeyRef?
        let regStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_T),
            UInt32(optionKey),
            hkID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if regStatus == noErr {
            hotKeyRef = ref
        } else {
            unregister()
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        onTrigger = nil
    }
}

// MARK: - Selection text reader (AXSelectedText first, non-destructive ⌘C fallback)

enum CaptureSelectedTextReader {
    static func readSelectedTextViaAccessibility() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
              let focused = focusedObj else {
            return nil
        }
        let element = focused as! AXUIElement
        var selectedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedObj) == .success,
              let text = selectedObj as? String else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @MainActor
    static func readSelectedText() async -> String? {
        if let axText = readSelectedTextViaAccessibility() {
            return axText
        }
        guard AXIsProcessTrusted() else { return nil }

        // Fallback for apps (e.g. Electron / WebViews) that don't expose kAXSelectedTextAttribute:
        // snapshot current pasteboard, synthesize ⌘C, read string, then restore pasteboard cleanly.
        let pb = NSPasteboard.general
        let priorChangeCount = pb.changeCount
        let savedItems: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }

        if let src = CGEventSource(stateID: .hidSystemState),
           let keyDown = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) {
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        try? await Task.sleep(nanoseconds: 110_000_000)
        guard pb.changeCount != priorChangeCount else { return nil }
        let copied = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Restore previous pasteboard contents so user's clipboard isn't polluted.
        pb.clearContents()
        if !savedItems.isEmpty {
            let restored: [NSPasteboardItem] = savedItems.map { dict in
                let item = NSPasteboardItem()
                for (type, data) in dict {
                    item.setData(data, forType: type)
                }
                return item
            }
            pb.writeObjects(restored)
        }

        if let copied, !copied.isEmpty {
            return copied
        }
        return nil
    }
}

// MARK: - Floating Selection Translate Popover

@MainActor
private final class SelectionTranslateViewModel: ObservableObject {
    @Published var sourceText: String = ""
    @Published var translatedText: String = ""
    @Published var direction: CaptureTranslateDirection = .toChinese
    @Published var isTranslating: Bool = false
    @Published var errorMessage: String?
    @Published var triggerID: Int = 0

    func load(text: String) {
        sourceText = text
        translatedText = ""
        errorMessage = nil
        direction = CaptureTranslateDirection.infer(for: text)
        isTranslating = true
        triggerID += 1
    }

    func toggleDirection() {
        direction = (direction == .toChinese) ? .toEnglish : .toChinese
        translatedText = ""
        errorMessage = nil
        isTranslating = true
        triggerID += 1
    }
}

@MainActor
final class CaptureSelectionTranslateController {
    private let model = SelectionTranslateViewModel()
    private var panel: NSPanel?
    private var clickMonitor: Any?
    private var keyMonitor: Any?

    func present(text: String) {
        model.load(text: text)

        let panelSize = NSSize(width: 396, height: 248)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        var x = mouse.x - panelSize.width * 0.5
        x = min(max(visible.minX + 12, x), visible.maxX - panelSize.width - 12)
        var y = mouse.y - panelSize.height - 16
        if y < visible.minY + 12 {
            y = min(visible.maxY - panelSize.height - 12, mouse.y + 18)
        }

        let targetFrame = NSRect(x: round(x), y: round(y), width: panelSize.width, height: panelSize.height)
        if let existing = panel {
            existing.setFrame(targetFrame, display: true)
            existing.makeKeyAndOrderFront(nil)
            installMonitors()
            return
        }

        let p = NSPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isFloatingPanel = true
        p.isMovableByWindowBackground = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let root = SelectionTranslatePopoverView(
            model: model,
            onCopy: { [weak self] text in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                NotificationCenter.default.post(
                    name: .benchToast,
                    object: ToastMessage(text: "已复制译文", icon: "doc.on.doc", tint: BenchTheme.capture)
                )
                self?.close()
            },
            onClose: { [weak self] in self?.close() }
        )
        p.contentView = NSHostingView(rootView: root)
        p.makeKeyAndOrderFront(nil)
        self.panel = p
        installMonitors()
    }

    func close() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    private func installMonitors() {
        removeMonitors()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.close()
                }
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] ev in
            guard let self, self.panel?.isKeyWindow == true else { return ev }
            if ev.keyCode == 53 { // Esc
                self.close()
                return nil
            }
            return ev
        }
    }

    private func removeMonitors() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

private struct SelectionTranslatePopoverView: View {
    @ObservedObject var model: SelectionTranslateViewModel
    var onCopy: (String) -> Void
    var onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "translate")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BenchTheme.capture)
                Text("划词离线翻译")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BenchTheme.text)
                Spacer()
                Button {
                    model.toggleDirection()
                } label: {
                    Text(model.direction.shortLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(BenchTheme.capture)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(BenchTheme.capture.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("切换目标语言")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(BenchTheme.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            Divider().opacity(0.35)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.sourceText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(BenchTheme.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Divider().opacity(0.25)

                    if model.isTranslating {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在调用系统离线翻译…")
                                .font(.system(size: 12))
                                .foregroundStyle(BenchTheme.secondary)
                        }
                        .padding(.vertical, 6)
                    } else if let err = model.errorMessage {
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundStyle(BenchTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(model.translatedText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(BenchTheme.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 2)
            }

            HStack {
                Text("Esc 关闭 · 可拖动")
                    .font(.system(size: 10))
                    .foregroundStyle(BenchTheme.tertiary)
                Spacer()
                Button("复制译文") {
                    if !model.translatedText.isEmpty {
                        onCopy(model.translatedText)
                    }
                }
                .buttonStyle(PrimaryButtonStyle(tint: BenchTheme.capture, compact: true))
                .disabled(model.translatedText.isEmpty)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(scheme == .dark ? BenchTheme.panelDark.opacity(0.96) : BenchTheme.panelLight.opacity(0.98))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(BenchTheme.strokeStrong, lineWidth: 0.9)
        )
        .modifier(SelectionTranslateRunner(model: model))
    }
}

private struct SelectionTranslateRunner: ViewModifier {
    @ObservedObject var model: SelectionTranslateViewModel

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.modifier(MacOS15SelectionTranslateRunner(model: model))
        } else {
            content.onChange(of: model.triggerID) { _ in
                model.isTranslating = false
                model.errorMessage = "离线划词翻译需要 macOS 15 或更高版本。"
            }
        }
        #else
        content.onChange(of: model.triggerID) { _ in
            model.isTranslating = false
            model.errorMessage = "当前构建环境不支持 Apple Translation 框架。"
        }
        #endif
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct MacOS15SelectionTranslateRunner: ViewModifier {
    @ObservedObject var model: SelectionTranslateViewModel
    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: model.triggerID, initial: true) { _, newValue in
                guard newValue > 0 else { return }
                let targetLang = Locale.Language(identifier: model.direction.targetIdentifier)
                if configuration == nil {
                    configuration = TranslationSession.Configuration(source: nil, target: targetLang)
                } else {
                    configuration?.source = nil
                    configuration?.target = targetLang
                    configuration?.invalidate()
                }
            }
            .translationTask(configuration) { session in
                let text = await MainActor.run { model.sourceText }
                guard !text.isEmpty else {
                    await MainActor.run { model.isTranslating = false }
                    return
                }
                do {
                    try await session.prepareTranslation()
                    guard !Task.isCancelled else { return }
                    let response = try await session.translate(text)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        model.translatedText = response.targetText
                        model.errorMessage = nil
                        model.isTranslating = false
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        model.isTranslating = false
                        model.errorMessage = "离线翻译未完成（可在系统设置 → 通用 → 语言与地区 → 翻译语言中检查语言包）：\(error.localizedDescription)"
                    }
                }
            }
    }
}
#endif
