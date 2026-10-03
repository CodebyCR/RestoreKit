import Foundation

/// A bounded LIFO stack used for undo/redo history.
///
/// Pushing beyond `capacity` silently drops the oldest entry first, so
/// memory stays bounded no matter how long a session runs or how many
/// actions the user performs.
public struct UndoRedoStack<State: Sendable>: Sendable {
    public let capacity: Int
    private var storage: [State]

    /// Creates an empty stack.
    public init(capacity: Int = 10) {
        precondition(capacity > 0, "capacity must be greater than zero")
        self.capacity = capacity
        self.storage = []
    }

    /// Creates a stack pre-filled with `elements` (oldest first, newest
    /// last), trimmed to `capacity` if needed. Used when restoring a
    /// previously persisted history.
    public init(capacity: Int = 10, elements: [State]) {
        precondition(capacity > 0, "capacity must be greater than zero")
        self.capacity = capacity
        self.storage = Array(elements.suffix(capacity))
    }

    public var isEmpty: Bool { storage.isEmpty }
    public var count: Int { storage.count }

    /// All entries, oldest first, newest last. Read-only; use `push`/`pop`
    /// to mutate.
    public var elements: [State] { storage }

    /// Pushes a new entry on top, dropping the oldest one if `capacity`
    /// would otherwise be exceeded.
    public mutating func push(_ state: State) {
        storage.append(state)
        if storage.count > capacity {
            storage.removeFirst(storage.count - capacity)
        }
    }

    /// Removes and returns the most recently pushed entry, or `nil` if the
    /// stack is empty.
    @discardableResult
    public mutating func pop() -> State? {
        storage.popLast()
    }

    public mutating func removeAll() {
        storage.removeAll()
    }
}
