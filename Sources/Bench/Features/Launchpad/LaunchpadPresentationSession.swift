import Foundation

/// Pure lifecycle identity. An animation/notification from an earlier opening
/// must never activate, close or reset the next opening.
struct LaunchpadPresentationSession {
    enum Phase: Equatable { case closed, opening, open, closing }
    private(set) var phase: Phase = .closed
    private(set) var id: UUID?

    mutating func beginOpening() -> UUID? {
        guard phase == .closed else { return nil }
        let newID = UUID()
        id = newID
        phase = .opening
        return newID
    }

    @discardableResult
    mutating func markOpen(_ session: UUID) -> Bool {
        guard id == session, phase == .opening else { return false }
        phase = .open
        return true
    }

    mutating func beginClosing() -> UUID? {
        guard let id, phase == .opening || phase == .open else { return nil }
        phase = .closing
        return id
    }

    @discardableResult
    mutating func finishClosing(_ session: UUID) -> Bool {
        guard id == session, phase == .closing else { return false }
        phase = .closed
        id = nil
        return true
    }

    func acceptsInput(session: UUID) -> Bool {
        id == session && (phase == .opening || phase == .open)
    }

    mutating func terminate() {
        phase = .closed
        id = nil
    }
}
