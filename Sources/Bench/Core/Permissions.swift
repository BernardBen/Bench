import Foundation
import SwiftUI
import AppKit
import ApplicationServices
import CoreGraphics
import UserNotifications

enum PermissionKind: String, CaseIterable, Identifiable {
    case accessibility
    case screenRecording
    case notifications

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return "辅助功能"
        case .screenRecording: return "屏幕录制"
        case .notifications: return "通知"
        }
    }

    var detail: String {
        switch self {
        case .accessibility:
            return "用于自动粘贴、窗口分屏、控件吸附与鼠标增强，前往系统设置勾选 Bench 即可生效。"
        case .screenRecording:
            return "仅用于区域截图、滚动长截图与录屏，关闭截图模块时不采集屏幕画面。"
        case .notifications:
            return "蓝牙设备电量偏低时发送提醒，不开启仍可在菜单栏查看电量。"
        }
    }

    var icon: String {
        switch self {
        case .accessibility: return "hand.raised"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .notifications: return "bell.badge"
        }
    }

    var settingsURL: URL {
        switch self {
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        case .notifications:
            return URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
        }
    }

    var isRequiredNow: Bool { false } // No permission is mandatory for opening the toolbox.

    static var supported: [PermissionKind] { ActiveFeaturePolicy.permissionKinds }
    static var corePermissions: [PermissionKind] { [.accessibility, .screenRecording] }
    static var optionalPermissions: [PermissionKind] { [.notifications] }
    var isOptionalReminder: Bool { self == .notifications }
    var canRequest: Bool { ActiveFeaturePolicy.permitsPermissionRequest(self) }
    var supportsSettingsDragGuide: Bool { self == .accessibility || self == .screenRecording }
    var tccServiceName: String? {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "ScreenCapture"
        case .notifications: return nil
        }
    }
}

enum PermissionState: String {
    case granted
    case denied
    case notDetermined // UN explicitly reports the user has not made a decision.
    case unknown       // Not yet checked or a new system status.

    init(notificationStatus: UNAuthorizationStatus) {
        switch notificationStatus {
        case .authorized, .provisional: self = .granted
        case .denied: self = .denied
        case .notDetermined: self = .notDetermined
        @unknown default: self = .unknown
        }
    }

    var label: String {
        switch self {
        case .granted: return "已授权"
        case .denied: return "未授权"
        case .notDetermined: return "尚未请求"
        case .unknown: return "待确认"
        }
    }

    var color: Color {
        switch self {
        case .granted: return Color(hex: 0x6FD6A0)
        case .denied: return Color(hex: 0xF08A76)
        case .notDetermined, .unknown: return BenchTheme.tertiary
        }
    }
}

/// While checking, states and time still describe the same, last completed read.
struct PermissionSnapshot: Equatable {
    let states: [PermissionKind: PermissionState]
    let lastCheckedAt: Date?
    let isChecking: Bool
    // Event for this completed verification, never a standing retry policy.
    var retryUnavailableServices: Bool = false
}

/// Only the last two operations can request permission or leave the app. A
/// verification never calls any of them. The completion boundary is the main actor.
struct PermissionSystem {
    var accessibilityTrusted: () -> Bool
    var screenRecordingGranted: () -> Bool = { false }
    var notificationStatus: (@escaping @MainActor (UNAuthorizationStatus) -> Void) -> Void
    var requestNotifications: (@escaping @MainActor () -> Void) -> Void
    var openSettings: (PermissionKind) -> Void

    @MainActor static let live = Self(
        accessibilityTrusted: { AXIsProcessTrusted() },
        screenRecordingGranted: { CGPreflightScreenCaptureAccess() },
        notificationStatus: { completion in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let status = settings.authorizationStatus
                Task { @MainActor in completion(status) }
            }
        },
        requestNotifications: { completion in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                // Consent (or error) is not our source of truth; read settings again.
                Task { @MainActor in completion() }
            }
        },
        openSettings: { kind in
            let isGranted: Bool
            switch kind {
            case .accessibility: isGranted = AXIsProcessTrusted()
            case .screenRecording: isGranted = CGPreflightScreenCaptureAccess()
            case .notifications: isGranted = false
            }
            PermissionTCCResetter.resetStaleEntryIfNeeded(for: kind, isCurrentlyGranted: isGranted) {
                if !NSWorkspace.shared.open(kind.settingsURL) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
                }
                if kind.supportsSettingsDragGuide && !isGranted {
                    PermissionSettingsGuideController.shared.begin(for: kind)
                }
            }
        }
    )
}

@MainActor
final class PermissionCenter: ObservableObject {
    static let shared = PermissionCenter()

    @Published private(set) var snapshot = PermissionSnapshot(states: [:], lastCheckedAt: nil, isChecking: false)
    var states: [PermissionKind: PermissionState] { snapshot.states }
    var lastCheckedAt: Date? { snapshot.lastCheckedAt }
    var isChecking: Bool { snapshot.isChecking }

    typealias VerificationTimeout = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
    private static let readTimeout: TimeInterval = 5

    private let system: PermissionSystem
    private let now: () -> Date
    private let activationCenter: NotificationCenter
    private let scheduleTimeout: VerificationTimeout
    private var observer: NSObjectProtocol?
    private var activeRead: UUID?
    private var needsAnotherRead = false
    private var retryOnCompletion = false
    private var batch: UUID?
    private var cancelTimeout: (() -> Void)?
    private enum NotificationAction: Equatable { case checking(UUID), prompting(UUID) }
    private var notificationAction: NotificationAction?
    private var cancelActionTimeout: (() -> Void)?

    convenience init() {
        self.init(system: .live, activationCenter: .default)
    }

    init(system: PermissionSystem, activationCenter: NotificationCenter, now: @escaping () -> Date = Date.init,
         scheduleTimeout: @escaping VerificationTimeout = { delay, fire in
             let item = DispatchWorkItem { MainActor.assumeIsolated { fire() } }
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
             return { item.cancel() }
         }) {
        self.system = system
        self.activationCenter = activationCenter
        self.now = now
        self.scheduleTimeout = scheduleTimeout
        observer = activationCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // NotificationCenter delivers this observer on OperationQueue.main.
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    deinit {
        cancelTimeout?()
        cancelActionTimeout?()
        if let observer { activationCenter.removeObserver(observer) }
    }

    var grantedCount: Int {
        PermissionKind.supported.filter { state(for: $0) == .granted }.count
    }

    func state(for kind: PermissionKind) -> PermissionState {
        states[kind] ?? .unknown
    }

    /// Explicit "重新检查": a verified snapshot can retry an enabled service that
    /// failed despite having permission. Passive focus changes never ask for this.
    func recheck() {
        retryOnCompletion = true
        refresh()
    }

    /// Passive lifecycle/manual checks share at most one outstanding UN read and
    /// one trailing recheck. A return from Settings during a read invalidates its
    /// old inputs, but repeated key/active events never lose the pending finish.
    func refresh() {
        guard activeRead == nil else {
            needsAnotherRead = true
            return
        }
        let id = UUID()
        activeRead = id
        if batch == nil {
            batch = id
            snapshot = PermissionSnapshot(states: states, lastCheckedAt: lastCheckedAt, isChecking: true)
            // One deadline for the entire batch (not polling); repeated focus
            // changes and an unresponsive UN service must not block AX.
            cancelTimeout = scheduleTimeout(Self.readTimeout) { [weak self] in
                guard let self, self.batch == id else { return }
                self.finishCheck(notifications: .unknown)
            }
        }
        system.notificationStatus { [weak self] status in
            guard let self, self.activeRead == id else { return }
            if self.needsAnotherRead {
                self.needsAnotherRead = false
                self.activeRead = nil
                self.refresh()
            } else {
                self.finishCheck(notifications: PermissionState(notificationStatus: status))
            }
        }
    }

    private func finishCheck(notifications: PermissionState) {
        // Sample synchronous probes at commit, not before waiting for UN.
        let checked: [PermissionKind: PermissionState] = [
            .accessibility: system.accessibilityTrusted() ? .granted : .denied,
            .screenRecording: system.screenRecordingGranted() ? .granted : .denied,
            .notifications: notifications
        ]
        let retry = retryOnCompletion
        retryOnCompletion = false
        needsAnotherRead = false
        activeRead = nil
        batch = nil
        cancelTimeout?()
        cancelTimeout = nil
        snapshot = PermissionSnapshot(states: checked, lastCheckedAt: now(), isChecking: false,
                                      retryUnavailableServices: retry)
        if let activeKind = PermissionSettingsGuideController.shared.activeKind,
           checked[activeKind] == .granted {
            PermissionSettingsGuideController.shared.stop()
        }
    }

    /// Explicit single-kind CTA. Navigating and requesting never grant a state:
    /// only a completed refresh can publish it. There is no automatic next CTA.
    func request(_ kind: PermissionKind) {
        guard kind.canRequest else { return }
        switch kind {
        case .accessibility, .screenRecording:
            // AX / Screen Recording have no "never asked" status. Direct navigation + drag guide
            // also handles stale ad-hoc signatures cleanly.
            openSettings(kind)
        case .notifications:
            // The cached UI state may predate the click. Only a fresh, explicit
            // .notDetermined may prompt; another click can't start a second one.
            guard notificationAction == nil else { return }
            let id = UUID()
            notificationAction = .checking(id)
            cancelActionTimeout = scheduleTimeout(Self.readTimeout) { [weak self] in
                guard let self, self.notificationAction == .checking(id) else { return }
                // No late prompt or unsolicited navigation if the settings read
                // hangs; another explicit click can retry. Never time out consent.
                self.notificationAction = nil
                self.cancelActionTimeout = nil
                self.refresh()
            }
            system.notificationStatus { [weak self] status in
                guard let self, self.notificationAction == .checking(id) else { return }
                self.cancelActionTimeout?()
                self.cancelActionTimeout = nil
                if status == .notDetermined {
                    self.notificationAction = .prompting(id)
                    self.system.requestNotifications { [weak self] in
                        guard let self, self.notificationAction == .prompting(id) else { return }
                        self.notificationAction = nil
                        self.refresh()
                    }
                } else {
                    self.notificationAction = nil
                    self.openSettings(.notifications)
                }
            }
        }
    }

    func openSettings(_ kind: PermissionKind) {
        guard kind.canRequest else { return }
        if case .checking = notificationAction {
            // A later explicit navigation supersedes a pending prompt decision.
            notificationAction = nil
            cancelActionTimeout?()
            cancelActionTimeout = nil
        }
        system.openSettings(kind)
        refresh() // The app/key return also checks again after any change.
    }
}

// MARK: - Permission UI

struct PermissionRow: View {
    @ObservedObject var center: PermissionCenter
    let kind: PermissionKind

    var body: some View {
        HStack(spacing: 12) {
            GlyphTile(symbol: kind.icon, tint: kind.isRequiredNow ? BenchTheme.accent : BenchTheme.tertiary, size: 34, radius: 9)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(kind.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(BenchTheme.text)
                    if !kind.isRequiredNow {
                        InfoPill(text: kind.canRequest ? "按需" : "未启用", tint: BenchTheme.tertiary)
                    }
                }
                Text(kind.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(BenchTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            let state = center.state(for: kind)
            StatusDot(color: state.color)
            Text(state.label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(state.color)
                .frame(width: 48, alignment: .leading)

            if state == .granted {
                Button("系统设置") { center.openSettings(kind) }
                    .buttonStyle(GhostButtonStyle(compact: true))
            } else if kind.canRequest {
                Button("授权") { center.request(kind) }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BenchTheme.text.opacity(0.022))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BenchTheme.stroke, lineWidth: 0.7)
        )
    }
}
