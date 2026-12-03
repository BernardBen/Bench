import AppKit
import Combine
import Testing
@testable import Bench

@MainActor
private final class RecordingIconLoader {
    var loadedIDs: [String] = []
    var onLoad: ((LaunchpadApp) -> Void)?

    func load(_ app: LaunchpadApp) -> NSImage {
        loadedIDs.append(app.id)
        onLoad?(app)
        // In-memory fixtures only: no NSWorkspace, bundle lookup, or disk access.
        return NSImage(size: NSSize(width: 1, height: 1))
    }
}

/// Deliberately ignores Task cancellation until a gate is opened, modelling a
/// filesystem/icon worker that cannot interrupt an already-running extraction.
/// Start notifications and explicit releases are deterministic; no timer sleeps.
private actor GatedIconDataLoader {
    private var pending: [String: [CheckedContinuation<Data?, Never>]] = [:]
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var open = false
    private var active = 0
    private(set) var peakActive = 0
    private(set) var startedIDs: [String] = []
    private let result: Data?

    init(result: Data? = nil) { self.result = result }

    func load(_ app: LaunchpadApp) async -> Data? {
        startedIDs.append(app.id)
        active += 1
        peakActive = max(peakActive, active)
        if open {
            active -= 1
            notifyStarts()
            return result
        }
        return await withCheckedContinuation { continuation in
            pending[app.id, default: []].append(continuation)
            notifyStarts()
        }
    }

    func waitForStarts(_ count: Int) async {
        guard startedIDs.count < count else { return }
        await withCheckedContinuation { startWaiters.append((count, $0)) }
    }

    func release(_ id: String) {
        guard var continuations = pending[id], !continuations.isEmpty else { return }
        let continuation = continuations.removeFirst()
        pending[id] = continuations.isEmpty ? nil : continuations
        active -= 1
        continuation.resume(returning: result)
    }

    func releaseAllAndOpen() {
        open = true
        let continuations = pending.values.flatMap { $0 }
        pending.removeAll()
        active -= continuations.count
        for continuation in continuations { continuation.resume(returning: result) }
    }

    private func notifyStarts() {
        let ready = startWaiters.filter { $0.0 <= startedIDs.count }
        startWaiters.removeAll { $0.0 <= startedIDs.count }
        for (_, continuation) in ready { continuation.resume() }
    }
}

@MainActor
struct LaunchpadIconCacheTests {
    @Test func oneHundredTenRequestsKeepOnlyFirstOneHundredFiveUniqueIDs() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(loader: { loader.load($0) })
        let apps = makeApps(110)
        var publishedCounts: [Int] = []
        let observation = cache.$images.sink { publishedCounts.append($0.count) }

        await cache.prepare(apps: apps)

        #expect(cache.capacity == 105)
        #expect(loader.loadedIDs == apps.prefix(105).map(\.id))
        #expect(Set(cache.images.keys) == Set(apps.prefix(105).map(\.id)))
        #expect(publishedCounts.allSatisfy { $0 <= 105 })
        #expect(cache.cachedIcon(for: apps[105]) == nil)
        observation.cancel()
    }

    @Test func synchronousImmediatePreparationPublishesOneBatch() {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(maxCount: 35, loader: { loader.load($0) })
        var publicationCount = 0
        let observation = cache.$images.sink { _ in publicationCount += 1 }

        #expect(cache.prepareSynchronouslyIfAvailable(apps: makeApps(35)))
        #expect(loader.loadedIDs.count == 35)
        #expect(cache.images.count == 35)
        #expect(publicationCount == 2) // initial value + one atomic publication
        observation.cancel()
    }

    @Test func duplicateIDsLoadOnceAndDoNotConsumeExtraCapacity() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(maxCount: 2, loader: { loader.load($0) })
        let apps = makeApps(3)

        await cache.prepare(apps: [apps[0], apps[0], apps[1], apps[1], apps[2]])
        await cache.prepare(apps: [apps[1], apps[0], apps[0]])

        #expect(loader.loadedIDs == [apps[0].id, apps[1].id])
        #expect(Set(cache.images.keys) == Set(apps.prefix(2).map(\.id)))
    }

    @Test func warmIconsRemainVisibleUntilAtomicReplacementIsPublished() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(maxCount: 2, loader: { loader.load($0) })
        let apps = makeApps(3)
        await cache.prepare(apps: Array(apps.prefix(2)))
        let retainedIcon = cache.cachedIcon(for: apps[1])
        loader.onLoad = { [weak cache] _ in
            // The miss is staged. A visible icon is not evicted while the new
            // request is still loading, so a transition never shows a hole.
            #expect(cache?.cachedIcon(for: apps[0]) != nil)
            #expect(cache?.images.count == 2)
        }

        await cache.prepare(apps: Array(apps.suffix(2)))

        #expect(loader.loadedIDs == apps.map(\.id))
        #expect(cache.cachedIcon(for: apps[1]) === retainedIcon)
        #expect(Set(cache.images.keys) == Set(apps.suffix(2).map(\.id)))
        #expect(cache.hasIcons(for: Array(apps.suffix(2))))
        // An empty request no longer flushes warm LRU entries; cancelAndClear
        // is the explicit lifecycle boundary for dropping them.
        await cache.prepare(apps: [])
        #expect(cache.images.count == 2)
        cache.cancelAndClear()
        #expect(cache.images.isEmpty)
        #expect(loader.loadedIDs.count == 3)
    }

    @Test func repeatedReadMissesNeitherLoadNorPublish() {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(loader: { loader.load($0) })
        let app = makeApps(1)[0]
        var publicationCount = 0
        let observation = cache.$images.sink { _ in publicationCount += 1 }
        let initialPublicationCount = publicationCount

        for _ in 0..<10 {
            #expect(cache.cachedIcon(for: app) == nil)
        }

        #expect(loader.loadedIDs.isEmpty)
        #expect(cache.images.isEmpty)
        #expect(publicationCount == initialPublicationCount)
        observation.cancel()
    }

    @Test func sameIDWithChangedNameReusesIcon() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(loader: { loader.load($0) })
        let original = makeApps(1)[0]
        let renamed = LaunchpadApp(id: original.id, url: original.url,
                                   name: "New display name", keywords: ["new"])
        await cache.prepare(apps: [original])
        let originalIcon = cache.cachedIcon(for: original)

        await cache.prepare(apps: [renamed])

        #expect(loader.loadedIDs == [original.id])
        #expect(cache.cachedIcon(for: renamed) === originalIcon)
    }

    @Test func cancelledTaskCannotReinsertAfterClear() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(loader: { loader.load($0) })
        let apps = makeApps(3)
        var task: Task<Void, Never>?
        // Cancellation is triggered at an exact loader boundary, not by sleeps
        // or assumptions about how many times the executor honors Task.yield().
        loader.onLoad = { [weak cache] _ in
            task?.cancel()
            cache?.cancelAndClear()
        }
        task = Task { await cache.prepare(apps: apps) }
        await task?.value

        #expect(task?.isCancelled == true)
        #expect(loader.loadedIDs == [apps[0].id])
        #expect(cache.images.isEmpty)
        loader.onLoad = nil
        await cache.prepare(apps: [apps[2]])
        #expect(Set(cache.images.keys) == [apps[2].id])
    }

    @Test func cancellationAloneStopsTheCurrentLoadAndRemainingIcons() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(loader: { loader.load($0) })
        let apps = makeApps(3)
        var task: Task<Void, Never>?
        loader.onLoad = { _ in task?.cancel() }
        task = Task { await cache.prepare(apps: apps) }
        await task?.value

        #expect(loader.loadedIDs == [apps[0].id])
        #expect(cache.images.isEmpty)
        loader.onLoad = nil
    }

    @Test func clearInvalidatesGenerationEvenWithoutTaskCancellation() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(loader: { loader.load($0) })
        let apps = makeApps(3)
        loader.onLoad = { [weak cache] _ in cache?.cancelAndClear() }

        await cache.prepare(apps: apps)

        #expect(loader.loadedIDs == [apps[0].id])
        #expect(cache.images.isEmpty)
        loader.onLoad = nil
        await cache.prepare(apps: [apps[1]])
        #expect(Set(cache.images.keys) == [apps[1].id])
    }

    @Test func alreadyCancelledPreparationDoesNotEvictOrLoad() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(loader: { loader.load($0) })
        let apps = makeApps(2)
        await cache.prepare(apps: [apps[0]])
        let task = Task { await cache.prepare(apps: [apps[1]]) }
        // This main-actor test has not suspended since creating the child task,
        // so cancellation deterministically happens before preparation starts.
        task.cancel()
        await task.value

        #expect(loader.loadedIDs == [apps[0].id])
        #expect(Set(cache.images.keys) == [apps[0].id])
    }

    @Test(arguments: [0, -1, Int.min])
    func nonpositiveCapacityLoadsNothing(maxCount: Int) async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(maxCount: maxCount, loader: { loader.load($0) })

        await cache.prepare(apps: makeApps(3))

        #expect(cache.capacity == 0)
        #expect(cache.images.isEmpty)
        #expect(loader.loadedIDs.isEmpty)
    }

    @Test func pinsSurviveOversizedRequestsAndUnpinAllowsLRUEviction() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(maxCount: 3, loader: { loader.load($0) })
        let apps = makeApps(5)
        await cache.prepare(apps: Array(apps.prefix(3)))
        let source = cache.cachedIcon(for: apps[0])
        cache.setPinnedApps([apps[0], apps[0]])

        await cache.prepare(apps: [apps[3], apps[4], apps[1], apps[2]])

        #expect(cache.images.count == 3)
        #expect(cache.cachedIcon(for: apps[0]) === source)
        #expect(cache.hasIcons(for: [apps[0], apps[3], apps[4]]))
        #expect(loader.loadedIDs == apps.map(\.id))
        cache.setPinnedApps([])
        await cache.prepare(apps: [apps[1], apps[3], apps[4]])
        #expect(cache.cachedIcon(for: apps[0]) == nil)
        #expect(cache.hasIcons(for: [apps[1], apps[3], apps[4]]))
        #expect(cache.images.count == 3)
    }

    @Test func warmBackAndForthAndCancelPendingDoNotReloadOrPublish() async {
        let loader = RecordingIconLoader()
        let cache = LaunchpadIconCache(maxCount: 4, loader: { loader.load($0) })
        let apps = makeApps(4)
        await cache.prepare(apps: Array(apps.prefix(2)))
        await cache.prepare(apps: Array(apps.suffix(2)))
        let originals = apps.map { cache.cachedIcon(for: $0) }
        var publications = 0
        let observation = cache.$images.sink { _ in publications += 1 }

        cache.cancelPendingLoads()
        for page in [Array(apps.prefix(2)), Array(apps.suffix(2)), []] {
            await cache.prepare(apps: page)
            #expect(cache.hasIcons(for: apps))
        }

        #expect(loader.loadedIDs == apps.map(\.id))
        #expect(publications == 1)
        for (app, original) in zip(apps, originals) {
            #expect(cache.cachedIcon(for: app) === original)
        }
        observation.cancel()
    }

    @Test func asyncBatchesAreBoundedAndPublishOnlyAFewTimes() async {
        let gate = GatedIconDataLoader()
        let cache = makeAsyncCache(gate, capacity: 35)
        let apps = makeApps(40)
        var counts: [Int] = []
        let observation = cache.$images.sink { counts.append($0.count) }
        let task = Task { await cache.prepare(apps: apps) }
        await gate.waitForStarts(4)

        #expect(await gate.startedIDs.count == 4)
        #expect(cache.images.isEmpty)
        await gate.releaseAllAndOpen()
        await task.value

        #expect(await gate.peakActive <= 4)
        #expect(await gate.startedIDs.count == 35)
        #expect(cache.hasIcons(for: Array(apps.prefix(35))))
        #expect(cache.images.count == 35)
        #expect(counts.allSatisfy { $0 <= 35 })
        #expect(counts.count <= 3) // initial + 32 + remaining 3, not 35 publishes
        observation.cancel()
    }

    @Test func overlappingRequestsAdoptInflightIconsWithoutCancellingOrRestarting() async {
        let gate = GatedIconDataLoader()
        let cache = makeAsyncCache(gate, capacity: 8)
        let apps = makeApps(7)
        let first = Task { await cache.prepare(apps: Array(apps.prefix(6))) }
        await gate.waitForStarts(4)
        let second = Task { await cache.prepare(apps: Array(apps[2...6])) }
        // A newer request releases the older waiter, without waiting for or
        // cancelling the four physical loads that are currently gated.
        await first.value
        first.cancel()
        #expect(await gate.startedIDs.count == 4)

        await gate.releaseAllAndOpen()
        await second.value

        let started = await gate.startedIDs
        #expect(started.count == Set(started).count)
        #expect(Set(started) == Set(apps.map(\.id)))
        #expect(await gate.peakActive <= 4)
        #expect(cache.hasIcons(for: Array(apps[2...6])))
        #expect(cache.cachedIcon(for: apps[0]) == nil)
    }

    @Test func cancelledOldCallerCannotCancelNewSharedTarget() async {
        let gate = GatedIconDataLoader()
        let cache = makeAsyncCache(gate, capacity: 8)
        let apps = makeApps(5)
        let first = Task { await cache.prepare(apps: Array(apps.prefix(4))) }
        await gate.waitForStarts(4)
        first.cancel()
        let second = Task { await cache.prepare(apps: Array(apps[1...4])) }
        // Whether old cleanup runs before or after the new prepare, it cannot
        // invalidate the newer demand or restart shared IDs 1, 2, and 3.
        await first.value
        // Only release the obsolete ID first. The fifth start proves the new
        // demand was registered before any shared icon is allowed to finish.
        await gate.release(apps[0].id)
        await gate.waitForStarts(5)
        await gate.releaseAllAndOpen()
        await second.value

        let started = await gate.startedIDs
        #expect(started.count == Set(started).count)
        #expect(cache.hasIcons(for: Array(apps[1...4])))
        #expect(await gate.peakActive <= 4)
    }

    @Test func pinnedWarmSourceNeverDisappearsWhileSlowTargetLoads() async {
        let gate = GatedIconDataLoader()
        let cache = makeAsyncCache(gate, capacity: 4)
        let apps = makeApps(6)
        let warm = Task { await cache.prepare(apps: Array(apps.prefix(2))) }
        await gate.waitForStarts(2)
        await gate.release(apps[0].id)
        await gate.release(apps[1].id)
        await warm.value
        let source = cache.cachedIcon(for: apps[0])
        var sourceMissing = false
        let observation = cache.$images.sink { images in
            if images[apps[0].id] == nil || images[apps[1].id] == nil { sourceMissing = true }
            #expect(images.count <= 4)
        }
        cache.setPinnedApps(Array(apps.prefix(2)))
        let target = Task { await cache.prepare(apps: Array(apps[2...5])) }
        await gate.waitForStarts(4)
        #expect(cache.hasIcons(for: Array(apps.prefix(2))))
        #expect(cache.cachedIcon(for: apps[0]) === source)
        await gate.releaseAllAndOpen()
        await target.value

        #expect(!sourceMissing)
        #expect(cache.hasIcons(for: Array(apps.prefix(4))))
        #expect(cache.images.count == 4)
        #expect(await gate.startedIDs.count == 4) // pins reserved two slots
        observation.cancel()
    }

    @Test func clearRestartIgnoresStaleResultsAndKeepsPhysicalInflightBound() async {
        let gate = GatedIconDataLoader()
        let cache = makeAsyncCache(gate, capacity: 8)
        let apps = makeApps(8)
        let stale = Task { await cache.prepare(apps: Array(apps.prefix(4))) }
        await gate.waitForStarts(4)
        cache.cancelAndClear()
        await stale.value
        let restarted = Task { await cache.prepare(apps: Array(apps.suffix(4))) }
        // Releasing an old worker frees a permit. Its result must not reinsert
        // an old icon; the next request is still gated and unpublished.
        await gate.release(apps[0].id)
        await gate.waitForStarts(5)
        #expect(cache.images.isEmpty)
        #expect(await gate.peakActive <= 4)
        await gate.releaseAllAndOpen()
        await restarted.value

        #expect(Set(cache.images.keys) == Set(apps.suffix(4).map(\.id)))
        #expect(await gate.peakActive <= 4)
        #expect(await gate.startedIDs.count == 8)
    }

    @Test func cancelPendingKeepsWarmImagesAndRestartsMissingIDs() async {
        let gate = GatedIconDataLoader()
        let cache = makeAsyncCache(gate, capacity: 4)
        let apps = makeApps(3)
        let warm = Task { await cache.prepare(apps: [apps[0]]) }
        await gate.waitForStarts(1)
        await gate.release(apps[0].id)
        await warm.value
        let original = cache.cachedIcon(for: apps[0])
        let pending = Task { await cache.prepare(apps: Array(apps.suffix(2))) }
        await gate.waitForStarts(3)
        cache.cancelPendingLoads()
        await pending.value
        #expect(cache.images.count == 1)
        #expect(cache.cachedIcon(for: apps[0]) === original)
        let restart = Task { await cache.prepare(apps: apps) }
        await gate.releaseAllAndOpen()
        await restart.value

        #expect(cache.hasIcons(for: apps))
        #expect(cache.cachedIcon(for: apps[0]) === original)
        #expect(await gate.startedIDs.filter { $0 == apps[0].id }.count == 1)
        #expect(await gate.peakActive <= 4)
    }

    @Test func invalidAsyncDataCachesFallbackAndNeverCallsSyncProvider() async {
        let gate = GatedIconDataLoader(result: Data([0, 1, 2]))
        await gate.releaseAllAndOpen()
        let cache = makeAsyncCache(gate, capacity: 1)
        let apps = makeApps(1)
        #expect(!cache.prepareSynchronouslyIfAvailable(apps: apps))
        await cache.prepare(apps: apps)
        #expect(cache.hasIcons(for: apps))
        #expect(cache.cachedIcon(for: apps[0]) === cache.placeholder)
        await cache.prepare(apps: apps)
        #expect(await gate.startedIDs.count == 1)
    }

    @Test func validInMemoryPNGProducesAnImageRatherThanFallback() async {
        // One opaque 1x1 PNG; no bundles, filesystem, or NSWorkspace calls.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
        let gate = GatedIconDataLoader(result: png)
        await gate.releaseAllAndOpen()
        let cache = makeAsyncCache(gate, capacity: 1)
        let app = makeApps(1)[0]
        await cache.prepare(apps: [app])
        #expect(cache.cachedIcon(for: app) != nil)
        #expect(cache.cachedIcon(for: app) !== cache.placeholder)
        #expect(cache.hasIcons(for: [app]))
    }

    private func makeAsyncCache(_ gate: GatedIconDataLoader, capacity: Int) -> LaunchpadIconCache {
        LaunchpadIconCache(maxCount: capacity, loader: { _ in
            Issue.record("An async cache must not invoke the synchronous provider")
            return NSImage(size: NSSize(width: 1, height: 1))
        }, asyncDataLoader: { await gate.load($0) },
           placeholder: NSImage(size: NSSize(width: 1, height: 1)))
    }

    private func makeApps(_ count: Int) -> [LaunchpadApp] {
        (0..<count).map { index in
            let id = "icon-cache-test-\(index)"
            return LaunchpadApp(id: id,
                                url: URL(fileURLWithPath: "/__launchpad_icon_fixture__/\(id).app"),
                                name: "App \(index)", keywords: [])
        }
    }
}
