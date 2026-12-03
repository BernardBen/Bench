import Foundation
import Testing
@testable import Bench

struct LaunchpadCatalogTests {
    @Test func discoversUtilitiesAndVendorDirectoriesAcrossInjectedRoots() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let applications = try fixture.directory("Applications")
        let system = try fixture.directory("System/Applications")
        let user = try fixture.directory("User/Applications")
        let expected = try [fixture.app("Applications/Top.app"),
                            fixture.app("System/Applications/Utilities/Terminal.app"),
                            fixture.app("Applications/Vendor/Suite/Editor.app"),
                            fixture.app("User/Applications/Personal.app")]

        let apps = LaunchpadCatalog.scan(roots: [applications, system, user], fileManager: fixture.manager)

        #expect(Set(apps.map(\.url)) == Set(expected.map(canonical)))
        #expect(apps.count == 4)
        #expect(apps.allSatisfy { $0.id == $0.url.path })
    }

    @Test func doesNotDescendIntoAppsOrOtherPackages() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outer = try fixture.app("Outer.app")
        let helper = try fixture.app("Outer.app/Contents/Helpers/Helper.app")
        let package = try fixture.directory("Resources.bundle")
        try fixture.writeInfo(["CFBundlePackageType": "BNDL"], at: package)
        let packaged = try fixture.app("Resources.bundle/Contents/Hidden.app")
        // Symlinks outside a package must not bypass the package boundary.
        try fixture.link("Helper Alias.app", to: helper)
        try fixture.link("Package Alias.app", to: packaged)

        let apps = LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager)

        #expect(apps.map(\.url) == [canonical(outer)])
    }

    @Test func skipsHiddenAppsAndDirectoriesIncludingSymlinkTargets() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let visible = try fixture.app("Visible.app")
        let hidden = try fixture.app(".Secret/Hidden.app")
        _ = try fixture.app(".Hidden.app")
        try fixture.link("Visible Alias.app", to: hidden)
        try fixture.link(".Hidden Alias.app", to: visible)
        let flagged = try fixture.app("FinderHidden.app")
        var values = URLResourceValues()
        values.isHidden = true
        var flaggedURL = flagged
        try flaggedURL.setResourceValues(values)

        let apps = LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager)

        #expect(apps.map(\.url) == [canonical(visible)])
    }

    @Test func deduplicatesOverlappingStandardizedAndSymlinkRootsWithoutCycles() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let vendor = try fixture.directory("Vendor")
        let app = try fixture.app("Vendor/Editor.app")
        try fixture.link("Editor Alias.app", to: app)
        try fixture.link("Vendor Alias", to: vendor)
        try fixture.link("Vendor/Back", to: fixture.root)
        try fixture.link("Broken.app", to: fixture.root.appendingPathComponent("Missing.app"))
        let redundantRoot = fixture.root.appendingPathComponent("Vendor/..", isDirectory: true)

        let apps = LaunchpadCatalog.scan(
            roots: [fixture.root, vendor, redundantRoot, fixture.root.appendingPathComponent("Vendor Alias")],
            fileManager: fixture.manager)

        #expect(apps.count == 1)
        #expect(apps.first?.url == canonical(app))
        #expect(apps.first?.id == canonical(app).path)
    }

    @Test func doesNotFollowSymlinksOutsideTheInjectedRoots() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let root = try fixture.directory("Applications")
        let outside = try fixture.app("Outside/External.app")
        try fixture.link("Applications/External.app", to: outside)
        try fixture.link("Applications/External Vendor", to: outside.deletingLastPathComponent())

        #expect(LaunchpadCatalog.scan(roots: [root], fileManager: fixture.manager).isEmpty)
        #expect(LaunchpadCatalog.scan(roots: [root, outside.deletingLastPathComponent()],
                                     fileManager: fixture.manager).map(\.url) == [canonical(outside)])
    }

    @Test func freshScansExcludeRemovedAppsAndIncludeNewApps() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let removed = try fixture.app("Removed.app")
        #expect(LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager).count == 1)
        try fixture.manager.removeItem(at: removed)
        let added = try fixture.app("New.app")

        let apps = LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager)

        #expect(apps.map(\.url) == [canonical(added)])
        try fixture.manager.removeItem(at: added)
        #expect(LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager).isEmpty)
    }

    @Test func acceptsAppDirectoriesWithMissingOrMalformedInfoButNotAppFiles() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let missing = try fixture.directory("No Metadata.app")
        let malformed = try fixture.directory("Malformed.app")
        let contents = malformed.appendingPathComponent("Contents", isDirectory: true)
        try fixture.manager.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data("not a property list".utf8).write(to: contents.appendingPathComponent("Info.plist"))
        try Data().write(to: fixture.root.appendingPathComponent("Plain File.app"))
        _ = try fixture.directory("Not An App")

        let apps = LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager)

        #expect(Set(apps.map(\.url)) == Set([canonical(missing), canonical(malformed)]))
        #expect(Set(apps.map(\.name)) == Set(["No Metadata", "Malformed"]))
    }

    @Test func usesLocalizedDisplayNameBeforeOtherBundleNamesAndRetainsSearchKeywords() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let app = try fixture.app("File Name.app", info: [
            "CFBundleDisplayName": "Unlocalized Display", "CFBundleName": "Unlocalized Name"
        ])
        try fixture.localize(app, values: ["CFBundleDisplayName": "Localized Display",
                                          "CFBundleName": "Localized Name"])

        let apps = LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager)

        #expect(apps.first?.name == "Localized Display")
        #expect(apps.first?.keywords.contains("File Name") == true)
        #expect(apps.first?.keywords.contains("Unlocalized Display") == true)
        #expect(apps.first?.keywords.contains("Unlocalized Name") == true)
    }

    @Test func localizedBundleNamePrecedesUnlocalizedDisplayName() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let app = try fixture.app("File.app", info: ["CFBundleDisplayName": "Raw Display"])
        try fixture.localize(app, values: ["CFBundleName": "Localized Name"])

        #expect(LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager).first?.name
                == "Localized Name")
    }

    @Test func metadataNameFallbacksIgnoreInvalidValuesAndOnlyStripTerminalExtension() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let display = try fixture.app("Display.app", info: ["CFBundleDisplayName": "Display Metadata",
                                                           "CFBundleName": "Name Metadata"])
        let name = try fixture.app("Name.app", info: ["CFBundleDisplayName": " \n", "CFBundleName": "Name Metadata"])
        let fallback = try fixture.app("My.app.Tools.app", info: ["CFBundleDisplayName": 42,
                                                                 "CFBundleName": ""])
        let apps = LaunchpadCatalog.scan(roots: [fixture.root], fileManager: fixture.manager)
        let names = Dictionary(uniqueKeysWithValues: apps.map { ($0.url, $0.name) })

        #expect(names[canonical(display)] == "Display Metadata")
        #expect(names[canonical(name)] == "Name Metadata")
        #expect(names[canonical(fallback)] == "My.app.Tools")
    }

    @Test func sortIsLocalizedNaturalAndStableForEqualNamesAcrossRootOrder() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let a = try fixture.directory("A")
        let b = try fixture.directory("B")
        _ = try fixture.app("A/Ten.app", info: ["CFBundleDisplayName": "Tool 10"])
        _ = try fixture.app("B/Two.app", info: ["CFBundleDisplayName": "Tool 2"])
        let first = try fixture.app("A/Same.app", info: ["CFBundleDisplayName": "Equal"])
        let second = try fixture.app("B/Same.app", info: ["CFBundleDisplayName": "Equal"])

        let apps = LaunchpadCatalog.scan(roots: [a, b], fileManager: fixture.manager)
        let reversed = LaunchpadCatalog.scan(roots: [b, a, a], fileManager: fixture.manager)

        #expect(apps.map(\.id) == reversed.map(\.id))
        #expect(apps.map(\.name) == ["Equal", "Equal", "Tool 2", "Tool 10"])
        #expect(Array(apps.prefix(2).map(\.url)) == [canonical(first), canonical(second)])
    }

    @Test func emptyMissingAndNonFileRootsAreHarmless() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(LaunchpadCatalog.scan(roots: [], fileManager: fixture.manager).isEmpty)
        #expect(LaunchpadCatalog.scan(roots: [fixture.root.appendingPathComponent("Missing"),
                                            URL(string: "https://invalid.example/Applications")!],
                                     fileManager: fixture.manager).isEmpty)
    }

    private func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Every test owns a unique tree and a FileManager. No production roots are
    /// scanned, no installed apps are touched, and no application is launched.
    private struct Fixture {
        let manager = FileManager()
        let root: URL

        init() throws {
            root = manager.temporaryDirectory.appendingPathComponent("LaunchpadCatalogTests-\(UUID().uuidString)",
                                                                    isDirectory: true)
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func remove() { try? manager.removeItem(at: root) }

        @discardableResult
        func directory(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path, isDirectory: true)
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func app(_ path: String, info: [String: Any] = [:]) throws -> URL {
            let url = try directory(path)
            var metadata: [String: Any] = ["CFBundleIdentifier": "test.catalog.\(UUID().uuidString)",
                                           "CFBundlePackageType": "APPL",
                                           "CFBundleDevelopmentRegion": "en",
                                           "CFBundleLocalizations": ["en"]]
            metadata.merge(info) { _, new in new }
            try writeInfo(metadata, at: url)
            return url
        }

        func writeInfo(_ info: [String: Any], at app: URL) throws {
            let contents = app.appendingPathComponent("Contents", isDirectory: true)
            try manager.createDirectory(at: contents, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
        }

        func localize(_ app: URL, values: [String: String]) throws {
            let locale = app.appendingPathComponent("Contents/Resources/en.lproj", isDirectory: true)
            try manager.createDirectory(at: locale, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
            try data.write(to: locale.appendingPathComponent("InfoPlist.strings"))
        }

        func link(_ path: String, to destination: URL) throws {
            try manager.createSymbolicLink(at: root.appendingPathComponent(path), withDestinationURL: destination)
        }
    }
}
