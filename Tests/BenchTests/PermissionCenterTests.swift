import AppKit
import Combine
import Testing
import UserNotifications
@testable import Bench

/// No shared PermissionCenter, TCC access, notification delivery, or actual window.
@MainActor
private final class PermissionFixture {
    let activation = NotificationCenter()
    var trusted = false
    var time = Date(timeIntervalSince1970: 100)
    var reads: [@MainActor (UNAuthorizationStatus) -> Void] = []
    var prompts: [@MainActor () -> Void] = []
    var timeouts: [@MainActor () -> Void] = []
    var cancelledTimeouts = Set<Int>()
    var opened: [PermissionKind] = []

    func makeCenter() -> PermissionCenter {
        PermissionCenter(system: PermissionSystem(
            accessibilityTrusted: { self.trusted },
            notificationStatus: { self.reads.append($0) },
            requestNotifications: { self.prompts.append($0) },
            openSettings: { self.opened.append($0) }
        ), activationCenter: activation, now: { self.time }, scheduleTimeout: { _, fire in
            let id = self.timeouts.count
            self.timeouts.append(fire)
            return { self.cancelledTimeouts.insert(id) }
        })
    }

    func refocus() {
        activation.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    }
}

@MainActor
struct PermissionCenterTests {
    @Test func grantAndRevokePublishOneCompleteDatedSnapshotWithoutPrompting() {
        let f = PermissionFixture()
        let center = f.makeCenter()
        var seen: [PermissionSnapshot] = []
        let observation = center.$snapshot.sink { seen.append($0) }
        defer { observation.cancel() }

        #expect(center.isChecking && center.lastCheckedAt == nil && center.states.isEmpty)
        f.reads[0](.denied)
        let denied = center.snapshot
        #expect(denied == PermissionSnapshot(states: [.accessibility: .denied, .screenRecording: .denied, .notifications: .denied],
                                             lastCheckedAt: f.time, isChecking: false))

        f.time.addTimeInterval(1)
        f.refocus()
        // While UN is in flight, readers still see the whole previous result.
        #expect(center.isChecking && center.states == denied.states && center.lastCheckedAt == denied.lastCheckedAt)
        f.trusted = true
        f.reads[1](.authorized)
        #expect(center.grantedCount == 2 && center.lastCheckedAt == f.time && !center.isChecking)

        f.time.addTimeInterval(1)
        f.trusted = false
        center.refresh()
        f.reads[2](.denied)
        #expect(center.states == [.accessibility: .denied, .screenRecording: .denied, .notifications: .denied])
        #expect(center.lastCheckedAt == f.time && !center.isChecking)
        #expect(seen.map(\.isChecking) == [true, false, true, false, true, false])
        #expect(seen.filter { !$0.isChecking }.allSatisfy { Set($0.states.keys) == Set(PermissionKind.supported) })
        #expect(f.opened.isEmpty && f.prompts.isEmpty)
    }

    @Test func repeatedRefocusCoalescesAndRejectsStaleRepliesEvenAfterFinishing() {
        let f = PermissionFixture()
        let center = f.makeCenter()
        let oldReply = f.reads[0]
        for _ in 0..<12 { f.refocus(); center.refresh() }
        #expect(f.reads.count == 1)
        oldReply(.denied) // A newer verification is waiting: do not publish this result.
        #expect(f.reads.count == 2 && center.isChecking && center.states.isEmpty)
        oldReply(.authorized) // Duplicate while a newer system read is outstanding.
        #expect(f.reads.count == 2 && center.lastCheckedAt == nil)
        f.reads[1](.provisional)
        let committed = center.snapshot
        #expect(center.state(for: .notifications) == .granted && !center.isChecking)
        f.time.addTimeInterval(1)
        oldReply(.notDetermined)
        f.reads[1](.denied) // Duplicate after completion cannot reset time or state.
        #expect(center.snapshot == committed)
        #expect(f.opened.isEmpty && f.prompts.isEmpty)
    }

    @Test func manualRecheckCarriesExactlyOneServiceRetryThroughOverlappingFocusEvents() {
        let f = PermissionFixture()
        let center = f.makeCenter()
        var seen: [PermissionSnapshot] = []
        let observation = center.$snapshot.sink { seen.append($0) }
        defer { observation.cancel() }

        f.reads[0](.denied)
        f.refocus()          // Automatic verification already in progress.
        center.recheck()     // One user intent, even if clicked twice before completion.
        center.recheck()
        f.refocus()
        #expect(!center.snapshot.retryUnavailableServices)
        f.reads[1](.denied)  // Superseded by manual/return; no stale retry.
        #expect(!center.snapshot.retryUnavailableServices && center.isChecking)
        f.reads[2](.authorized)
        #expect(center.snapshot.retryUnavailableServices && !center.isChecking)
        f.refocus()
        f.reads[3](.authorized)
        let retried = seen.filter(\.retryUnavailableServices)
        #expect(retried.count == 1 && retried.first?.isChecking == false)
        #expect(!center.snapshot.retryUnavailableServices)
        #expect(f.prompts.isEmpty && f.opened.isEmpty)
    }

    @Test func unresponsiveUNDoesNotBlockIndependentPermissionsOrAcceptLateCallbacks() {
        let f = PermissionFixture()
        let center = f.makeCenter()
        let stale = f.reads[0]
        center.recheck()
        f.refocus()
        f.trusted = true
        f.timeouts[0]() // Advance the injected deadline; no real sleep.
        #expect(!center.isChecking && center.lastCheckedAt == f.time && center.snapshot.retryUnavailableServices)
        #expect(center.states == [.accessibility: .granted, .screenRecording: .denied, .notifications: .unknown])
        #expect(f.cancelledTimeouts == [0])
        center.refresh()
        f.timeouts[0]() // Queued old deadline and UN callback cannot end the new read.
        stale(.authorized)
        #expect(center.isChecking && !center.snapshot.retryUnavailableServices)
        f.reads[1](.denied)
        f.timeouts[1]()
        #expect(!center.isChecking && center.state(for: .notifications) == .denied)
        #expect(f.cancelledTimeouts == [0, 1] && f.reads.count == 2)
        #expect(f.prompts.isEmpty && f.opened.isEmpty)
    }

    @Test func notificationCTARechecksLiveStatusAndPromptResultIsNotAGrant() {
        let f = PermissionFixture()
        let center = f.makeCenter()
        f.reads[0](.denied)

        center.request(.notifications)
        center.request(.notifications)
        #expect(f.reads.count == 2 && f.prompts.isEmpty)
        f.reads[1](.notDetermined) // Current settings changed since the visible snapshot.
        f.reads[1](.notDetermined)
        center.request(.notifications)
        #expect(f.reads.count == 2 && f.prompts.count == 1 && f.opened.isEmpty)
        f.prompts[0]() // Ignore the prompt outcome; the next real probe decides.
        #expect(center.isChecking && center.state(for: .notifications) == .denied)
        f.prompts[0]() // A late callback must not supersede the new verification.
        f.reads[2](.notDetermined)
        #expect(!center.isChecking && center.state(for: .notifications) == .notDetermined)

        center.request(.notifications)
        f.reads[3](.denied) // Previously denied: go to Settings instead of re-prompting.
        #expect(f.opened == [.notifications] && f.prompts.count == 1)
        f.reads[4](.denied)
        #expect(center.state(for: .notifications) == .denied && !center.isChecking)
        f.refocus()
        f.reads[5](.authorized)
        #expect(center.state(for: .notifications) == .granted)
    }

    @Test func timedOutOrSupersededUserActionCannotRaiseALatePrompt() {
        let f = PermissionFixture()
        let center = f.makeCenter()
        f.reads[0](.notDetermined)
        center.request(.notifications)
        f.timeouts[1]() // No settings reply to the explicit CTA.
        f.reads[1](.notDetermined)
        f.reads[2](.notDetermined)
        #expect(f.prompts.isEmpty && f.opened.isEmpty && !center.isChecking)

        center.request(.notifications) // Timed-out CTA is retryable.
        center.openSettings(.accessibility) // A newer explicit action supersedes it.
        f.reads[3](.notDetermined)
        f.reads[4](.notDetermined)
        #expect(f.prompts.isEmpty && f.opened == [.accessibility])
        center.request(.notifications)
        f.reads[5](.notDetermined)
        #expect(f.prompts.count == 1)
    }

    @Test func settingsCTAsArePerKindAndNeverInferAGrant() {
        let f = PermissionFixture()
        let center = f.makeCenter()
        f.reads[0](.notDetermined)

        center.openSettings(.notifications) // Even first time, this only navigates.
        f.reads[1](.notDetermined)
        #expect(f.opened == [.notifications] && f.prompts.isEmpty)
        center.request(.accessibility) // Navigation never implies a grant.
        f.reads[2](.denied)
        #expect(f.opened == [.notifications, .accessibility] && center.state(for: .accessibility) == .denied)
        #expect(!center.isChecking && f.prompts.isEmpty)
    }

    @Test func pendingCallbacksDoNotKeepTheCenterOrRefocusObserverAlive() {
        let f = PermissionFixture()
        var center: PermissionCenter? = f.makeCenter()
        weak var weakCenter = center
        center?.request(.notifications)
        center = nil
        #expect(weakCenter == nil)
        f.reads[0](.denied)
        f.reads[1](.notDetermined)
        f.refocus()
        #expect(f.reads.count == 2 && f.opened.isEmpty && f.prompts.isEmpty)
    }

    @Test func benchNotifySubmitIfAuthorizedRespectsStatusAndCancellation() {
        for (status, expected): (UNAuthorizationStatus, BenchNotify.Delivery) in [
            (.denied, .denied),
            (.notDetermined, .notDetermined)
        ] {
            var enqueued = false
            var result: BenchNotify.Delivery?
            BenchNotify.submitIfAuthorized(status, ifCurrent: { true }, enqueue: { _ in enqueued = true }) {
                result = $0
            }
            #expect(!enqueued && result == expected)
        }

        var cancelledEnqueue = false
        var cancelledResult: BenchNotify.Delivery?
        BenchNotify.submitIfAuthorized(.authorized, ifCurrent: { false }, enqueue: { _ in cancelledEnqueue = true }) {
            cancelledResult = $0
        }
        #expect(!cancelledEnqueue && cancelledResult == .cancelled)

        for status: UNAuthorizationStatus in [.authorized, .provisional] {
            var reply: (@MainActor (Error?) -> Void)?
            var result: BenchNotify.Delivery?
            BenchNotify.submitIfAuthorized(status, ifCurrent: { true }, enqueue: { reply = $0 }) {
                result = $0
            }
            reply?(nil)
            #expect(result == .accepted)
        }

        var deniedReply: (@MainActor (Error?) -> Void)?
        var deniedResult: BenchNotify.Delivery?
        BenchNotify.submitIfAuthorized(.authorized, ifCurrent: { true }, enqueue: { deniedReply = $0 }) {
            deniedResult = $0
        }
        deniedReply?(NSError(domain: UNErrorDomain, code: UNError.Code.notificationsNotAllowed.rawValue))
        #expect(deniedResult == .denied)

        var failedReply: (@MainActor (Error?) -> Void)?
        var failedResult: BenchNotify.Delivery?
        BenchNotify.submitIfAuthorized(.authorized, ifCurrent: { true }, enqueue: { failedReply = $0 }) {
            failedResult = $0
        }
        failedReply?(NSError(domain: "FixtureDelivery", code: 42))
        if case .failed(let message) = failedResult {
            #expect(message.contains("FixtureDelivery 42"))
        } else {
            Issue.record("Expected failed delivery, got \(String(describing: failedResult))")
        }
    }
}
