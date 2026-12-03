import AppKit
import Foundation

/// Parsing and bounded storage stay independent of AppKit and the filesystem.
/// A trace is opt-in for Preview only; the destination is never created for it.
enum LaunchpadMenuTraceConfiguration {
    static func outputDirectory(isPreview: Bool, arguments: [String]) -> URL? {
        guard isPreview,
              let flag = arguments.firstIndex(of: "--launchpad-menu-trace"),
              arguments.indices.contains(flag + 1) else { return nil }
        let path = arguments[flag + 1]
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func outputFile(directory: URL, pid: Int32, runID: UUID) -> URL {
        directory.appendingPathComponent("launchpad-menu-trace-\(pid)-\(runID.uuidString).json")
    }
}

struct LaunchpadMenuTraceBuffer<Event: Sendable>: Sendable {
    let capacity: Int
    private(set) var events: [Event] = []
    private(set) var droppedEvents = 0

    init(capacity: Int = 256) {
        self.capacity = min(256, max(0, capacity))
    }

    mutating func append(_ event: Event) {
        guard capacity > 0 else { droppedEvents += 1; return }
        if events.count == capacity {
            events.removeFirst()
            droppedEvents += 1
        }
        events.append(event)
    }
}

struct LaunchpadMenuTraceEvent: Codable, Sendable {
    struct Window: Codable, Sendable {
        let number: Int
        let identifier: String?
        let frame: String
        let contentFrame: String
        let contentBounds: String?
        let contentViewFrame: String?
        let contentLayoutRect: String
        let contentSafeAreaInsets: String?
        let level: Int
        let visible: Bool
        let key: Bool
        // Optional additions keep schema-1 snapshots decodable.
        let isMain: Bool?
        let canBecomeMain: Bool?
        let screenDisplayID: UInt32?
    }

    struct Screen: Codable, Sendable {
        let index: Int
        let frame: String
        let visibleFrame: String
        let backingScaleFactor: Double
        let displayID: UInt32?
    }

    let sequence: UInt64
    let event: String
    let session: UUID?
    let fields: [String: String]
    let uptime: TimeInterval
    let wallClockISO8601: String?
    let mode: String?
    let applicationActive: Bool
    let activationPolicy: Int
    let frontmostPID: Int32?
    let keyWindowIdentifier: String?
    let keyWindowNumber: Int?
    let mainWindowIdentifier: String?
    let mainWindowNumber: Int?
    let mouseLocation: String?
    let screensHaveSeparateSpaces: Bool?
    let menuBarVisible: Bool
    let presentationOptions: UInt
    let currentSystemPresentationOptions: UInt
    let windows: [Window]
    let screens: [Screen]
}

struct LaunchpadMenuTraceSnapshot: Codable, Sendable {
    let schemaVersion: Int
    let build: String
    let pid: Int32
    let runID: UUID
    // Process identity is stored once at the root, not repeated per event.
    let bundlePath: String?
    let executablePath: String?
    let isPreview: Bool?
    let droppedEvents: Int
    let events: [LaunchpadMenuTraceEvent]
}

/// Coalesce pending snapshots so a slow disk does not produce an unbounded queue.
/// Only this serial utility queue performs encoding, writing, or error reporting.
private final class LaunchpadMenuTraceWriter: @unchecked Sendable {
    private let url: URL
    private let queue = DispatchQueue(label: "Bench.LaunchpadMenuTrace.writer", qos: .utility)
    private let lock = NSLock()
    private var pending: LaunchpadMenuTraceSnapshot?
    private var draining = false
    private var failed = false

    init(url: URL) { self.url = url }

    func submit(_ snapshot: LaunchpadMenuTraceSnapshot) {
        lock.lock()
        guard !failed else { lock.unlock(); return }
        pending = snapshot
        let shouldStart = !draining
        draining = true
        lock.unlock()
        if shouldStart { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let snapshot = pending else {
                draining = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(snapshot).write(to: url, options: .atomic)
            } catch {
                lock.lock()
                pending = nil
                failed = true
                draining = false
                lock.unlock()
                let message = "Bench Launchpad menu trace write failed: \(error.localizedDescription)\n"
                try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
                return
            }
        }
    }
}

/// Observation only, and only at explicit call sites: no timer, UI activation,
/// menu mutation, input posting, screen capture, or other-process window queries.
@MainActor
enum LaunchpadMenuTrace {
    private final class Recorder {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let pid = ProcessInfo.processInfo.processIdentifier
        let runID = UUID()
        let bundlePath = Bundle.main.bundleURL.path
        let executablePath = Bundle.main.executableURL?.path
        let isPreview: Bool
        let wallClockFormatter: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            return formatter
        }()
        var sequence: UInt64 = 0
        var buffer = LaunchpadMenuTraceBuffer<LaunchpadMenuTraceEvent>()
        let writer: LaunchpadMenuTraceWriter

        init(directory: URL, isPreview: Bool) {
            self.isPreview = isPreview
            writer = LaunchpadMenuTraceWriter(url: LaunchpadMenuTraceConfiguration.outputFile(
                directory: directory, pid: pid, runID: runID))
        }
    }

    private static let recorder: Recorder? = {
        let isPreview = RuntimeConfiguration.isPreview
        guard let directory = LaunchpadMenuTraceConfiguration.outputDirectory(
            isPreview: isPreview,
            arguments: ProcessInfo.processInfo.arguments) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return Recorder(directory: directory, isPreview: isPreview)
    }()

    /// Lets callers skip diagnostic-only sampling when tracing is disabled.
    static var isEnabled: Bool { recorder != nil }

    private static func displayID(for screen: NSScreen?) -> UInt32? {
        (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// `fields` is for caller-owned state (tokens, skip reasons, menu identity).
    /// Callers must not supply window titles, application names, or user content.
    static func record(_ event: String, session: UUID? = nil, fields: [String: String] = [:]) {
        guard let recorder else { return }
        recorder.sequence += 1
        let wallClock = recorder.wallClockFormatter.string(from: Date())
        // NSApp windows (including key/main) belong to this process. Other apps
        // are represented solely by the existing frontmost PID, never names or titles.
        let keyWindow = NSApp.keyWindow
        let mainWindow = NSApp.mainWindow
        let windows = NSApp.windows.map { window in
            LaunchpadMenuTraceEvent.Window(
                number: window.windowNumber, identifier: window.identifier?.rawValue,
                frame: NSStringFromRect(window.frame),
                contentFrame: NSStringFromRect(window.contentRect(forFrameRect: window.frame)),
                contentBounds: window.contentView.map { NSStringFromRect($0.bounds) },
                contentViewFrame: window.contentView.map { NSStringFromRect($0.frame) },
                contentLayoutRect: NSStringFromRect(window.contentLayoutRect),
                contentSafeAreaInsets: window.contentView.map {
                    let inset = $0.safeAreaInsets
                    return "top=\(inset.top),left=\(inset.left),bottom=\(inset.bottom),right=\(inset.right)"
                },
                level: window.level.rawValue, visible: window.isVisible, key: window.isKeyWindow,
                isMain: window.isMainWindow, canBecomeMain: window.canBecomeMain,
                screenDisplayID: displayID(for: window.screen))
        }
        let screens = NSScreen.screens.enumerated().map { index, screen in
            LaunchpadMenuTraceEvent.Screen(index: index, frame: NSStringFromRect(screen.frame),
                                          visibleFrame: NSStringFromRect(screen.visibleFrame),
                                          backingScaleFactor: Double(screen.backingScaleFactor),
                                          displayID: displayID(for: screen))
        }
        let entry = LaunchpadMenuTraceEvent(
            sequence: recorder.sequence, event: event, session: session, fields: fields,
            uptime: ProcessInfo.processInfo.systemUptime, wallClockISO8601: wallClock,
            mode: RunLoop.current.currentMode?.rawValue,
            applicationActive: NSApp.isActive, activationPolicy: NSApp.activationPolicy().rawValue,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            keyWindowIdentifier: keyWindow?.identifier?.rawValue, keyWindowNumber: keyWindow?.windowNumber,
            mainWindowIdentifier: mainWindow?.identifier?.rawValue, mainWindowNumber: mainWindow?.windowNumber,
            mouseLocation: NSStringFromPoint(NSEvent.mouseLocation),
            screensHaveSeparateSpaces: NSScreen.screensHaveSeparateSpaces,
            menuBarVisible: NSMenu.menuBarVisible(),
            presentationOptions: NSApp.presentationOptions.rawValue,
            currentSystemPresentationOptions: NSApp.currentSystemPresentationOptions.rawValue,
            windows: windows, screens: screens)
        recorder.buffer.append(entry)
        recorder.writer.submit(LaunchpadMenuTraceSnapshot(
            schemaVersion: 2, build: recorder.build, pid: recorder.pid, runID: recorder.runID,
            bundlePath: recorder.bundlePath, executablePath: recorder.executablePath, isPreview: recorder.isPreview,
            droppedEvents: recorder.buffer.droppedEvents, events: recorder.buffer.events))
    }
}
