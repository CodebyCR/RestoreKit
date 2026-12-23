/// Mirrors SwiftUI's `ScenePhase`, kept as its own type so the persistence
/// logic in this package can be built, used and tested without importing
/// SwiftUI at all (e.g. on a headless target or in a plain unit test).
public enum RestorePhase: Sendable, Equatable {
    /// The scene is in the foreground and interactive.
    case active
    /// The scene is visible but not interactive, e.g. while the app switcher is open.
    case inactive
    /// The scene is not visible; the app may be suspended or ended.
    case background
}

#if canImport(SwiftUI)
public import SwiftUI

/// Bridges SwiftUI's scene phase to RestoreKit.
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
