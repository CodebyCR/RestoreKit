public import Foundation
public import Observation

/// Watches scene-phase changes and persists/restores a `Restorable`'s state
/// through an `AtomicJSONFileStore`.
///
/// Typical usage in a SwiftUI app:
///
/// ```swift
/// struct RootView: View {
///     @Environment(\.scenePhase) private var scenePhase
///     let controller: RestorableController<NoteEditor>
///
///     var body: some View {
///         ContentView()
///             .task(name: "Restore saved state", priority: .userInitiated) { await controller.restoreIfAvailable() }
///             .onChange(of: scenePhase) { _, newPhase in
///                 Task(name: "Handle scene phase", priority: .userInitiated) { await controller.handle(newPhase.asRestorePhase) }
///             }
///     }
/// }
/// ```
///
/// Both tasks are named (they show up in Instruments and the debugger) and run
/// `.userInitiated`: the launch restore decides what the user sees first, and
/// the save on `.inactive`/`.background` has to finish before the app is
/// suspended — at a lower priority it could still be waiting when that happens.
///
/// Another process (the same Mac app opened twice) or another device
/// (`SyncMode.iCloud`) may write the same file: each save merges with it slot
/// by slot, the later change winning (`PersistedSlots.merged(with:)`). A
/// single history counts as one slot. Several windows of one process share
/// one `StateSlots` and one controller instead.
///
/// The target may be a single history (`StateMachineRestorable`, or your
/// own `Restorable`) or slots: `StateSlots` is a `Restorable` itself, and
/// writes `PersistedSlots`. Both file shapes read each other, so an app can
/// move from one to the other and keep its file.
@MainActor
@Observable
public final class RestorableController<Target: Restorable> {
    /// The error of the last save or restore that failed; `nil` after one
    /// that succeeded.
    public var lastError: (any Error)? { core.lastError }

    /// The object whose state is saved and restored.
    private let target: Target
    /// The shared save/restore logic.
    private let core: PersistenceCore<Target.Persisted>

    /// - Parameters:
    ///   - target: the object whose state is saved and restored; the
    ///     controller keeps it.
    ///   - fileURL: where the state is written, e.g. in Application Support;
    ///     with `SyncMode.iCloud`, the copy on the device.
    ///   - strategy: decides what a load does with what the store found;
    ///     `.setAndForget` unless the app needs its own answer for a case.
    ///   - phasesThatTriggerSave: phases in which `handle(_:)` saves.
    ///   - phasesThatTriggerRestore: phases in which `handle(_:)` restores.
    ///     Pass `[]` for a target whose state lives on in memory while the
    ///     app is in the background (a running game, say) and call
    ///     `restoreIfAvailable()` once at launch instead — restoring on every
    ///     return to `.active` would replace newer in-memory state.
    ///   - waitsForRestoreBeforeSaving: when `true`, `save()` does nothing
    ///     until the first `restoreIfAvailable()` has finished (see
    ///     `hasRestored`). Without it, a save that lands before the launch
    ///     restore — the app sent to the background right after launch, say —
    ///     writes the target's still-empty state over the saved file. Off by
    ///     default for compatibility: a controller that only ever saves would
    ///     otherwise never write anything.
    ///   - sync: on this device only (the default), or in iCloud, shared by
    ///     the user's devices — see `SyncMode`. Either way a save merges slot
    ///     by slot with what another process or device wrote in between.
    public init(
        target: Target,
        fileURL: URL,
        strategy: RestoreStrategy<Target.Persisted> = .setAndForget,
        phasesThatTriggerSave: Set<RestorePhase> = [.background, .inactive],
        phasesThatTriggerRestore: Set<RestorePhase> = [.active],
        waitsForRestoreBeforeSaving: Bool = false,
        sync: SyncMode = .deviceOnly
    ) {
        self.target = target
        core = PersistenceCore(
            fileURL: fileURL,
            strategy: strategy,
            phasesThatTriggerSave: phasesThatTriggerSave,
            phasesThatTriggerRestore: phasesThatTriggerRestore,
            waitsForRestoreBeforeSaving: waitsForRestoreBeforeSaving,
            sync: sync,
            snapshot: { target.snapshotForPersistence() },
            apply: { target.restore(from: $0) }
        )
    }

    /// Reacts to a scene-phase change: saves when entering a phase listed
    /// in `phasesThatTriggerSave`, restores when entering one listed in
    /// `phasesThatTriggerRestore` (by default: returning to `.active`).
    public func handle(_ phase: RestorePhase) async {
        await core.handle(phase)
    }

    /// Set by `restoreIfAvailable()` when the saved file could not be read
    /// (`RestoreDecision.startFreshWithoutSaving`): `save()` then does
    /// nothing for the rest of the process, so the file is not overwritten.
    public var isSavingSuspended: Bool { core.isSavingSuspended }

    /// `true` once a `restoreIfAvailable()` has finished, whatever it decided.
    public var hasRestored: Bool { core.hasRestored }

    /// Persists the target's current state right now — unless
    /// `isSavingSuspended`, or `waitsForRestoreBeforeSaving` and the first
    /// restore hasn't finished yet. Skipped saves are logged (category
    /// `Controller`); a failed save is logged by the store and kept in
    /// `lastError`.
    public func save() async {
        await core.save()
    }

    /// Loads the last saved state, if any, and forwards it to the target,
    /// decided by the controller's `strategy` (`.setAndForget` by default).
    ///
    /// A missing file (first launch) or one that does not decode both mean
    /// "nothing to restore": the target simply keeps whatever state it
    /// already has, rather than the app crashing or getting stuck. A file
    /// that does not decode still leaves its error in `lastError`, so the app
    /// can tell "first launch" from "saved state was lost". A file that could
    /// not be read suspends saving — see `isSavingSuspended`.
    ///
    /// Every outcome is logged (category `Controller`).
    public func restoreIfAvailable() async {
        await core.restoreIfAvailable()
    }
}
