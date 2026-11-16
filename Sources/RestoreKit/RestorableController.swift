import Foundation
import Observation

/// Watches scene-phase changes and persists/restores a `Restorable`'s state
/// through an `AtomicJSONFileStore`.
///
/// Typical usage in a SwiftUI app:
///
/// ```swift
/// struct RootView: View {
///     @Environment(\.scenePhase) private var scenePhase
///     let controller: RestorableController<PDFGridViewModel>
///
///     var body: some View {
///         ContentView()
///             .task { await controller.restoreIfAvailable() }
///             .onChange(of: scenePhase) { _, newPhase in
///                 Task { await controller.handle(newPhase.asRestorePhase) }
///             }
///     }
/// }
/// ```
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
    private let phasesThatTriggerSave: Set<RestorePhase>

    public init(
        target: Target,
        fileURL: URL,
        phasesThatTriggerSave: Set<RestorePhase> = [.background, .inactive]
    ) {
        self.target = target
        self.store = AtomicJSONFileStore(fileURL: fileURL)
        self.phasesThatTriggerSave = phasesThatTriggerSave
    }

    /// Reacts to a scene-phase change: saves when entering a phase listed
    /// in `phasesThatTriggerSave`, restores when returning to `.active`.
    public func handle(_ phase: RestorePhase) async {
        switch phase {
        case .active:
            await restoreIfAvailable()
        case .inactive, .background:
            if phasesThatTriggerSave.contains(phase) {
                await save()
            }
        }
    }

    /// Set by `restoreIfAvailable()` when the saved file could not be read
    /// (`RestoreDecision.startFreshWithoutSaving`): `save()` then does
    /// nothing for the rest of the process, so the file is not overwritten.
    public private(set) var isSavingSuspended = false

    /// Persists the target's current state right now — unless
    /// `isSavingSuspended`.
    public func save() async {
        guard !isSavingSuspended else { return }
        do {
            try await store.save(target.snapshotForPersistence())
            lastError = nil
        } catch {
            lastError = error
        }
    }

    /// Loads the last saved state, if any, and forwards it to the target,
    /// decided by `RestoreStrategy.setAndForget`.
    ///
    /// A missing file (first launch) or one that does not decode both mean
    /// "nothing to restore": the target simply keeps whatever state it
    /// already has, rather than the app crashing or getting stuck. A file
    /// that could not be read suspends saving — see `isSavingSuspended`.
    public func restoreIfAvailable() async {
        switch await store.load(using: .setAndForget) {
        case .restore(let history):
            target.restore(from: history)
            lastError = nil
        case .startFresh:
            break
        case .startFreshWithoutSaving(let error):
            isSavingSuspended = true
            lastError = error
        }
    }
}
