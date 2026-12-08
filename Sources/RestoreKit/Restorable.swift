import Foundation

/// Conform to `Restorable` to let a `RestorableController` drive your
/// undo/redo state machine through the app's scene lifecycle.
///
/// You decide what counts as "the state to persist" — usually
/// `stateMachine.persistedHistory()` — and what happens when a previously
/// saved state comes back, usually `stateMachine.restore(from:)`. When that
/// forward is all you need, conform to `StateMachineRestorable` instead and
/// both methods are provided. Written out, a typical adopter looks like this:
///
/// ```swift
/// @MainActor
/// final class NoteEditor: Restorable {
///     let stateMachine: RestorableStateMachine<NoteState>
///
///     init(initial: NoteState) {
///         stateMachine = RestorableStateMachine(initial: initial, stackCapacity: 10)
///     }
///
///     func snapshotForPersistence() -> PersistedHistory<NoteState> {
///         stateMachine.persistedHistory()
///     }
///
///     func restore(from history: consuming PersistedHistory<NoteState>) {
///         stateMachine.restore(from: history)
///     }
/// }
/// ```
@MainActor
public protocol Restorable: AnyObject {
    associatedtype State: Codable & Sendable

    /// Called right before the state gets written to disk, e.g. when the
    /// scene is about to leave `.active`. Return what should be persisted.
    func snapshotForPersistence() -> PersistedHistory<State>

    /// Called after a previously persisted state was loaded from disk, e.g.
    /// when the scene becomes `.active` again.
    ///
    /// `history` is `consuming`: write `consuming` in your implementation too
    /// and pass it on to `RestorableStateMachine.restore(from:)` as its last
    /// use, and it is moved instead of copied. An implementation without
    /// `consuming` still conforms; it just copies the history once.
    func restore(from history: consuming PersistedHistory<State>)
}
