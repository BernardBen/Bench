import Foundation
import Testing
@testable import Bench

struct LaunchpadMenuTraceTests {
    @Test func requiresPreviewAndExplicitFlag() {
        let arguments = ["Bench", "--launchpad-menu-trace", "/tmp/bench-trace-fixture"]
        #expect(LaunchpadMenuTraceConfiguration.outputDirectory(isPreview: false, arguments: arguments) == nil)
        #expect(LaunchpadMenuTraceConfiguration.outputDirectory(isPreview: true, arguments: ["Bench"]) == nil)
        #expect(LaunchpadMenuTraceConfiguration.outputDirectory(isPreview: true, arguments: arguments)?.path
                == "/tmp/bench-trace-fixture")
    }

    @Test func rejectsMissingRelativeAndInvalidPaths() {
        for arguments in [
            ["Bench", "--launchpad-menu-trace"],
            ["Bench", "--launchpad-menu-trace", "relative"],
            ["Bench", "--launchpad-menu-trace", ""],
            ["Bench", "--launchpad-menu-trace", "--other-flag"],
            ["Bench", "--launchpad-menu-trace", "/tmp/invalid\0path"]
        ] {
            #expect(LaunchpadMenuTraceConfiguration.outputDirectory(isPreview: true, arguments: arguments) == nil)
        }
    }

    @Test func acceptsAbsoluteDirectoryContainingSpacesWithoutReadingIt() {
        let directory = LaunchpadMenuTraceConfiguration.outputDirectory(
            isPreview: true, arguments: ["Bench", "--launchpad-menu-trace", "/tmp/fixture with spaces"])
        #expect(directory?.path == "/tmp/fixture with spaces")
        #expect(directory?.isFileURL == true)
    }

    @Test func filenamesIncludePidAndUniqueRunIdentifier() {
        let directory = URL(fileURLWithPath: "/fixture", isDirectory: true)
        let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let secondID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let first = LaunchpadMenuTraceConfiguration.outputFile(directory: directory, pid: 42, runID: firstID)
        let second = LaunchpadMenuTraceConfiguration.outputFile(directory: directory, pid: 42, runID: secondID)
        #expect(first.lastPathComponent == "launchpad-menu-trace-42-\(firstID.uuidString).json")
        #expect(first != second)
        #expect(first.deletingLastPathComponent().path == directory.path)
    }

    @Test func bufferKeepsMostRecentEventsInOrder() {
        var buffer = LaunchpadMenuTraceBuffer<Int>(capacity: 3)
        for value in 0..<5 { buffer.append(value) }
        #expect(buffer.events == [2, 3, 4])
        #expect(buffer.droppedEvents == 2)
    }

    @Test func defaultAndOversizedCapacityAreCappedAt256() {
        for capacity in [256, 1_024] {
            var buffer = LaunchpadMenuTraceBuffer<Int>(capacity: capacity)
            for value in 0..<300 { buffer.append(value) }
            #expect(buffer.capacity == 256)
            #expect(buffer.events.count == 256)
            #expect(buffer.events.first == 44)
            #expect(buffer.events.last == 299)
            #expect(buffer.droppedEvents == 44)
        }
        #expect(LaunchpadMenuTraceBuffer<Int>().capacity == 256)
    }

    @Test func zeroAndNegativeCapacityDropEventsWithoutCrashing() {
        for capacity in [0, -1] {
            var buffer = LaunchpadMenuTraceBuffer<Int>(capacity: capacity)
            buffer.append(1)
            #expect(buffer.events.isEmpty)
            #expect(buffer.droppedEvents == 1)
        }
    }

    @Test func snapshotRoundTripsPureFixtureAndMetadataIsOnlyAtTopLevel() throws {
        let runID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let wallClock = "2026-11-10T15:00:00.123Z"
        let entry = LaunchpadMenuTraceEvent(
            sequence: 1, event: "fixture.hide.after", session: runID, fields: ["reason": "fixture"],
            uptime: 12.5, wallClockISO8601: wallClock, mode: "kCFRunLoopDefaultMode",
            applicationActive: true, activationPolicy: 1,
            frontmostPID: 42, keyWindowIdentifier: "fixture.launchpad", keyWindowNumber: 7,
            mainWindowIdentifier: "fixture.main", mainWindowNumber: 8,
            mouseLocation: "{-20, 40}", screensHaveSeparateSpaces: true, menuBarVisible: false,
            presentationOptions: 0, currentSystemPresentationOptions: 0,
            windows: [.init(number: 7, identifier: "fixture.launchpad", frame: "{{0, 0}, {100, 80}}",
                            contentFrame: "{{0, 0}, {100, 80}}", contentBounds: "{{0, 0}, {100, 80}}",
                            contentViewFrame: "{{0, 0}, {100, 80}}", contentLayoutRect: "{{0, 0}, {100, 80}}",
                            contentSafeAreaInsets: "top=0,left=0,bottom=0,right=0",
                            level: 0, visible: true, key: true,
                            isMain: false, canBecomeMain: false, screenDisplayID: 77)],
            screens: [.init(index: 0, frame: "{{0, 0}, {100, 80}}", visibleFrame: "{{0, 0}, {100, 60}}",
                            backingScaleFactor: 2, displayID: 77)])
        let snapshot = LaunchpadMenuTraceSnapshot(
            schemaVersion: 2, build: "fixture-build", pid: 42, runID: runID,
            bundlePath: "/fixture/Bench Preview.app",
            executablePath: "/fixture/Bench Preview.app/Contents/MacOS/Bench", isPreview: true,
            droppedEvents: 0, events: [entry])
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(LaunchpadMenuTraceSnapshot.self, from: data)
        #expect(decoded.schemaVersion == 2)
        #expect(decoded.build == "fixture-build")
        #expect(decoded.pid == 42)
        #expect(decoded.bundlePath == snapshot.bundlePath)
        #expect(decoded.executablePath == snapshot.executablePath)
        #expect(decoded.isPreview == true)
        #expect(decoded.events.count == 1)
        #expect(decoded.events.first?.session == runID)
        #expect(decoded.events.first?.menuBarVisible == false)
        #expect(decoded.events.first?.windows.first?.level == 0)
        #expect(decoded.events.first?.wallClockISO8601 == wallClock)
        #expect(decoded.events.first?.keyWindowNumber == 7)
        #expect(decoded.events.first?.keyWindowIdentifier == "fixture.launchpad")
        #expect(decoded.events.first?.mainWindowNumber == 8)
        #expect(decoded.events.first?.mainWindowIdentifier == "fixture.main")
        #expect(decoded.events.first?.mouseLocation == "{-20, 40}")
        #expect(decoded.events.first?.screensHaveSeparateSpaces == true)
        #expect(decoded.events.first?.windows.first?.isMain == false)
        #expect(decoded.events.first?.windows.first?.canBecomeMain == false)
        #expect(decoded.events.first?.windows.first?.screenDisplayID == 77)
        #expect(decoded.events.first?.screens.first?.displayID == 77)
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let events = try #require(root["events"] as? [[String: Any]])
        #expect(root["bundlePath"] as? String == snapshot.bundlePath)
        #expect(root["executablePath"] as? String == snapshot.executablePath)
        #expect(root["isPreview"] as? Bool == true)
        for key in ["build", "pid", "bundlePath", "executablePath", "isPreview"] {
            #expect(events[0][key] == nil)
        }
        #expect(events[0]["frontmostPID"] as? Int == 42)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("\"title\""))
        #expect(!json.contains("\"applicationName\""))
    }

    @Test func schemaOneSnapshotDecodesWithoutNewDiagnosticFields() throws {
        let json = """
        {
          "schemaVersion": 1, "build": "legacy-fixture", "pid": 42,
          "runID": "00000000-0000-0000-0000-000000000001", "droppedEvents": 0,
          "events": [{
            "sequence": 1, "event": "fixture.legacy", "fields": {}, "uptime": 12.5,
            "applicationActive": false, "activationPolicy": 1, "menuBarVisible": true,
            "presentationOptions": 0, "currentSystemPresentationOptions": 0,
            "windows": [{
              "number": 7, "frame": "{{0, 0}, {100, 80}}",
              "contentFrame": "{{0, 0}, {100, 80}}", "contentLayoutRect": "{{0, 0}, {100, 80}}",
              "level": 0, "visible": true, "key": false
            }],
            "screens": [{
              "index": 0, "frame": "{{0, 0}, {100, 80}}",
              "visibleFrame": "{{0, 0}, {100, 60}}", "backingScaleFactor": 2
            }]
          }]
        }
        """
        let decoded = try JSONDecoder().decode(LaunchpadMenuTraceSnapshot.self, from: Data(json.utf8))
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.bundlePath == nil)
        #expect(decoded.executablePath == nil)
        #expect(decoded.isPreview == nil)
        let event = try #require(decoded.events.first)
        #expect(event.wallClockISO8601 == nil)
        #expect(event.keyWindowNumber == nil)
        #expect(event.mainWindowIdentifier == nil)
        #expect(event.mainWindowNumber == nil)
        #expect(event.mouseLocation == nil)
        #expect(event.screensHaveSeparateSpaces == nil)
        let window = try #require(event.windows.first)
        #expect(window.isMain == nil)
        #expect(window.canBecomeMain == nil)
        #expect(window.screenDisplayID == nil)
        #expect(event.screens.first?.displayID == nil)
    }
}
