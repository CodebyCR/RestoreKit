import Foundation
import Observation

/// What `RestorableController` and `SlotsRestorableController` share: when to
/// save and restore, and the rules that keep a good file from being
/// overwritten. The controllers only say what to write and where a loaded
/// value goes.
///
/// One implementation for both, so a rule — above all "could not read is
/// not nothing there" (`isSavingSuspended`) — cannot hold for one kind of
/// target and not the other.
@MainActor
@Observable
final class PersistenceCore<Saved: Codable & Sendable> {
    private(set) var lastError: (any Error)?
    private(set) var isSavingSuspended = false
    private(set) var hasRestored = false

    @ObservationIgnored private let store: AtomicJSONFileStore<Saved>
    @ObservationIgnored private let strategy: RestoreStrategy<Saved>
    @ObservationIgnored private let phasesThatTriggerSave: Set<RestorePhase>
    @ObservationIgnored private let phasesThatTriggerRestore: Set<RestorePhase>
    @ObservationIgnored private let waitsForRestoreBeforeSaving: Bool
    @ObservationIgnored private let snapshot: () -> Saved
    @ObservationIgnored private let apply: (consuming Saved) -> Void

    init(
        fileURL: URL,
        strategy: RestoreStrategy<Saved>,
        phasesThatTriggerSave: Set<RestorePhase>,
        phasesThatTriggerRestore: Set<RestorePhase>,
        waitsForRestoreBeforeSaving: Bool,
        snapshot: @escaping () -> Saved,
        apply: @escaping (consuming Saved) -> Void
    ) {
        store = AtomicJSONFileStore(fileURL: fileURL)
        self.strategy = strategy
        self.phasesThatTriggerSave = phasesThatTriggerSave
        self.phasesThatTriggerRestore = phasesThatTriggerRestore
        self.waitsForRestoreBeforeSaving = waitsForRestoreBeforeSaving
        self.snapshot = snapshot
        self.apply = apply
    }

    func handle(_ phase: RestorePhase) async {
        if phasesThatTriggerRestore.contains(phase) {
            await restoreIfAvailable()
        }
        if phasesThatTriggerSave.contains(phase) {
            await save()
        }
    }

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
            try await store.save(snapshot())
            lastError = nil
        } catch {
            lastError = error
        }
    }

    func restoreIfAvailable() async {
        let result = await store.load()
        switch strategy.decide(result) {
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
