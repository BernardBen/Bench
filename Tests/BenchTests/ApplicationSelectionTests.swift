import Foundation
import Testing
@testable import Bench

struct ApplicationSelectionTests {
    private let appURL = URL(fileURLWithPath: "/Applications/Example.app")
    private let ownIdentifier = "com.example.Bench"

    private func validate(
        url: URL? = URL(fileURLWithPath: "/Applications/Example.app"),
        identifier: String? = "com.example.Example",
        name: String? = "Example",
        packageType: String? = "APPL"
    ) -> Result<ApplicationSelection?, ApplicationSelectionError> {
        ApplicationSelection.validate(url: url, ownBundleIdentifier: ownIdentifier) { _ in
            .init(identifier: identifier, name: name, packageType: packageType)
        }
    }

    @Test func selectedApplicationRetainsIdentityAndDisplayName() throws {
        let selection = try #require(try validate(name: "示例 App").get())
        #expect(selection.url == appURL)
        #expect(selection.bundleIdentifier == "com.example.Example")
        #expect(selection.name == "示例 App")
    }

    @Test func cancellationDoesNotResolveOrMutate() throws {
        var resolutions = 0
        let result = ApplicationSelection.validate(url: nil, ownBundleIdentifier: ownIdentifier) { _ in
            resolutions += 1
            return nil
        }
        let selection = try result.get()
        let original = ["com.example.Existing"]
        #expect(selection == nil)
        #expect(resolutions == 0)
        #expect(ApplicationSelection.adding(selection, to: original) == original)
    }

    @Test func invalidURLsAreRejectedBeforeBundleResolution() {
        let urls = [
            URL(fileURLWithPath: "/Applications/Example"),
            URL(fileURLWithPath: "/Applications/Example.txt"),
            URL(string: "https://example.com/Example.app")!
        ]
        for url in urls {
            var resolutions = 0
            let result = ApplicationSelection.validate(url: url, ownBundleIdentifier: ownIdentifier) { _ in
                resolutions += 1
                return .init(identifier: "com.example.Example", name: "Example", packageType: "APPL")
            }
            #expect(result == .failure(.invalidApplication))
            #expect(resolutions == 0)
        }
    }

    @Test func unresolvableBundleIsRejected() {
        let result = ApplicationSelection.validate(url: appURL, ownBundleIdentifier: ownIdentifier) { _ in nil }
        #expect(result == .failure(.invalidApplication))
    }

    @Test func nonApplicationPackagesAreRejected() {
        #expect(validate(packageType: nil) == .failure(.invalidApplication))
        #expect(validate(packageType: "BNDL") == .failure(.invalidApplication))
    }

    @Test func missingOrMalformedIdentifiersAreRejected() {
        for identifier in [nil, "", " ", "com.example.App Name", "com.example.App\n", "com.example/Example", "com.example.示例"] as [String?] {
            #expect(validate(identifier: identifier) == .failure(.invalidIdentifier))
        }
    }

    @Test func ownApplicationIsRejected() {
        #expect(validate(identifier: ownIdentifier) == .failure(.ownApplication))
    }

    @Test func missingDisplayNameFallsBackToApplicationFilename() throws {
        for name in [nil, "", " \n "] as [String?] {
            let selection = try #require(try validate(name: name).get())
            #expect(selection.name == "Example")
        }
    }

    @Test func duplicateSelectionsDoNotChangeTheList() throws {
        let selection = try #require(try validate().get())
        let original = ["com.example.Existing", selection.bundleIdentifier]
        #expect(ApplicationSelection.adding(selection, to: original) == original)
    }

    @Test func newSelectionsAppendWithoutChangingExistingEntries() throws {
        let selection = try #require(try validate().get())
        let original = ["com.example.First", "com.example.Second"]
        let updated = ApplicationSelection.adding(selection, to: original)
        #expect(updated == original + [selection.bundleIdentifier])
        #expect(ApplicationSelection.adding(selection, to: updated) == updated)
        #expect(original == ["com.example.First", "com.example.Second"])
    }

    @Test func allValidationErrorsHaveReadableFeedback() {
        for error in [ApplicationSelectionError.invalidApplication, .invalidIdentifier, .ownApplication] {
            #expect(error.errorDescription?.isEmpty == false)
            #expect(error.localizedDescription == error.errorDescription)
        }
    }
}
