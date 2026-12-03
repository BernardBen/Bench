import Foundation

/// Filesystem-only discovery. Call from a background task, then publish its value
/// on the main actor. Each call is a fresh snapshot; there is no retained catalog.
/// This deliberately does not load executables, ask NSWorkspace, or decode .loctable.
enum LaunchpadCatalog {
    static var defaultRoots: [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true),
         URL(fileURLWithPath: "/System/Applications", isDirectory: true),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
    }

    /// An existing .app directory is discoverable even without valid bundle
    /// metadata; a plain file named *.app is not. Metadata is for naming, not a
    /// claim that the app is executable. Symlinks are followed only within the
    /// supplied roots, canonicalized for identity, and never across a hidden or
    /// package boundary. Unreadable/missing directories are ignored.
    static func scan(roots: [URL], fileManager: FileManager = .default) -> [LaunchpadApp] {
        let roots = Array(Set(roots.filter(\.isFileURL).map(canonicalURL)))
            .sorted { $0.path < $1.path }
        var pending = roots
        var visited = Set<String>()
        var apps: [LaunchpadApp] = []

        while let entry = pending.popLast() {
            if Task<Never, Never>.isCancelled { return [] }
            guard !isHidden(entry) else { continue }
            let url = canonicalURL(entry)
            guard isWithinVisibleRoot(url, roots: roots),
                  isDirectory(url, fileManager: fileManager),
                  visited.insert(url.path).inserted else { continue }

            if url.pathExtension.lowercased() == "app" {
                let bundle = Bundle(url: url)
                let localized = bundle?.localizedInfoDictionary
                let info = bundle?.infoDictionary
                let name = nonempty(localized?["CFBundleDisplayName"])
                    ?? nonempty(localized?["CFBundleName"])
                    ?? nonempty(info?["CFBundleDisplayName"])
                    ?? nonempty(info?["CFBundleName"])
                    ?? displayName(url, fileManager: fileManager)
                let keywords = [url.deletingPathExtension().lastPathComponent,
                                nonempty(info?["CFBundleDisplayName"]),
                                nonempty(info?["CFBundleName"])]
                    .compactMap { $0 }
                apps.append(LaunchpadApp(id: url.path, url: url, name: name,
                                         keywords: Array(Set(keywords)).sorted()))
                continue // Never discover embedded helper apps.
            }
            guard !isPackage(url) else { continue }
            if let children = try? fileManager.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isHiddenKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            ) {
                pending.append(contentsOf: children)
            }
        }

        // Recheck existence after traversal as well: an uninstall during this
        // scan must not leave an already-observed, now missing app in the result.
        return apps.filter { isDirectory($0.url, fileManager: fileManager) }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    private static func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var directory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private static func isHidden(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(".")
            || (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true
    }

    private static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }

    /// Check resolved ancestors too, so an innocent-looking symlink cannot
    /// expose a helper inside an app/package, a hidden directory, or another tree.
    private static func isWithinVisibleRoot(_ url: URL, roots: [URL]) -> Bool {
        roots.contains { root in
            let prefix = root.path == "/" ? "/" : root.path + "/"
            guard url.path == root.path || url.path.hasPrefix(prefix) else { return false }
            var current = url
            while current.path != root.path {
                if isHidden(current) { return false }
                if current.path != url.path,
                   current.pathExtension.lowercased() == "app" || isPackage(current) {
                    return false
                }
                current.deleteLastPathComponent()
            }
            // A supplied package root must not expose its descendants either.
            return !isHidden(root) && (url.path == root.path
                || (root.pathExtension.lowercased() != "app" && !isPackage(root)))
        }
    }

    private static func nonempty(_ value: Any?) -> String? {
        guard let string = value as? String,
              !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return string
    }

    private static func displayName(_ url: URL, fileManager: FileManager) -> String {
        let display = fileManager.displayName(atPath: url.path)
        // Only remove a terminal extension, not an interior occurrence of .app.
        let name = display.lowercased().hasSuffix(".app") ? String(display.dropLast(4)) : display
        return nonempty(name) ?? url.deletingPathExtension().lastPathComponent
    }
}
