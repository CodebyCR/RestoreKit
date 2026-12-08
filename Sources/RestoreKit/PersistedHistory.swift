public import Foundation

/// Everything that gets written to disk for one `RestorableStateMachine`:
/// the current state plus its undo/redo stacks, so undo/redo survives an
/// app restart, not just the current arrangement.
public struct PersistedHistory<State: Codable & Sendable>: Codable, Sendable {
    /// The state as it was when this history was captured.
    public var current: State

    /// Undo stack contents, oldest first, newest (i.e. next `undo()`) last.
    public var undoStack: [State]

    /// Redo stack contents, oldest first, newest (i.e. next `redo()`) last.
    public var redoStack: [State]

    /// When this history was captured. Mainly useful for diagnostics and
    /// for cleanup policies (e.g. discarding very old, orphaned entries).
    public var savedAt: Date

    @inlinable
    public init(current: State, undoStack: [State], redoStack: [State], savedAt: Date = Date()) {
        self.current = current
        self.undoStack = undoStack
        self.redoStack = redoStack
        self.savedAt = savedAt
    }
}
