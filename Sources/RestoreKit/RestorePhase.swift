/// Mirrors SwiftUI's `ScenePhase`, kept as its own type so the persistence
/// logic in this package can be built, used and tested without importing
/// SwiftUI at all (e.g. on a headless target or in a plain unit test).
public enum RestorePhase: Sendable, Equatable {
    case active
    case inactive
    case background
}

#if canImport(SwiftUI)
public import SwiftUI

extension ScenePhase {
    /// Maps SwiftUI's `ScenePhase` onto `RestorePhase`.
    public var asRestorePhase: RestorePhase {
        switch self {
        case .active:
            return .active
        case .inactive:
            return .inactive
        case .background:
            return .background
        @unknown default:
            return .background
        }
    }
}
#endif
