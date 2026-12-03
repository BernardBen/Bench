import AppKit
import Foundation
import UniformTypeIdentifiers

/// A validated application, independent of the settings that will store its identifier.
struct ApplicationSelection: Equatable {
    struct BundleInfo {
        let identifier: String?
        let name: String?
        let packageType: String?
    }

    let url: URL
    let bundleIdentifier: String
    let name: String

    private init(url: URL, bundleIdentifier: String, name: String) {
        self.url = url
        self.bundleIdentifier = bundleIdentifier
        self.name = name
    }

    /// A nil URL means cancellation. Resolution is injected so tests need neither panels nor installed apps.
    static func validate(
        url: URL?,
        ownBundleIdentifier: String?,
        resolveBundle: (URL) -> BundleInfo?
    ) -> Result<ApplicationSelection?, ApplicationSelectionError> {
        guard let url else { return .success(nil) }
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              let bundle = resolveBundle(url), bundle.packageType == "APPL" else {
            return .failure(.invalidApplication)
        }
        guard let identifier = bundle.identifier, !identifier.isEmpty,
              identifier.unicodeScalars.allSatisfy({
                  CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-").contains($0)
              }) else {
            return .failure(.invalidIdentifier)
        }
        guard identifier != ownBundleIdentifier else { return .failure(.ownApplication) }
        let displayName = bundle.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = displayName.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        return .success(ApplicationSelection(url: url, bundleIdentifier: identifier, name: name))
    }

    /// Preserve the stored ordering and representation; cancellation and duplicates are no-ops.
    static func adding(_ selection: ApplicationSelection?, to identifiers: [String]) -> [String] {
        guard let selection, !identifiers.contains(selection.bundleIdentifier) else { return identifiers }
        return identifiers + [selection.bundleIdentifier]
    }
}

enum ApplicationSelectionError: Error, LocalizedError, Equatable {
    case invalidApplication
    case invalidIdentifier
    case ownApplication

    var errorDescription: String? {
        switch self {
        case .invalidApplication: return "请选择有效的 .app 应用程序。"
        case .invalidIdentifier: return "此 App 缺少有效的应用标识，无法添加。"
        case .ownApplication: return "不能将 Bench 自身加入排除列表。"
        }
    }
}

@MainActor
enum ApplicationPicker {
    static func pick() -> Result<ApplicationSelection?, ApplicationSelectionError> {
        let panel = NSOpenPanel()
        panel.title = "选择 App"
        panel.prompt = "选择"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.canCreateDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK else { return .success(nil) }
        return ApplicationSelection.validate(url: panel.url, ownBundleIdentifier: Bundle.main.bundleIdentifier) { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let bundle = Bundle(url: url) else { return nil }
            return ApplicationSelection.BundleInfo(
                identifier: bundle.bundleIdentifier,
                name: (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String),
                packageType: bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String
            )
        }
    }
}
