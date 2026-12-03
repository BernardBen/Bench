import Foundation

/// Modules and permissions exposed by Bench.
enum ActiveFeaturePolicy {
    static let moduleIDs: [ModuleID] = [.clipboard, .mouse, .windowTiling, .battery, .storage]
    static let permissionKinds: [PermissionKind] = [.accessibility, .notifications]

    static func permitsPermissionRequest(_ kind: PermissionKind) -> Bool {
        permissionKinds.contains(kind)
    }
}
