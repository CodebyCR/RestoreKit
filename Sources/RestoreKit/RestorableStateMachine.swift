import Foundation

/// Drives undo/redo for a single piece of state using the Memento pattern:
/// every mutation is captured as a whole new `State` value rather than as an
/// invertible command, so there is no way to land in an inconsistent
/// in-between state.
///
/// `State` is expected to be a small, value-type snapshot — references and
/// index ranges rather than the underlying data itself — so that keeping
/// several of them on the undo/redo stacks stays cheap.
///
/// The hot paths are `@inlinable`, so a client module specializes them for
/// its own `State` instead of calling a generic implementation across the
/// module boundary (see README, "Performance").
@MainActor
public final class RestorableStateMachine<State: Codable & Sendable> {
    /// The state as it is now.
    @inlinable public var current: State { _current }

    // Internal rather than private so the @inlinable API below can use them;
    // not part of the public API.
    // swiftlint:disable:next identifier_name - backing storage for the public `current`
    @usableFromInline internal var _current: State
    @usableFromInline internal var undoStack: UndoRedoStack<State>
    @usableFromInline internal var redoStack: UndoRedoStack<State>

    public init(initial: State, stackCapacity: Int = 10) {
        self._current = initial
        self.undoStack = UndoRedoStack(capacity: stackCapacity)
        self.redoStack = UndoRedoStack(capacity: stackCapacity)
    }

    @inlinable public var canUndo: Bool { !undoStack.isEmpty }
    @inlinable public var canRedo: Bool { !redoStack.isEmpty }
    @inlinable public var stackCapacity: Int { undoStack.capacity }

    /// Applies a new state resulting from a user action.
    ///
    /// Pushes the current state onto the undo stack (dropping the oldest
    /// entry once `stackCapacity` is exceeded) and clears the redo stack,
    /// since it is no longer reachable from the new state.
    ///
    /// Ownership: `newState` is `consuming`, and `swap` moves it into
    /// `current` while moving the old `current` out — onto the undo stack.
    /// No state is copied and none is destroyed on the way; `undo()` and
    /// `redo()` move states between the stacks the same way.
    @inlinable
    public func apply(_ newState: consuming State) {
        swap(&_current, &newState)
        undoStack.push(newState)
        redoStack.removeAll()
    }

    @inlinable
    @discardableResult
    public func undo() -> State? {
        guard var state = undoStack.pop() else { return nil }
        swap(&_current, &state)
        redoStack.push(state)
        return _current
    }

    @inlinable
    @discardableResult
    public func redo() -> State? {
        guard var state = redoStack.pop() else { return nil }
        swap(&_current, &state)
        undoStack.push(state)
        return _current
    }

    /// Replaces the current state without touching the undo/redo history.
    /// Mainly useful in tests or migrations; prefer `restore(from:)` when
    /// bringing back a persisted history.
    @inlinable
    public func setCurrentWithoutHistory(_ state: consuming State) {
        _current = state
    }

    /// Packages the current state and both stacks for persistence.
    @inlinable
    public func persistedHistory(savedAt: Date = Date()) -> PersistedHistory<State> {
        PersistedHistory(
            current: _current,
            undoStack: undoStack.elements,
            redoStack: redoStack.elements,
            savedAt: savedAt
        )
    }

    /// Replaces state and both stacks with a previously persisted history,
    /// e.g. right after the app returns to the foreground. The stacks are
    /// trimmed to this machine's `stackCapacity` if the persisted history
    /// somehow holds more entries than that.
    ///
    /// `history` is `consuming`, and its parts are moved out rather than
    /// copied: pass a history you no longer need (as `Restorable.restore(from:)`
    /// usually does) and nothing is copied at all.
    @inlinable
    public func restore(from history: consuming PersistedHistory<State>) {
        swap(&_current, &history.current)
        undoStack = UndoRedoStack(capacity: undoStack.capacity, elements: Self.take(&history.undoStack))
        redoStack = UndoRedoStack(capacity: redoStack.capacity, elements: Self.take(&history.redoStack))
    }

    /// Moves an array out of `array`, leaving it empty — so the caller's
    /// buffer is handed on uniquely referenced instead of shared.
    @inlinable
    internal static func take(_ array: inout [State]) -> [State] {
        var taken: [State] = []
        swap(&taken, &array)
        return taken
    }
}
