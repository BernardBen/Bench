import Foundation
import Darwin

protocol UpdatePreferenceBackend: Sendable {
    func string(forKey key: String, domain: String) -> String?
    func integer(forKey key: String, domain: String) -> Int?
    func bool(forKey key: String, domain: String) -> Bool?
    func setString(_ value: String?, forKey key: String, domain: String)
    func setInteger(_ value: Int?, forKey key: String, domain: String)
    func setBool(_ value: Bool?, forKey key: String, domain: String)
    func setLaunchAgentDisabled(_ disabled: Bool, label: String)
    func clearCachedUpdaterPayloads(at relativePaths: [String])
}

extension UpdatePreferenceBackend {
    func setLaunchAgentDisabled(_ disabled: Bool, label: String) {}
    func clearCachedUpdaterPayloads(at relativePaths: [String]) {}
}

struct LiveUpdatePreferenceBackend: UpdatePreferenceBackend {
    func string(forKey key: String, domain: String) -> String? {
        UserDefaults(suiteName: domain)?.string(forKey: key)
    }

    func integer(forKey key: String, domain: String) -> Int? {
        guard let suite = UserDefaults(suiteName: domain), suite.object(forKey: key) != nil else { return nil }
        return suite.integer(forKey: key)
    }

    func bool(forKey key: String, domain: String) -> Bool? {
        guard let suite = UserDefaults(suiteName: domain), suite.object(forKey: key) != nil else { return nil }
        return suite.bool(forKey: key)
    }

    func setString(_ value: String?, forKey key: String, domain: String) {
        guard let suite = UserDefaults(suiteName: domain) else { return }
        if let value {
            suite.set(value, forKey: key)
        } else {
            suite.removeObject(forKey: key)
        }
        suite.synchronize()
    }

    func setInteger(_ value: Int?, forKey key: String, domain: String) {
        guard let suite = UserDefaults(suiteName: domain) else { return }
        if let value {
            suite.set(value, forKey: key)
        } else {
            suite.removeObject(forKey: key)
        }
        suite.synchronize()
    }

    func setBool(_ value: Bool?, forKey key: String, domain: String) {
        guard let suite = UserDefaults(suiteName: domain) else { return }
        if let value {
            suite.set(value, forKey: key)
        } else {
            suite.removeObject(forKey: key)
        }
        suite.synchronize()
    }

    func setLaunchAgentDisabled(_ disabled: Bool, label: String) {
        let uid = getuid()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let plistPath = home
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
            .path
        let domainTarget = "gui/\(uid)"
        let serviceTarget = "\(domainTarget)/\(label)"

        if disabled {
            if FileManager.default.fileExists(atPath: plistPath) {
                runLaunchctl(["bootout", domainTarget, plistPath])
            }
            runLaunchctl(["disable", serviceTarget])
        } else {
            runLaunchctl(["enable", serviceTarget])
            if FileManager.default.fileExists(atPath: plistPath) {
                runLaunchctl(["bootstrap", domainTarget, plistPath])
            }
        }
    }

    func clearCachedUpdaterPayloads(at relativePaths: [String]) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        for rel in relativePaths {
            let dir = home.appendingPathComponent(rel, isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
    }

    private func runLaunchctl(_ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}

enum UpdateBlockerService {
    static let microsoftMAUDomain = "com.microsoft.autoupdate2"
    static let microsoftEdgeUpdateDomain = "com.microsoft.EdgeUpdate"
    static let googleKeystoneDomain = "com.google.Keystone.Agent"
    static let googleKeystonePolicyDomain = "com.google.Keystone"
    static let defaultKeystoneInterval = 18_000

    static let microsoftUpdaterAgents = [
        "com.microsoft.EdgeUpdater.wake"
    ]
    static let googleUpdaterAgents = [
        "com.google.GoogleUpdater.wake",
        "com.google.keystone.agent",
        "com.google.keystone.xpcservice"
    ]
    static let microsoftUpdaterCachePaths = [
        "Library/Application Support/Microsoft/EdgeUpdater/crx_cache"
    ]
    static let googleUpdaterCachePaths = [
        "Library/Application Support/Google/GoogleUpdater/crx_cache"
    ]

    static func discoverTargets(
        applicationsDir: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        mauAppURL: URL = URL(fileURLWithPath: "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app"),
        backend: any UpdatePreferenceBackend = LiveUpdatePreferenceBackend(),
        fileManager: FileManager = .default
    ) -> [UpdateBlockTarget] {
        var targets: [UpdateBlockTarget] = []

        // 1. Microsoft Edge / Office (MAU)
        let edgeURL = applicationsDir.appendingPathComponent("Microsoft Edge.app")
        let hasEdge = fileManager.fileExists(atPath: edgeURL.path)
        let hasMAU = fileManager.fileExists(atPath: mauAppURL.path)
        if hasEdge || hasMAU {
            let blocked = isBlocked(mechanism: .microsoftMAU, backend: backend)
            targets.append(UpdateBlockTarget(
                id: "updater:microsoft-mau",
                name: hasEdge ? "Microsoft Edge / AutoUpdate" : "Microsoft AutoUpdate",
                bundleID: microsoftMAUDomain,
                mechanism: .microsoftMAU,
                appPath: hasEdge ? edgeURL.path : mauAppURL.path,
                isBlocked: blocked,
                note: "停用 EdgeUpdater 定时唤醒任务与微软自动更新，清理已缓存更新包，阻止后台静默下载。"
            ))
        }

        // 2. Google Chrome (GoogleUpdater + Keystone)
        let chromeURL = applicationsDir.appendingPathComponent("Google Chrome.app")
        if fileManager.fileExists(atPath: chromeURL.path) {
            let blocked = isBlocked(mechanism: .googleKeystone, backend: backend)
            targets.append(UpdateBlockTarget(
                id: "updater:google-chrome",
                name: "Google Chrome",
                bundleID: "com.google.Chrome",
                mechanism: .googleKeystone,
                appPath: chromeURL.path,
                isBlocked: blocked,
                note: "停用 GoogleUpdater / Keystone 后台定时任务并清理已缓存更新包，阻止静默下载。"
            ))
        }

        // 3. Installed Sparkle-based macOS apps in /Applications
        if let entries = try? fileManager.contentsOfDirectory(
            at: applicationsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            var sparkleTargets: [UpdateBlockTarget] = []
            for entry in entries where entry.pathExtension.lowercased() == "app" {
                let sparkleFramework = entry.appendingPathComponent("Contents/Frameworks/Sparkle.framework")
                guard fileManager.fileExists(atPath: sparkleFramework.path),
                      let bundle = Bundle(url: entry),
                      let bundleID = bundle.bundleIdentifier,
                      !bundleID.hasPrefix("com.ben.bench") else { continue }
                let displayName = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle.infoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle.infoDictionary?["CFBundleName"] as? String)
                    ?? entry.deletingPathExtension().lastPathComponent
                let mech = UpdateMechanism.sparkle(domain: bundleID)
                let blocked = isBlocked(mechanism: mech, backend: backend)
                sparkleTargets.append(UpdateBlockTarget(
                    id: "updater:sparkle:\(bundleID)",
                    name: displayName,
                    bundleID: bundleID,
                    mechanism: mech,
                    appPath: entry.path,
                    isBlocked: blocked,
                    note: "关闭 Sparkle 后台自动检查与静默下载；应用内仍可随时手动检查更新。"
                ))
            }
            sparkleTargets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            targets.append(contentsOf: sparkleTargets)
        }

        return targets
    }

    static func isBlocked(
        mechanism: UpdateMechanism,
        backend: any UpdatePreferenceBackend = LiveUpdatePreferenceBackend()
    ) -> Bool {
        switch mechanism {
        case .microsoftMAU:
            return backend.string(forKey: "HowToCheck", domain: microsoftMAUDomain) == "Manual"
        case .googleKeystone:
            return backend.integer(forKey: "checkInterval", domain: googleKeystoneDomain) == 0
        case .sparkle(let domain):
            return backend.bool(forKey: "SUEnableAutomaticChecks", domain: domain) == false
        }
    }

    static func setBlocked(
        _ blocked: Bool,
        mechanism: UpdateMechanism,
        backend: any UpdatePreferenceBackend = LiveUpdatePreferenceBackend()
    ) {
        switch mechanism {
        case .microsoftMAU:
            if blocked {
                backend.setString("Manual", forKey: "HowToCheck", domain: microsoftMAUDomain)
                backend.setBool(false, forKey: "StartDaemonOnAppLaunch", domain: microsoftMAUDomain)
                backend.setInteger(0, forKey: "UpdateDefault", domain: microsoftEdgeUpdateDomain)
                for label in microsoftUpdaterAgents {
                    backend.setLaunchAgentDisabled(true, label: label)
                }
                backend.clearCachedUpdaterPayloads(at: microsoftUpdaterCachePaths)
            } else {
                backend.setString("AutomaticDownload", forKey: "HowToCheck", domain: microsoftMAUDomain)
                backend.setBool(true, forKey: "StartDaemonOnAppLaunch", domain: microsoftMAUDomain)
                backend.setInteger(nil, forKey: "UpdateDefault", domain: microsoftEdgeUpdateDomain)
                for label in microsoftUpdaterAgents {
                    backend.setLaunchAgentDisabled(false, label: label)
                }
            }
        case .googleKeystone:
            if blocked {
                backend.setInteger(0, forKey: "checkInterval", domain: googleKeystoneDomain)
                backend.setInteger(0, forKey: "UpdateDefault", domain: googleKeystonePolicyDomain)
                for label in googleUpdaterAgents {
                    backend.setLaunchAgentDisabled(true, label: label)
                }
                backend.clearCachedUpdaterPayloads(at: googleUpdaterCachePaths)
            } else {
                backend.setInteger(defaultKeystoneInterval, forKey: "checkInterval", domain: googleKeystoneDomain)
                backend.setInteger(nil, forKey: "UpdateDefault", domain: googleKeystonePolicyDomain)
                for label in googleUpdaterAgents {
                    backend.setLaunchAgentDisabled(false, label: label)
                }
            }
        case .sparkle(let domain):
            if blocked {
                backend.setBool(false, forKey: "SUEnableAutomaticChecks", domain: domain)
                backend.setBool(false, forKey: "SUAutomaticallyUpdate", domain: domain)
                backend.setBool(false, forKey: "SUDownloadUpdates", domain: domain)
                backend.clearCachedUpdaterPayloads(at: ["Library/Caches/\(domain)/org.sparkle-project.Sparkle"])
            } else {
                backend.setBool(true, forKey: "SUEnableAutomaticChecks", domain: domain)
                backend.setBool(nil, forKey: "SUAutomaticallyUpdate", domain: domain)
                backend.setBool(nil, forKey: "SUDownloadUpdates", domain: domain)
            }
        }
    }
}
