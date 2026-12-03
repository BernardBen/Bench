import AppKit
import Testing
@testable import Bench

struct LaunchpadActivationTests {
    @Test func waitsForActualActiveAndConsumesExactlyOnce() throws {
        var gate = LaunchpadActivationRequest()
        let value = gate.begin()
        let id = try #require(value)
        let inactive = gate.consume(id, isActive: false)
        #expect(!inactive)
        #expect(gate.pending == id)
        let active = gate.consume(id, isActive: true)
        let duplicate = gate.consume(id, isActive: true)
        #expect(active)
        #expect(!duplicate)
        #expect(gate.pending == nil)
    }
    @Test func cancellationRejectsLateActivation() throws {
        var gate = LaunchpadActivationRequest()
        let value = gate.begin()
        let id = try #require(value)
        gate.cancel(id)
        let late = gate.consume(id, isActive: true)
        #expect(!late)
    }
    @Test func staleCompletionAndCancelDoNotAffectNewRequest() throws {
        var gate = LaunchpadActivationRequest()
        let first = gate.begin()
        let old = try #require(first)
        gate.cancel(old)
        let second = gate.begin()
        let fresh = try #require(second)
        gate.cancel(old)
        let stale = gate.consume(old, isActive: true)
        let current = gate.consume(fresh, isActive: true)
        #expect(!stale)
        #expect(current)
    }
    @Test func repeatedRequestsKeepOriginalToken() throws {
        var gate = LaunchpadActivationRequest()
        let first = gate.begin()
        let id = try #require(first)
        let repeatRequest = gate.begin()
        #expect(repeatRequest == nil)
        #expect(gate.pending == id)
    }
    @Test func selfReopenHasIdentifiableTokenEvenAfterCancellation() {
        let id = UUID()
        let event = LaunchpadActivationReopen.event(request: id)
        #expect(event.eventClass == 0x61657674)
        #expect(event.eventID == 0x72617070)
        #expect(LaunchpadActivationReopen.request(in: event) == id)
    }
    @Test func settingsAndLaunchpadReopensAreDistinctFromEachOtherAndTheDock() {
        let id = UUID()
        let marker = LaunchpadActivationReopen.settingsMarker
        let settings = LaunchpadActivationReopen.event(request: id, marker: marker)
        let launchpad = LaunchpadActivationReopen.event(request: id)
        #expect(LaunchpadActivationReopen.request(in: settings, marker: marker) == id)
        #expect(LaunchpadActivationReopen.request(in: settings) == nil)
        #expect(LaunchpadActivationReopen.request(in: launchpad, marker: marker) == nil)
        #expect(LaunchpadActivationReopen.request(in: nil, marker: marker) == nil)
    }

    @Test func realDockReopenAndMissingEventRemainUntagged() {
        let event = NSAppleEventDescriptor(eventClass: 0x61657674, eventID: 0x72617070,
                                          targetDescriptor: nil, returnID: -1, transactionID: 0)
        #expect(LaunchpadActivationReopen.request(in: event) == nil)
        #expect(LaunchpadActivationReopen.request(in: nil) == nil)
    }
}
