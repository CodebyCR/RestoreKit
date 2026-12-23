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
///         stateMachine = RestorableStateMachine(initial: initial, capacity: 10)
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
    /// The state being persisted; inferred from the two methods.
    associatedtype State: Codable & Sendable

    /// What is written to the file. `PersistedHistory<State>` unless the
    /// target persists slots (`PersistedSlots<State>`, as `StateSlots`
    /// does); inferred from the two methods, so a conforming type never
    /// names it.
    associatedtype Persisted: PersistedValue = PersistedHistory<State> where Persisted.State == State

    /// Called right before the state gets written to disk, e.g. when the
    /// scene is about to leave `.active`. Return what should be persisted.
    func snapshotForPersistence() -> Persisted

    /// Called after a previously persisted state was loaded from disk, e.g.
    /// when the scene becomes `.active` again.
    ///
    /// `history` is `consuming`: write `consuming` in your implementation too
    /// and pass it on to `RestorableStateMachine.restore(from:)` as its last
    /// use, and it is moved instead of copied. An implementation without
    /// `consuming` still conforms; it just copies the history once.
    func restore(from history: consuming Persisted)
}

/// A value a `RestorableController` writes to its file: `PersistedHistory`
/// (one undo history) or `PersistedSlots` (several). The two share one file
/// format, so each reads the other's files: a single history comes back as
/// slot 0, a slots file read as a single history is its active slot.
public protocol PersistedValue: Codable, Sendable {
    /// The state inside: of the history, or of every slot.
    associatedtype State: Codable & Sendable
}

/// A single undo history is a value a controller writes.
extension PersistedHistory: PersistedValue {}
/// Slots are a value a controller writes, in the format of a single history with more beside it.
extension PersistedSlots: PersistedValue {}
