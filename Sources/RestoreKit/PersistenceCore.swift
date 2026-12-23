import Foundation
import Observation

/// The save/restore logic behind `RestorableController`: when to save and
/// restore, and the rules that keep a good file from being overwritten. The
/// controller only says what to write and where a loaded value goes.
///
/// Generic over what is written, so a single history and slots go through
/// the same code, and a rule — above all "could not read is not nothing
/// there" (`isSavingSuspended`) — cannot hold for one and not the other.
@MainActor
@Observable
final class PersistenceCore<Saved: PersistedValue> {
    /// The error of the last save or restore that failed; `nil` after one that succeeded.
    private(set) var lastError: (any Error)?
    /// Set after a file that could not be read: no save for the rest of the process.
    private(set) var isSavingSuspended = false
    /// `true` once a restore has finished, whatever it decided.
    private(set) var hasRestored = false

    /// Reads, merges and writes the file (with iCloud, both files), off the main actor.
    @ObservationIgnored private let files: PersistenceFiles<Saved>
    /// Decides what a load does with what the store found.
    @ObservationIgnored private let strategy: RestoreStrategy<Saved>
    /// Phases in which `handle(_:)` saves.
    @ObservationIgnored private let phasesThatTriggerSave: Set<RestorePhase>
    /// Phases in which `handle(_:)` restores.
    @ObservationIgnored private let phasesThatTriggerRestore: Set<RestorePhase>
    /// Whether `save()` waits for the first restore.
    @ObservationIgnored private let waitsForRestoreBeforeSaving: Bool
    /// Asks the target what to write.
    @ObservationIgnored private let snapshot: () -> Saved
    /// Hands a restored value to the target.
    @ObservationIgnored private let apply: (consuming Saved) -> Void

    /// Takes the controller's settings, and two closures in place of the target: what to write, and where a
    /// loaded value goes.
    init(
        fileURL: URL,
        strategy: RestoreStrategy<Saved>,
        phasesThatTriggerSave: Set<RestorePhase>,
        phasesThatTriggerRestore: Set<RestorePhase>,
        waitsForRestoreBeforeSaving: Bool,
        sync: SyncMode,
        snapshot: @escaping () -> Saved,
        apply: @escaping (consuming Saved) -> Void
    ) {
        files = PersistenceFiles(fileURL: fileURL, sync: sync)
        self.strategy = strategy
        self.phasesThatTriggerSave = phasesThatTriggerSave
        self.phasesThatTriggerRestore = phasesThatTriggerRestore
        self.waitsForRestoreBeforeSaving = waitsForRestoreBeforeSaving
        self.snapshot = snapshot
        self.apply = apply
    }

    /// Restores and/or saves, as the phase sets say.
    func handle(_ phase: RestorePhase) async {
        if phasesThatTriggerRestore.contains(phase) {
            await restoreIfAvailable()
        }
        if phasesThatTriggerSave.contains(phase) {
            await save()
        }
    }

    /// Writes what `snapshot` returns, unless saving is suspended or the first restore has not finished while
    /// `waitsForRestoreBeforeSaving`.
    func save() async {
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
            try await files.save(snapshot(), now: Date())
            lastError = nil
        } catch {
            lastError = error
        }
    }

    /// Loads the file and acts on the strategy's decision; every outcome is logged.
    func restoreIfAvailable() async {
        let result = await files.load()
        let decision = strategy.decide(result)
        // What the next save compares with, to tell which slots changed.
        if case .restore(let saved) = decision {
            await files.adoptBaseline(saved)
        } else {
            await files.adoptBaseline(snapshot())
        }
        switch decision {
        case .restore(let saved):
            apply(saved)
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
