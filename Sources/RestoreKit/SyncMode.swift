/// Where a `RestorableController` keeps its file: on this device only, or in
/// iCloud, shared by the user's devices.
///
/// Not every app wants its state on every device. A document organizer may
/// rather keep each device's own workspace (`.deviceOnly`); a game may want
/// the save games to follow the player (`.iCloud`).
///
/// Either way, saves merge slot by slot (`PersistedSlots.merged(with:)`):
/// when another process — the same Mac app opened twice — or another device
/// wrote the file, each slot keeps the later change, so two windows or two
/// devices working on different slots never undo each other's work.
public enum SyncMode: Sendable, Hashable {
    /// The file stays at the controller's `fileURL`.
    case deviceOnly

    /// The file lives in the app's iCloud container, under the file name of
    /// the controller's `fileURL`, outside `Documents`, so the Files app does
    /// not show it. A copy is kept at `fileURL` as well: the state stays on
    /// the device when the user signs out of iCloud, and a launch without
    /// iCloud still finds it. At launch the two are merged slot by slot.
    ///
    /// Needs the iCloud capability with iCloud Documents and a container.
    /// - Parameter containerIdentifier: the container, e.g.
    ///   `iCloud.com.example.app`; `nil` for the first one in the app's
    ///   entitlements.
    ///
    /// If iCloud is not available — signed out, the capability missing, or a
    /// platform without iCloud — the controller works as `.deviceOnly` and
    /// logs it. Whether iCloud is there is checked once, at the first load or
    /// save of the process. A change made on another device arrives with the
    /// next restore (by default on every return to `.active`).
    case iCloud(containerIdentifier: String? = nil)
}
