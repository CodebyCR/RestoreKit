/// A `Restorable` whose persistence is exactly its `RestorableStateMachine`:
/// declare the `stateMachine` property and both requirements are implemented
/// for you.
///
/// ```swift
/// @MainActor
/// final class NoteEditor: StateMachineRestorable {
///     let stateMachine = RestorableStateMachine(
///         initial: NoteState(title: "", paragraphs: []),
///         capacity: HistoryCapacity(initial: 20, maximum: 200)
///     )
/// }
/// ```
///
/// `State` is inferred from the type of `stateMachine`. A conforming type can
/// still implement `snapshotForPersistence()` or `restore(from:)` itself — its
/// own implementation wins over the default.
@MainActor
public protocol StateMachineRestorable: Restorable {
    // Restated so that Swift infers `State` from `stateMachine`; with the
    // associated type declared only in `Restorable`, the inference fails and
    // every conforming type would need a `typealias State = …`.
    associatedtype State

    /// The state machine that holds the current state and the undo/redo
    /// history to persist.
    var stateMachine: RestorableStateMachine<State> { get }
}

/// Both `Restorable` requirements, from `stateMachine`.
extension StateMachineRestorable {
    /// `stateMachine.persistedHistory()`.
    ///
    /// `@inlinable`, so the client module specializes it for its own `State`
    /// like the state machine's own hot paths.
    @inlinable
    public func snapshotForPersistence() -> PersistedHistory<State> {
        stateMachine.persistedHistory()
    }

    /// `stateMachine.restore(from:)`, moving `history` through instead of
    /// copying it.
    @inlinable
    public func restore(from history: consuming PersistedHistory<State>) {
        stateMachine.restore(from: history)
    }
}
