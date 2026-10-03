import Foundation

/// Drives undo/redo for a single piece of state using the Memento pattern:
/// every mutation is captured as a whole new `State` value rather than as an
/// invertible command, so there is no way to land in an inconsistent
/// in-between state.
///
/// `State` is expected to be a small, value-type snapshot — references and
/// index ranges rather than the underlying data itself — so that keeping
/// several of them on the undo/redo stacks stays cheap.
@MainActor
public final class RestorableStateMachine<State: Codable & Sendable> {
    public private(set) var current: State
    private var undoStack: UndoRedoStack<State>
    private var redoStack: UndoRedoStack<State>

    public init(initial: State, stackCapacity: Int = 10) {
        self.current = initial
        self.undoStack = UndoRedoStack(capacity: stackCapacity)
        self.redoStack = UndoRedoStack(capacity: stackCapacity)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var stackCapacity: Int { undoStack.capacity }

    /// Applies a new state resulting from a user action.
    ///
    /// Pushes the current state onto the undo stack (dropping the oldest
    /// entry once `stackCapacity` is exceeded) and clears the redo stack,
    /// since it is no longer reachable from the new state.
    public func apply(_ newState: State) {
        undoStack.push(current)
        redoStack.removeAll()
        current = newState
    }

    @discardableResult
    public func undo() -> State? {
        guard let previous = undoStack.pop() else { return nil }
        redoStack.push(current)
        current = previous
        return current
    }

    @discardableResult
    public func redo() -> State? {
        guard let next = redoStack.pop() else { return nil }
        undoStack.push(current)
        current = next
        return current
    }

    /// Replaces the current state without touching the undo/redo history.
    /// Mainly useful in tests or migrations; prefer `restore(from:)` when
    /// bringing back a persisted history.
    public func setCurrentWithoutHistory(_ state: State) {
        current = state
    }

    /// Packages the current state and both stacks for persistence.
    public func persistedHistory(savedAt: Date = Date()) -> PersistedHistory<State> {
        PersistedHistory(
            current: current,
            undoStack: undoStack.elements,
            redoStack: redoStack.elements,
            savedAt: savedAt
        )
    }

    /// Replaces state and both stacks with a previously persisted history,
    /// e.g. right after the app returns to the foreground. The stacks are
    /// trimmed to this machine's `stackCapacity` if the persisted history
    /// somehow holds more entries than that.
    public func restore(from history: PersistedHistory<State>) {
        current = history.current
        undoStack = UndoRedoStack(capacity: undoStack.capacity, elements: history.undoStack)
        redoStack = UndoRedoStack(capacity: redoStack.capacity, elements: history.redoStack)
    }
}
