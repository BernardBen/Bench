import Foundation
import IOKit.hidsystem

enum MouseSpeedPreset: String, CaseIterable, Identifiable {
    case precision
    case standard
    case fast
    case turbo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .precision: return "精细（低速）"
        case .standard: return "标准（默认）"
        case .fast: return "快速（高敏）"
        case .turbo: return "极速（超高敏）"
        }
    }

    var shortTitle: String {
        switch self {
        case .precision: return "精细"
        case .standard: return "标准"
        case .fast: return "快速"
        case .turbo: return "极速"
        }
    }

    /// macOS IOKit `HIDMouseAcceleration` scale value (tuned for modern Retina / HiDPI displays).
    var speed: Double {
        switch self {
        case .precision: return 1.0
        case .standard: return 1.75
        case .fast: return 2.5
        case .turbo: return 3.25
        }
    }

    static func nearest(to value: Double) -> MouseSpeedPreset {
        allCases.min(by: { abs($0.speed - value) < abs($1.speed - value) }) ?? .standard
    }
}

/// Adjusts macOS external mouse pointer acceleration (`HIDMouseAcceleration`).
/// Requires zero Accessibility/InputMonitoring permissions, leaves Trackpad untouched,
/// and never conflicts with vendor background daemons.
@MainActor
final class MouseSensitivityController {
    static let live = MouseSensitivityController(
        getSpeed: {
            let handle = NXOpenEventStatus()
            defer { NXCloseEventStatus(handle) }
            var val: Double = -1
            let kr = IOHIDGetAccelerationWithKey(handle, kIOHIDMouseAccelerationTypeKey as CFString, &val)
            return kr == KERN_SUCCESS ? val : nil
        },
        setSpeed: { speed in
            let handle = NXOpenEventStatus()
            defer { NXCloseEventStatus(handle) }
            let kr = IOHIDSetAccelerationWithKey(handle, kIOHIDMouseAccelerationTypeKey as CFString, speed)
            return kr == KERN_SUCCESS
        }
    )

    private let getSpeed: () -> Double?
    private let setSpeed: (Double) -> Bool

    init(getSpeed: @escaping () -> Double?, setSpeed: @escaping (Double) -> Bool) {
        self.getSpeed = getSpeed
        self.setSpeed = setSpeed
    }

    func currentSpeed() -> Double? {
        getSpeed()
    }

    func currentPreset() -> MouseSpeedPreset {
        guard let speed = getSpeed() else { return .standard }
        return MouseSpeedPreset.nearest(to: speed)
    }

    @discardableResult
    func apply(_ preset: MouseSpeedPreset) -> Bool {
        setSpeed(preset.speed)
    }

    @discardableResult
    func nextPreset() -> MouseSpeedPreset {
        let all = MouseSpeedPreset.allCases
        let current = currentPreset()
        let nextIndex = ((all.firstIndex(of: current) ?? 0) + 1) % all.count
        let next = all[nextIndex]
        _ = apply(next)
        return next
    }
}
