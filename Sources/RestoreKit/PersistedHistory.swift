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

    /// Named states outside the timeline; see
    /// `RestorableStateMachine.makeCheckpoint(named:)`. Files written before
    /// checkpoints existed decode with none.
    public var checkpoints: [Checkpoint<State>]

    @inlinable
    public init(
        current: State,
        undoStack: [State],
        redoStack: [State],
        savedAt: Date = Date(),
        checkpoints: [Checkpoint<State>] = []
    ) {
        self.current = current
        self.undoStack = undoStack
        self.redoStack = redoStack
        self.savedAt = savedAt
        self.checkpoints = checkpoints
    }

    private enum CodingKeys: String, CodingKey {
        case current, undoStack, redoStack, savedAt, checkpoints
    }

    // Written out only for `checkpoints`: the on-disk format is API, and files
    // from before checkpoints must keep decoding (AGENTS.md, rule 6).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        current = try container.decode(State.self, forKey: .current)
        undoStack = try container.decode([State].self, forKey: .undoStack)
        redoStack = try container.decode([State].self, forKey: .redoStack)
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        checkpoints = try container.decodeIfPresent([Checkpoint<State>].self, forKey: .checkpoints) ?? []
    }
}

/// A state the user (or the app) marked to come back to, kept outside the
/// undo/redo timeline: it survives the history dropping old steps, and going
/// back to it is a new step, not a jump in time.
public struct Checkpoint<State: Codable & Sendable>: Codable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public let createdAt: Date
    public let state: State

    @inlinable
    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), state: State) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.state = state
    }
}

extension Checkpoint: Equatable where State: Equatable {}
