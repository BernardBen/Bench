import AppKit
import Combine
import ImageIO

/// A bounded, warm LRU, with explicit protection for the displayed pages.
/// Reading and rendering are pure lookups. Production explicitly supplies the
/// async worker; injected synchronous providers never fall through to live I/O.
@MainActor
final class LaunchpadIconCache: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]
    let capacity: Int
    let placeholder: NSImage

    private let loader: @MainActor (LaunchpadApp) -> NSImage
    private let asyncDataLoader: (@Sendable (LaunchpadApp) async -> Data?)?
    private let maximumConcurrentLoads = 4
    private let publicationBatchSize = 32
    private var generation: UInt64 = 0
    private var nextRequestID: UInt64 = 0
    private var latestRequestID: UInt64?
    private var requestedApps: [LaunchpadApp] = []
    private var pinnedApps: [LaunchpadApp] = []
    private var loadingEnabled = false
    private var requestCancellation: CancellationState?
    private var recency: [String] = [] // least recently prepared first
    private var pendingImages: [String: NSImage] = [:]
    private var waiter: CheckedContinuation<Void, Never>?

    /// Marks cancellation before the main actor processes its cleanup task, so a
    /// completing worker cannot publish in that interval.
    private final class CancellationState: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    private struct Load {
        let appID: String
        let task: Task<Void, Never>
    }
    // Cancelled operations retain permits until they actually return. A clear /
    // restart cannot exceed four physical calls, even with uncooperative loaders.
    private var inFlight: [UUID: Load] = [:]

    init(maxCount: Int = 105,
         loader: @escaping @MainActor (LaunchpadApp) -> NSImage,
         asyncDataLoader: (@Sendable (LaunchpadApp) async -> Data?)? = nil,
         placeholder: NSImage? = nil) {
        capacity = max(0, maxCount)
        self.loader = loader
        self.asyncDataLoader = asyncDataLoader
        self.placeholder = placeholder ?? NSImage(named: NSImage.applicationIconName)
            ?? NSImage(size: NSSize(width: 96, height: 96))
    }

    /// Neither misses nor hits load, publish, or alter eviction order.
    func cachedIcon(for app: LaunchpadApp) -> NSImage? { images[app.id] }

    func hasIcons(for apps: [LaunchpadApp]) -> Bool {
        apps.allSatisfy { images[$0.id] != nil }
    }

    /// Pin source + target before preparing a transition; unpin only when they
    /// are no longer displayed. Pins reserve capacity even before their load.
    /// Callers must fit all displayed IDs within capacity. Oversized input is
    /// handled deterministically by pinning its first `capacity` unique IDs.
    func setPinnedApps(_ apps: [LaunchpadApp]) {
        pinnedApps = uniquePrefix(apps)
        touch(pinnedApps)
        if asyncDataLoader != nil { pump() }
    }

    /// The newest request changes demand, not the lifetime of shared loads. A
    /// superseded caller is released; it must check its own navigation token
    /// before using the result. Only lifecycle cancellation changes `generation`.
    /// Pins have priority, followed by request order, followed by warm LRU icons.
    func prepare(apps: [LaunchpadApp]) async {
        guard !Task.isCancelled else { return }
        nextRequestID &+= 1
        let requestID = nextRequestID
        if asyncDataLoader != nil {
            let cancellation = CancellationState()
            await withTaskCancellationHandler(operation: {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else {
                        continuation.resume()
                        return
                    }
                    beginRequest(requestID, apps: apps)
                    requestCancellation = cancellation
                    waiter = continuation
                    pump()
                }
            }, onCancel: { [weak self] in
                cancellation.cancel()
                Task { @MainActor in self?.cancelRequest(requestID) }
            })
        } else {
            await prepareSynchronously(apps: apps, requestID: requestID)
        }
    }

    /// Immediate path for explicitly injected, synchronous in-memory providers.
    /// Production's async backend never takes this path. This does not yield;
    /// the accepted request is published in one transaction.
    @discardableResult
    func prepareSynchronouslyIfAvailable(apps: [LaunchpadApp]) -> Bool {
        guard asyncDataLoader == nil, !Task.isCancelled else { return false }
        nextRequestID &+= 1
        let requestID = nextRequestID
        beginRequest(requestID, apps: apps)
        let epoch = generation
        for app in desiredApps where images[app.id] == nil && pendingImages[app.id] == nil {
            let image = loader(app)
            guard !Task.isCancelled, generation == epoch, latestRequestID == requestID else {
                cancelRequest(requestID)
                return false
            }
            pendingImages[app.id] = image
        }
        publishPending()
        return hasIcons(for: desiredApps)
    }

    /// Stop pending work but retain already-published warm images and pins.
    func cancelPendingLoads() {
        generation &+= 1
        latestRequestID = nil
        requestCancellation = nil
        loadingEnabled = false
        requestedApps.removeAll()
        pendingImages.removeAll()
        for load in inFlight.values { load.task.cancel() }
        finishWaiter()
    }

    /// Late results from any earlier lifecycle can never repopulate this cache.
    func cancelAndClear() {
        cancelPendingLoads()
        pinnedApps.removeAll()
        recency.removeAll()
        if !images.isEmpty { images = [:] }
    }

    private var desiredApps: [LaunchpadApp] { uniquePrefix(pinnedApps + requestedApps) }

    private func uniquePrefix(_ apps: [LaunchpadApp]) -> [LaunchpadApp] {
        var result: [LaunchpadApp] = []
        var seen = Set<String>()
        for app in apps {
            guard result.count < capacity else { break }
            if seen.insert(app.id).inserted { result.append(app) }
        }
        return result
    }

    private func beginRequest(_ id: UInt64, apps: [LaunchpadApp]) {
        finishWaiter()
        latestRequestID = id
        requestCancellation = nil
        requestedApps = uniquePrefix(apps)
        loadingEnabled = true
        touch(desiredApps)
        // Completed unpublished results can still serve an overlapping request.
        let wanted = Set(desiredApps.map(\.id))
        pendingImages = pendingImages.filter { wanted.contains($0.key) }
    }

    private func cancelRequest(_ id: UInt64) {
        guard latestRequestID == id else { return }
        loadingEnabled = false
        requestedApps.removeAll()
        pendingImages.removeAll()
        finishWaiter()
        // Do not cancel shared physical operations here: a replacement request
        // may adopt them. With no replacement, their results are ignored.
    }

    private func finishWaiter() {
        let continuation = waiter
        waiter = nil
        continuation?.resume()
    }

    private func prepareSynchronously(apps: [LaunchpadApp], requestID: UInt64) async {
        beginRequest(requestID, apps: apps)
        let epoch = generation
        while let app = desiredApps.first(where: { images[$0.id] == nil && pendingImages[$0.id] == nil }) {
            guard !Task.isCancelled, generation == epoch, latestRequestID == requestID else {
                cancelRequest(requestID)
                return
            }
            await Task.yield()
            guard !Task.isCancelled, generation == epoch, latestRequestID == requestID else {
                cancelRequest(requestID)
                return
            }
            let image = loader(app)
            // Required after the call: an injected loader may cancel its owning
            // task or invalidate the generation itself, without suspending.
            guard !Task.isCancelled, generation == epoch, latestRequestID == requestID else {
                cancelRequest(requestID)
                return
            }
            pendingImages[app.id] = image
            if pendingImages.count >= publicationBatchSize { publishPending() }
        }
        guard !Task.isCancelled, generation == epoch, latestRequestID == requestID else {
            cancelRequest(requestID)
            return
        }
        publishPending()
    }

    /// One scheduler per cache, not one task group per request. Already-running
    /// work is adopted by ID; pins and request order prioritize the queued work.
    private func pump() {
        guard loadingEnabled, let asyncDataLoader else { return }
        if requestCancellation?.isCancelled == true {
            if let latestRequestID { cancelRequest(latestRequestID) }
            return
        }
        let desired = desiredApps
        if pendingImages.count >= publicationBatchSize { publishPending() }
        if desired.allSatisfy({ images[$0.id] != nil || pendingImages[$0.id] != nil }) {
            publishPending()
            finishWaiter()
            return
        }
        for app in desired {
            guard inFlight.count < maximumConcurrentLoads else { break }
            guard images[app.id] == nil, pendingImages[app.id] == nil,
                  !inFlight.values.contains(where: { $0.appID == app.id }) else { continue }
            let id = UUID()
            let epoch = generation
            let task = Task<Void, Never> { [weak self] in
                let data: Data?
                if Task.isCancelled { data = nil }
                else { data = await asyncDataLoader(app) }
                // Force PNG decode away from the main actor as well; otherwise
                // the first animated draw can still pay the decode cost.
                let decoded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                    guard let data,
                          let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                    return CGImageSourceCreateImageAtIndex(source, 0,
                        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                }.value
                self?.didLoad(app, decoded: decoded, id: id, epoch: epoch)
            }
            inFlight[id] = Load(appID: app.id, task: task)
        }
    }

    private func didLoad(_ app: LaunchpadApp, decoded: CGImage?, id: UUID, epoch: UInt64) {
        guard inFlight.removeValue(forKey: id) != nil else { return }
        if generation == epoch, loadingEnabled, requestCancellation?.isCancelled != true,
           desiredApps.contains(where: { $0.id == app.id }) {
            // The immutable bitmap has already been decoded on a worker.
            // Main-actor work is just the AppKit wrapper and one batched publish.
            pendingImages[app.id] = decoded.map {
                NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
            } ?? placeholder
        }
        pump()
    }

    /// At most one publication per 32 completions, plus the final partial batch.
    /// Eviction is atomic with replacement: no pre-load holes and no pin eviction.
    /// Staging adds at most one bounded batch to the published working set.
    private func publishPending() {
        guard !pendingImages.isEmpty else { return }
        let desired = desiredApps
        let wanted = Set(desired.map(\.id))
        let pinned = Set(pinnedApps.map(\.id))
        var next = images
        for app in desired {
            guard let image = pendingImages[app.id] else { continue }
            if next[app.id] == nil, next.count >= capacity {
                guard let victim = recency.first(where: { !pinned.contains($0) && !wanted.contains($0) }) else { continue }
                next.removeValue(forKey: victim)
                recency.removeAll { $0 == victim }
            }
            guard next[app.id] != nil || next.count < capacity else { continue }
            next[app.id] = image
            recency.removeAll { $0 == app.id }
            recency.append(app.id)
        }
        pendingImages.removeAll()
        if next.count != images.count || next.contains(where: { images[$0.key] !== $0.value }) {
            images = next
        }
    }

    private func touch(_ apps: [LaunchpadApp]) {
        for app in apps where images[app.id] != nil {
            recency.removeAll { $0 == app.id }
            recency.append(app.id)
        }
    }
}
