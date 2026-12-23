public import Foundation

/// A state the user (or the app) marked to come back to, kept outside the
/// undo/redo timeline: it survives the history dropping old steps, and going
/// back to it is a new step, not a jump in time.
///
/// Checkpoints are never dropped to make room: when
/// `RestorableStateMachine.checkpointLimit` is reached, making another one
/// throws `CheckpointError.limitReached`.
public struct Checkpoint<State: Codable & Sendable>: Codable, Sendable, Identifiable {
    /// Identifies the checkpoint across launches; `returnTo(checkpoint:)` takes it.
    public let id: UUID
    /// The name the user gave it, e.g. "Original".
    public var name: String
    /// When it was made.
    public let createdAt: Date
    /// The state it holds.
    public let state: State

    /// A checkpoint holding `state`. Usually made by `RestorableStateMachine.makeCheckpoint(named:at:)`.
    @inlinable
    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), state: State) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.state = state
    }
}

/// Checkpoints compare by id, name, date and state.
extension Checkpoint: Equatable where State: Equatable {}

/// A state recorded automatically by a `SnapshotStrategy`, or by
/// `RestorableStateMachine.takeSnapshot(at:)`. Unlike a `Checkpoint` it has
/// no name, and the oldest snapshot is dropped once the strategy's `limit` is
/// reached — nobody chose to keep it.
public struct Snapshot<State: Codable & Sendable>: Codable, Sendable, Identifiable {
    /// Identifies the snapshot across launches; `returnTo(snapshot:)` takes it.
    public let id: UUID
    /// When it was taken.
    public let takenAt: Date
    /// The state it holds.
    public let state: State

    /// A snapshot holding `state`. Usually taken by a `SnapshotStrategy` or
    /// `RestorableStateMachine.takeSnapshot(at:)`.
    @inlinable
    public init(id: UUID = UUID(), takenAt: Date = Date(), state: State) {
        self.id = id
        self.takenAt = takenAt
        self.state = state
    }
}

/// Snapshots compare by id, date and state.
extension Snapshot: Equatable where State: Equatable {}

/// The states one history keeps outside its undo/redo timeline: the named
/// checkpoints and the automatic snapshots, oldest first.
public struct KeptStates<State: Codable & Sendable>: Codable, Sendable {
    /// The named checkpoints, oldest first.
    public var checkpoints: [Checkpoint<State>]
    /// The automatic snapshots, oldest first.
    public var snapshots: [Snapshot<State>]

    /// Kept states made of `checkpoints` and `snapshots`.
    @inlinable
    public init(checkpoints: [Checkpoint<State>] = [], snapshots: [Snapshot<State>] = []) {
        self.checkpoints = checkpoints
        self.snapshots = snapshots
    }

    /// `true` when there is neither a checkpoint nor a snapshot.
    @inlinable public var isEmpty: Bool { checkpoints.isEmpty && snapshots.isEmpty }
}

/// Kept states compare by their checkpoints and snapshots.
extension KeptStates: Equatable where State: Equatable {}

/// Why `RestorableStateMachine.makeCheckpoint(named:at:)` made no checkpoint.
public enum CheckpointError: Error, Sendable, Equatable {
    /// There are already `limit` checkpoints. Remove one, or raise
    /// `checkpointLimit`; checkpoints are never dropped to make room.
    case limitReached(limit: Int)
}

/// Part of a saved file that was kept encoded at launch (`LoadingStrategy.onDemand`)
/// and did not decode when it was first needed — the kept states of a
/// history, or an inactive slot of `StateSlots`.
///
/// What happens then is what `AtomicJSONFileStore` does with a whole file
/// that does not decode: the part starts empty and the next save replaces it.
/// The bytes are here so the app can migrate or report them first.
public struct DeferredDecodingError: Error {
    /// The error the decoder threw.
    public let underlying: any Error
    /// The undecoded part, JSON, exactly as it was read.
    public let data: Data
}

/// Kept states that are either decoded or still the encoded bytes read from
/// disk, so that a launch with `LoadingStrategy.onDemand` decodes them only
/// when they are first used — and a save before that writes the same bytes
/// back without decoding them at all.
@usableFromInline
internal enum DeferredKeptStates<State: Codable & Sendable>: Sendable {
    /// Decoded, ready to use.
    case decoded(KeptStates<State>)
    /// Still the bytes from the file; decoded on first use.
    case encoded(Data)

    /// No checkpoints and no snapshots.
    @usableFromInline static var empty: Self { .decoded(KeptStates()) }

    /// The number of snapshots if decoded, else 0 — without copying them.
    @inlinable var decodedSnapshotCount: Int {
        switch self {
        case .decoded(let kept): kept.snapshots.count
        case .encoded: 0
        }
    }
}

/// The JSON coder for parts that are kept encoded inside a saved file. Fixed
/// and independent of the store's coder, so a part decodes the same way it
/// was encoded wherever it ends up.
internal enum DeferredCoding {
    /// Encodes a part to keep encoded inside the file.
    static func encode(_ value: some Encodable) throws -> Data {
        try JSONEncoder().encode(value)
    }

    /// Decodes a part that was kept encoded inside the file.
    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: data)
    }
}
