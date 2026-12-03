import AppKit
import Testing
@testable import Bench

private actor CatalogGate {
    var next = 0
    var pending: [Int: CheckedContinuation<[LaunchpadApp], Never>] = [:]
    var entered: Set<Int> = []
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    func scan() async -> [LaunchpadApp] {
        let id = next
        next += 1
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            entered.insert(id)
            waiters.removeValue(forKey: id)?.resume()
        }
    }
    func waitFor(_ id: Int) async {
        if entered.contains(id) { return }
        await withCheckedContinuation { waiters[id] = $0 }
    }
    func finish(_ id: Int, apps: [LaunchpadApp]) {
        pending.removeValue(forKey: id)?.resume(returning: apps)
    }
}

@MainActor
private final class CatalogTestPresenter: LaunchpadPresenting {
    func show(controller: LaunchpadController, session: UUID, onReady: (Int) -> Void,
              onInput: @escaping (LaunchpadWindowInput) -> Bool,
              onDeactivate: @escaping () -> Void) -> Bool { onReady(17); return true }
    func hide(animated: Bool, completion: @escaping () -> Void) { completion() }
    func closeImmediately() {}
}

@MainActor
struct LaunchpadCatalogRefreshTests {
    private func make(_ gate: CatalogGate) -> LaunchpadController {
        LaunchpadController(enabled: true, presenter: CatalogTestPresenter(), catalog: { [] },
                            iconLoader: { _ in NSImage(size: .zero) }, saveEnabled: { _ in },
                            applyPolicy: { _, _ in }, launchApplication: { _ in },
                            schedule: { _, _ in {} }, clock: { 0 },
                            asyncCatalog: { await gate.scan() })
    }
    private func app(_ name: String) -> LaunchpadApp {
        LaunchpadApp(id: name, url: URL(fileURLWithPath: "/fixture/\(name).app"), name: name, keywords: [])
    }

    @Test func newestRefreshWinsEvenIfCancelledOldScanReturnsLast() async {
        let gate = CatalogGate()
        let controller = make(gate)
        controller.reload()
        let first = controller.catalogTask!
        await gate.waitFor(0)
        controller.reload()
        let second = controller.catalogTask!
        await gate.waitFor(1)
        await gate.finish(1, apps: [app("new")])
        await second.value
        await gate.finish(0, apps: [app("old")])
        await first.value
        #expect(controller.apps.map(\.name) == ["new"])
    }

    @Test func shutdownDiscardsLateCatalogAndNextShowRefreshes() async {
        let gate = CatalogGate()
        let controller = make(gate)
        controller.show()
        let first = controller.catalogTask!
        await gate.waitFor(0)
        controller.shutdown()
        await gate.finish(0, apps: [app("late")])
        await first.value
        #expect(controller.apps.isEmpty)
        controller.show()
        let second = controller.catalogTask!
        await gate.waitFor(1)
        await gate.finish(1, apps: [app("installed later")])
        await second.value
        #expect(controller.apps.map(\.name) == ["installed later"])
        controller.shutdown()
    }
}
