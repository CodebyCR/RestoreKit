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

    /// Persists the target's current state right now.
    public func save() async {
        do {
            try await store.save(target.snapshotForPersistence())
            lastError = nil
        } catch {
            lastError = error
        }
    }

    /// Loads the last saved state, if any, and forwards it to the target.
    ///
    /// A missing file (first launch) or a corrupted one are both treated as
    /// "nothing to restore": the target simply keeps whatever state it
    /// already has, rather than the app crashing or getting stuck.
    public func restoreIfAvailable() async {
        switch await store.load() {
        case .loaded(let history):
            target.restore(from: history)
            lastError = nil
        case .missing:
            break
        case .corrupted(let error):
            lastError = error
        }
    }
}
