import Foundation

/// Preview artifacts have a separate identity and data directory. They must not
/// silently import production data or enable background input services.
enum RuntimeConfiguration {
    static var isPreview: Bool {
        Bundle.main.object(forInfoDictionaryKey: "BenchPreviewBuild") as? Bool ?? false
    }

    static var isUIInspection: Bool {
        uiInspectionEnabled(isPreview: isPreview, arguments: ProcessInfo.processInfo.arguments)
    }

    static func uiInspectionEnabled(isPreview: Bool, arguments: [String]) -> Bool {
        guard isPreview, let flag = arguments.firstIndex(of: "--preview-ui-check"),
              arguments.indices.contains(flag + 1) else { return false }
        return arguments[flag + 1].hasPrefix("/")
    }

    static var dataDirectoryName: String {
        if isUIInspection { return "Bench Preview UI Inspection" }
        return dataDirectoryName(isPreview: isPreview)
    }

    static func dataDirectoryName(isPreview: Bool) -> String {
        isPreview ? "Bench Preview" : "Bench"
    }

    static var urlScheme: String {
        isPreview ? "bench-preview" : "bench"
    }

    static func defaultModuleEnabled(_ fallback: Bool, isPreview: Bool) -> Bool {
        !isPreview && fallback
    }
}
