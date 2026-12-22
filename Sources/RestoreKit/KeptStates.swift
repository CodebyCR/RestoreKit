public import Foundation

/// A state the user (or the app) marked to come back to, kept outside the
/// undo/redo timeline: it survives the history dropping old steps, and going
/// back to it is a new step, not a jump in time.
///
/// Checkpoints are never dropped to make room: when
/// `RestorableStateMachine.checkpointLimit` is reached, making another one
/// throws `CheckpointError.limitReached`.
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

/// A state recorded automatically by a `SnapshotStrategy`, or by
/// `RestorableStateMachine.takeSnapshot(at:)`. Unlike a `Checkpoint` it has
/// no name, and the oldest snapshot is dropped once the strategy's `limit` is
/// reached — nobody chose to keep it.
public struct Snapshot<State: Codable & Sendable>: Codable, Sendable, Identifiable {
    public let id: UUID
    public let takenAt: Date
    public let state: State

    @inlinable
    public init(id: UUID = UUID(), takenAt: Date = Date(), state: State) {
        self.id = id
        self.takenAt = takenAt
        self.state = state
    }
}

extension Snapshot: Equatable where State: Equatable {}

/// The states one history keeps outside its undo/redo timeline: the named
/// checkpoints and the automatic snapshots, oldest first.
public struct KeptStates<State: Codable & Sendable>: Codable, Sendable {
    public var checkpoints: [Checkpoint<State>]
    public var snapshots: [Snapshot<State>]

    @inlinable
    public init(checkpoints: [Checkpoint<State>] = [], snapshots: [Snapshot<State>] = []) {
        self.checkpoints = checkpoints
        self.snapshots = snapshots
    }

    @inlinable public var isEmpty: Bool { checkpoints.isEmpty && snapshots.isEmpty }
}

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
    case decoded(KeptStates<State>)
    case encoded(Data)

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
    static func encode(_ value: some Encodable) throws -> Data {
        try JSONEncoder().encode(value)
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: data)
    }
}
