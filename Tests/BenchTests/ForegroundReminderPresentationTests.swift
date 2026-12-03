import Testing
import UserNotifications
@testable import Bench

struct ForegroundReminderPresentationTests {
    @Test func onlyBatteryAndUserTestCanPresentInForeground() {
        for id in ["bt-battery-test-device", "bench-permissions-test"] {
            let options = ForegroundReminderPresenter.options(for: id)
            #expect(options.contains(.banner) && options.contains(.list) && options.contains(.sound))
        }
        for id in ["", "another-module", "mouse-battery-test-device", "bench-permissions-test-extra"] {
            #expect(ForegroundReminderPresenter.options(for: id).isEmpty)
        }
    }
}
