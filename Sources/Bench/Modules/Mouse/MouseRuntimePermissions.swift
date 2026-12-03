/// Merge only checked keys. An omitted value is not a denial; a confirmed loss of
/// one capability stops only its own service. Remember checks during inactivity
/// without starting anything (including after shutdown with a persisted on switch).
struct MouseRuntimePermissions {
    enum Change: Hashable { case tap }
    private var states: [PermissionKind: PermissionState] = [:]
    subscript(_ kind: PermissionKind) -> PermissionState? { states[kind] }

    /// retry is supplied only for a user-initiated recheck and contains only the
    /// sub-services that are currently down. Missing keys never authorize a retry.
    mutating func update(_ checked: [PermissionKind: PermissionState], running: Bool,
                         retry: Set<Change> = []) -> Set<Change> {
        var changes: Set<Change> = []
        if let state = checked[.accessibility] {
            let changed = states[.accessibility] != state
            states[.accessibility] = state
            if running && (changed || (state == .granted && retry.contains(.tap))) {
                changes.insert(.tap)
            }
        }
        return changes
    }
}
