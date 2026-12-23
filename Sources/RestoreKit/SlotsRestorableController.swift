public import Foundation
public import Observation

/// Conform to `SlotsRestorable` to let a `SlotsRestorableController` save and
/// restore several states at once — `StateSlots` (A/B, each slot with its
/// own undo history) or `SaveSlots` (save games: the latest state per slot,
/// no history).
///
/// Both types conform themselves, so the simplest setup hands one straight
/// to the controller:
///
/// ```swift
/// let games = SaveSlots<Int, GameSnapshot>()
/// let controller = SlotsRestorableController(target: games, fileURL: url)
/// ```
///
/// An app that does something around saving or restoring — folds a running
/// game in before it is written, reopens the last game afterwards — writes
/// its own target and forwards to the slots:
///
/// ```swift
/// @MainActor
/// final class GameRestoration: SlotsRestorable {
///     let game: GameViewModel
///
///     func persistedSlots() -> PersistedSaveSlots<Level, GameSnapshot> {
///         game.storeRunningGame()
///         return game.savedGames.persistedSlots()
///     }
///
///     func restore(from saved: consuming PersistedSaveSlots<Level, GameSnapshot>) {
///         game.savedGames.restore(from: saved)
///         game.reopenActiveGame()
///     }
/// }
/// ```
///
/// A separate protocol from `Restorable`, which names `PersistedHistory` in
/// both requirements: existing conformers stay as they are.
@MainActor
public protocol SlotsRestorable: AnyObject {
    /// What is written to the file: `PersistedSlots<State>` for `StateSlots`,
    /// `PersistedSaveSlots<Key, State>` for `SaveSlots`. Inferred from the
    /// two methods.
    associatedtype Persisted: Codable & Sendable

    /// Called right before the slots are written to disk. Return what should
    /// be persisted.
    func persistedSlots() -> Persisted

    /// Called after previously saved slots were loaded from disk. Write
    /// `consuming` in the implementation too and pass `saved` on as its last
    /// use, and it is moved instead of copied.
    func restore(from saved: consuming Persisted)
}

extension StateSlots: SlotsRestorable {}

/// Watches scene-phase changes and persists/restores a `SlotsRestorable`'s
/// slots through an `AtomicJSONFileStore` — `RestorableController` for
/// `StateSlots` and `SaveSlots`.
///
/// Same behaviour as `RestorableController`, from the same code: the same
/// `RestoreStrategy`, the same phases, `waitsForRestoreBeforeSaving`, and
/// `isSavingSuspended` after a file that could not be read, so a good file
/// is never overwritten.
///
/// ```swift
/// struct RootView: View {
///     @Environment(\.scenePhase) private var scenePhase
///     let controller: SlotsRestorableController<SaveSlots<Int, GameSnapshot>>
///
///     var body: some View {
///         ContentView()
///             .task(name: "Restore saved games", priority: .userInitiated) { await controller.restoreIfAvailable() }
///             .onChange(of: scenePhase) { _, newPhase in
///                 Task(name: "Handle scene phase", priority: .userInitiated) { await controller.handle(newPhase.asRestorePhase) }
///             }
///     }
/// }
/// ```
///
/// A file written from a single `RestorableStateMachine` restores through a
/// controller for `StateSlots` as slot 0, with its undo/redo history (see
/// `PersistedSlots`).
@MainActor
@Observable
public final class SlotsRestorableController<Target: SlotsRestorable> {
    @ObservationIgnored private let target: Target
    @ObservationIgnored private let core: PersistenceCore<Target.Persisted>

    /// - Parameters:
    ///   - strategy: decides what a load does with what the store found;
    ///     `.setAndForget` unless the app needs its own answer for a case.
    ///   - phasesThatTriggerSave: phases in which `handle(_:)` saves.
    ///   - phasesThatTriggerRestore: phases in which `handle(_:)` restores.
    ///     Pass `[]` for slots that live on in memory while the app is in the
    ///     background — save games, usually — and call `restoreIfAvailable()`
    ///     once at launch instead.
    ///   - waitsForRestoreBeforeSaving: when `true`, `save()` does nothing
    ///     until the first `restoreIfAvailable()` has finished, so empty
    ///     slots are never written over the saved ones. Off by default, as in
    ///     `RestorableController`.
    public init(
        target: Target,
        fileURL: URL,
        strategy: RestoreStrategy<Target.Persisted> = .setAndForget,
        phasesThatTriggerSave: Set<RestorePhase> = [.background, .inactive],
        phasesThatTriggerRestore: Set<RestorePhase> = [.active],
        waitsForRestoreBeforeSaving: Bool = false
    ) {
        self.target = target
        core = PersistenceCore(
            fileURL: fileURL,
            strategy: strategy,
            phasesThatTriggerSave: phasesThatTriggerSave,
            phasesThatTriggerRestore: phasesThatTriggerRestore,
            waitsForRestoreBeforeSaving: waitsForRestoreBeforeSaving,
            snapshot: { target.persistedSlots() },
            apply: { target.restore(from: $0) }
        )
    }

    /// The error of the last save or restore that failed; `nil` after one
    /// that succeeded.
    public var lastError: (any Error)? { core.lastError }

    /// Set by `restoreIfAvailable()` when the saved file could not be read:
    /// `save()` then does nothing for the rest of the process.
    public var isSavingSuspended: Bool { core.isSavingSuspended }

    /// `true` once a `restoreIfAvailable()` has finished, whatever it decided.
    public var hasRestored: Bool { core.hasRestored }

    /// Saves when entering a phase in `phasesThatTriggerSave`, restores when
    /// entering one in `phasesThatTriggerRestore`.
    public func handle(_ phase: RestorePhase) async {
        await core.handle(phase)
    }

    /// Persists the slots right now — unless `isSavingSuspended`, or
    /// `waitsForRestoreBeforeSaving` and the first restore hasn't finished.
    /// Call it after a change that must survive a crash, e.g. a game put
    /// into its slot.
    public func save() async {
        await core.save()
    }

    /// Loads the saved slots, if any, and forwards them to the target as the
    /// `strategy` decides. Missing or undecodable file: the slots stay as
    /// they are (the error, if any, in `lastError`). Unreadable file: also
    /// suspends saving.
    public func restoreIfAvailable() async {
        await core.restoreIfAvailable()
    }
}
