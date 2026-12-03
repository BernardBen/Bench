import AppKit
import Testing
@testable import Bench

@MainActor
struct LaunchpadSpacePolicyTests {
    @Test func bothWindowsRequestManagedSpaceMembershipWithoutFollowingFlags() {
        // This verifies the requested AppKit policy, not WindowServer behavior.
        let forbidden: NSWindow.CollectionBehavior = [
            .canJoinAllSpaces, .moveToActiveSpace, .canJoinAllApplications,
            .fullScreenAuxiliary, .fullScreenPrimary, .stationary, .transient
        ]
        for behavior in [LaunchpadSpacePolicy.mainWindowBehavior,
                         LaunchpadSpacePolicy.indicatorWindowBehavior] {
            #expect(behavior == [.managed])
            #expect(behavior.intersection(forbidden).isEmpty)
        }
    }

    @Test func leavingTheOwningSpaceDismissesThePresentation() {
        #expect(!LaunchpadSpacePolicy.shouldDismiss(windowIsOnActiveSpace: true))
        #expect(LaunchpadSpacePolicy.shouldDismiss(windowIsOnActiveSpace: false))
    }
}
