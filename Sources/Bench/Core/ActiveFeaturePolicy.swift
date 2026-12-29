import Foundation

/// Modules and permissions exposed by Bench.
enum ActiveFeaturePolicy {
    static let moduleIDs: [ModuleID] = [.clipboard, .capture, .mouse, .windowTiling, .battery, .storage]
    static let permissionKinds: [PermissionKind] = [.accessibility, .screenRecording, .notifications]

    static func permitsPermissionRequest(_ kind: PermissionKind) -> Bool {
        permissionKinds.contains(kind)
    }
}
