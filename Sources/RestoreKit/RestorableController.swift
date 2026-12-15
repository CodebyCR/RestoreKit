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
/// Note: this only ever persists the current state, not who else may be
/// concurrently writing to the same file — running several scenes against
/// one `RestorableController`/file pair at once is out of scope for this
/// type; see the package README for that open question.
@MainActor
@Observable
public final class RestorableController<Target: Restorable> {
    public private(set) var lastError: (any Error)?

    private let target: Target
    private let store: AtomicJSONFileStore<PersistedHistory<Target.State>>
    private let strategy: RestoreStrategy<PersistedHistory<Target.State>>
    private let phasesThatTriggerSave: Set<RestorePhase>
    private let phasesThatTriggerRestore: Set<RestorePhase>
    private let waitsForRestoreBeforeSaving: Bool

    /// - Parameters:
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
    public init(
        target: Target,
        fileURL: URL,
        strategy: RestoreStrategy<PersistedHistory<Target.State>> = .setAndForget,
        phasesThatTriggerSave: Set<RestorePhase> = [.background, .inactive],
        phasesThatTriggerRestore: Set<RestorePhase> = [.active],
        waitsForRestoreBeforeSaving: Bool = false
    ) {
        self.target = target
        self.store = AtomicJSONFileStore(fileURL: fileURL)
        self.strategy = strategy
        self.phasesThatTriggerSave = phasesThatTriggerSave
        self.phasesThatTriggerRestore = phasesThatTriggerRestore
        self.waitsForRestoreBeforeSaving = waitsForRestoreBeforeSaving
    }

    /// Reacts to a scene-phase change: saves when entering a phase listed
    /// in `phasesThatTriggerSave`, restores when entering one listed in
    /// `phasesThatTriggerRestore` (by default: returning to `.active`).
    public func handle(_ phase: RestorePhase) async {
        if phasesThatTriggerRestore.contains(phase) {
            await restoreIfAvailable()
        }
        if phasesThatTriggerSave.contains(phase) {
            await save()
        }
    }

    /// Set by `restoreIfAvailable()` when the saved file could not be read
    /// (`RestoreDecision.startFreshWithoutSaving`): `save()` then does
    /// nothing for the rest of the process, so the file is not overwritten.
    public private(set) var isSavingSuspended = false

    /// `true` once a `restoreIfAvailable()` has finished, whatever it decided.
    public private(set) var hasRestored = false

    /// Persists the target's current state right now — unless
    /// `isSavingSuspended`, or `waitsForRestoreBeforeSaving` and the first
    /// restore hasn't finished yet. Skipped saves are logged (category
    /// `Controller`); a failed save is logged by the store and kept in
    /// `lastError`.
    public func save() async {
        guard !isSavingSuspended else {
            RestoreKitLog.controller.notice(
                "Save skipped: saving is suspended because the saved file could not be read"
            )
            return
        }
        guard hasRestored || !waitsForRestoreBeforeSaving else {
            RestoreKitLog.controller.debug("Save skipped: the launch restore has not finished yet")
            return
        }
        do {
            try await store.save(target.snapshotForPersistence())
            lastError = nil
        } catch {
            lastError = error
        }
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
        let result = await store.load()
        switch strategy.decide(result) {
        case .restore(let history):
            target.restore(from: history)
            lastError = nil
            RestoreKitLog.controller.info("Restored the saved state")
        case .startFresh:
            lastError = result.failure
            if let failure = result.failure {
                RestoreKitLog.controller.error(
                    "Saved state discarded, starting fresh: \(failure.restoreKitCode, privacy: .public)"
                )
            } else {
                RestoreKitLog.controller.info("Nothing to restore, starting fresh")
            }
        case .startFreshWithoutSaving(let error):
            isSavingSuspended = true
            lastError = error
            RestoreKitLog.controller.error(
                "Saved file could not be read, starting fresh and suspending saves for this run: \(error.restoreKitCode, privacy: .public)"
            )
        }
        hasRestored = true
    }
}
