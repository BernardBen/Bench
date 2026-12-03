import AppKit

/// Pure token gate: foreground identity alone never commits a presentation.
struct LaunchpadActivationRequest {
    private(set) var pending: UUID?
    mutating func begin() -> UUID? {
        guard pending == nil else { return nil }
        let id = UUID()
        pending = id
        return id
    }
    mutating func consume(_ id: UUID, isActive: Bool) -> Bool {
        guard isActive, pending == id else { return false }
        pending = nil
        return true
    }
    mutating func cancel(_ id: UUID) {
        if pending == id { pending = nil }
    }
}

/// Preserve genuine Dock reopen semantics while identifying our own delayed
/// reopen events, including events arriving after cancellation or timeout.
enum LaunchpadActivationReopen {
    static let marker: AEKeyword = 0x426E4C50 // BnLP
    static let settingsMarker: AEKeyword = 0x426E5354 // BnST; never a Dock or Launchpad request
    static func event(request: UUID, marker: AEKeyword = LaunchpadActivationReopen.marker) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: 0x61657674, eventID: 0x72617070,
                                          targetDescriptor: nil, returnID: -1, transactionID: 0)
        event.setParam(NSAppleEventDescriptor(string: request.uuidString), forKeyword: marker)
        return event
    }
    static func request(in event: NSAppleEventDescriptor?, marker: AEKeyword = LaunchpadActivationReopen.marker) -> UUID? {
        guard let value = event?.paramDescriptor(forKeyword: marker)?.stringValue else { return nil }
        return UUID(uuidString: value)
    }
}

@MainActor
final class LaunchpadActivationCoordinator {
    private var request = LaunchpadActivationRequest()
    private var timeout: DispatchWorkItem?
    private var activeObserver: NSObjectProtocol?
    private var ready: ((NSRunningApplication?) -> Void)?
    private var previousApplication: NSRunningApplication?
    var isPending: Bool { request.pending != nil }

    private let reopenMarker: AEKeyword
    private let readyToPresent: @MainActor () -> Bool

    init(reopenMarker: AEKeyword = LaunchpadActivationReopen.marker,
         readyToPresent: @escaping @MainActor () -> Bool = { NSApp.isActive }) {
        self.reopenMarker = reopenMarker
        self.readyToPresent = readyToPresent
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: NSApp, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
        }
    }
    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        timeout?.cancel()
    }

    func activate(previous: NSRunningApplication? = nil, ready: @escaping (NSRunningApplication?) -> Void) {
        guard let id = request.begin() else { return }
        self.ready = ready
        let foreground = NSWorkspace.shared.frontmostApplication
        previousApplication = previous ?? (foreground?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : foreground)
        LaunchpadMenuTrace.record("activation.requested", fields: ["request": id.uuidString])
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.begin(id) }
        }
    }

    private func begin(_ id: UUID) {
        guard request.pending == id else { return }
        if readyToPresent() { finish(id); return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        configuration.appleEvent = LaunchpadActivationReopen.event(request: id, marker: reopenMarker)
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.request.pending == id else { return }
                LaunchpadMenuTrace.record("activation.timeout", fields: ["request": id.uuidString])
                self.cancel()
            }
        }
        timeout = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: item)
        LaunchpadMenuTrace.record("activation.workspaceRequested", fields: ["request": id.uuidString])
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self] application, error in
            Task { @MainActor in
                guard let self, self.request.pending == id else { return }
                guard error == nil,
                      application?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
                      application?.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL else {
                    LaunchpadMenuTrace.record("activation.failed", fields: ["error": error?.localizedDescription ?? "unexpected application"])
                    self.cancel()
                    return
                }
                self.resume()
            }
        }
    }

    func resume(markedRequest id: UUID) {
        guard request.pending == id else { return }
        resume()
    }

    func resume() {
        guard let id = request.pending else { return }
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.finish(id) }
        }
    }

    private func finish(_ id: UUID) {
        guard request.consume(id, isActive: readyToPresent()) else { return }
        timeout?.cancel()
        timeout = nil
        let completion = ready
        let previous = previousApplication
        ready = nil
        previousApplication = nil
        LaunchpadMenuTrace.record("activation.ready", fields: ["request": id.uuidString])
        completion?(previous)
    }

    func cancel() {
        if let id = request.pending { request.cancel(id) }
        timeout?.cancel()
        timeout = nil
        ready = nil
        previousApplication = nil
    }
}
