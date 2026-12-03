import Testing
@testable import Bench

@MainActor
struct MouseSensitivityTests {
    @Test func nearestMatchesEachPresetRange() {
        #expect(MouseSpeedPreset.nearest(to: 0.05) == .precision)
        #expect(MouseSpeedPreset.nearest(to: 0.6875) == .standard)
        #expect(MouseSpeedPreset.nearest(to: 1.45) == .fast)
        #expect(MouseSpeedPreset.nearest(to: 2.8) == .turbo)
    }

    @Test func controllerReadsAppliesAndCyclesWithoutTouchingSystem() {
        var storedSpeed: Double? = 0.6875
        let controller = MouseSensitivityController(
            getSpeed: { storedSpeed },
            setSpeed: { value in
                storedSpeed = value
                return true
            }
        )

        #expect(controller.currentPreset() == .standard)
        #expect(controller.apply(.fast))
        #expect(storedSpeed == MouseSpeedPreset.fast.speed)
        #expect(controller.currentPreset() == .fast)

        let next = controller.nextPreset()
        #expect(next == .turbo)
        #expect(storedSpeed == MouseSpeedPreset.turbo.speed)

        let wrapped = controller.nextPreset()
        #expect(wrapped == .precision)
        #expect(storedSpeed == MouseSpeedPreset.precision.speed)
    }

    @Test func nilSpeedFallsBackToStandardPreset() {
        let controller = MouseSensitivityController(
            getSpeed: { nil },
            setSpeed: { _ in false }
        )
        #expect(controller.currentSpeed() == nil)
        #expect(controller.currentPreset() == .standard)
        #expect(!controller.apply(.turbo))
    }
}
