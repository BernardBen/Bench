/// Invalidates work queued by an earlier mouse runtime without touching system APIs.
/// Persisted module enablement is not a runtime lifetime: shutdown calls stop while
/// leaving that preference enabled for the next launch.
struct MouseRuntimeSession {
    private var generation: UInt64 = 0
    private(set) var isActive: Bool

    init(initiallyActive: Bool = false) {
        isActive = initiallyActive
    }

    var currentGeneration: UInt64? { isActive ? generation : nil }

    @discardableResult
    mutating func start() -> UInt64 {
        generation &+= 1
        isActive = true
        return generation
    }

    mutating func stop() {
        isActive = false
        generation &+= 1
    }

    func accepts(_ generation: UInt64) -> Bool {
        isActive && self.generation == generation
    }
}
