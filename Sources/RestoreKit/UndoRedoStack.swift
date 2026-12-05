import Foundation

/// A bounded LIFO stack used for undo/redo history.
///
/// Pushing beyond `capacity` silently drops the oldest entry first, so
/// memory stays bounded no matter how long a session runs or how many
/// actions the user performs.
///
/// The API is `@inlinable`, so a client module specializes it for its own
/// `State` instead of calling a generic implementation across the module
/// boundary (see README, "Performance").
public struct UndoRedoStack<State: Sendable>: Sendable {
    public let capacity: Int
    @usableFromInline internal var storage: [State]

    /// Creates an empty stack.
    @inlinable
    public init(capacity: Int = 10) {
        precondition(capacity > 0, "capacity must be greater than zero")
        self.capacity = capacity
        self.storage = []
    }

    /// Creates a stack pre-filled with `elements` (oldest first, newest
    /// last), trimmed to `capacity` if needed. Used when restoring a
    /// previously persisted history.
    ///
    /// `elements` is `consuming`: the stack takes over the caller's array
    /// instead of copying it, and trims it in place when it is uniquely
    /// referenced.
    @inlinable
    public init(capacity: Int = 10, elements: consuming [State]) {
        precondition(capacity > 0, "capacity must be greater than zero")
        self.capacity = capacity
        if elements.count > capacity {
            elements.removeFirst(elements.count - capacity)
        }
        self.storage = elements
    }

    @inlinable public var isEmpty: Bool { storage.isEmpty }
    @inlinable public var count: Int { storage.count }

    /// All entries, oldest first, newest last. Read-only; use `push`/`pop`
    /// to mutate.
    @inlinable public var elements: [State] { storage }

    /// Pushes a new entry on top, dropping the oldest one if `capacity`
    /// would otherwise be exceeded.
    ///
    /// `state` is `consuming`: a caller handing over a value it no longer
    /// needs (the last use of a local, a temporary) moves it onto the stack
    /// without a copy. The oldest entry is dropped *before* appending, so a
    /// full stack never grows past `capacity` and never reallocates.
    @inlinable
    public mutating func push(_ state: consuming State) {
        if storage.count >= capacity {
            storage.removeFirst(storage.count - capacity + 1)
        }
        storage.append(state)
    }

    /// Removes and returns the most recently pushed entry, or `nil` if the
    /// stack is empty.
    @inlinable
    @discardableResult
    public mutating func pop() -> State? {
        storage.popLast()
    }

    @inlinable
    public mutating func removeAll() {
        storage.removeAll()
    }
}
