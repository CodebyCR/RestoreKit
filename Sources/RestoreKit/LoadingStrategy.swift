/// What a launch decodes right away and what only when it is first needed.
///
/// Not to be confused with `RestoreStrategy`, which decides *whether* a
/// loaded file is restored; this decides how a file is *written*, so that the
/// next launch has less to decode.
///
/// - `onDemand` (the default): a history's checkpoints and snapshots, and
///   the inactive slots of `StateSlots`, are written as a separate encoded
///   part of the same file. A launch decodes only the current state and its
///   undo/redo steps; the rest is decoded the first time it is used —
///   `checkpoints`, `snapshots`, `makeCheckpoint`, `activate(_:)`, … A save
///   before that writes those bytes back unchanged, without decoding them.
/// - `eager`: everything is plain JSON in the file and decoded at launch, as
///   before. Easier to read in a text editor; costs launch time with many
///   checkpoints or slots.
///
/// Everything stays in the one file the store writes atomically, so the
/// parts can never be out of step with each other after a crash. The strategy
/// applies to what is *written*; reading understands both shapes, so files
/// written with either strategy (or before it existed) keep loading when the
/// app switches.
///
/// This is a closed set on purpose, unlike `SnapshotStrategy`: the on-disk
/// format is API, and every shape a strategy writes has to be readable by
/// every later version of the package.
public struct LoadingStrategy: Sendable, Hashable {
    /// The two strategies there are; a closed set, see the type's documentation.
    @usableFromInline
    internal enum Kind: Sendable, Hashable {
        /// Kept states and inactive slots as encoded parts, decoded on first use.
        case onDemand
        /// Everything as plain JSON, decoded at launch.
        case eager
    }

    /// Which strategy this is.
    @usableFromInline internal let kind: Kind

    /// The strategy `kind`; apps use `.onDemand` and `.eager`.
    @inlinable internal init(_ kind: Kind) {
        self.kind = kind
    }

    /// Decode checkpoints, snapshots and inactive slots when they are first
    /// needed. The default.
    public static let onDemand = Self(.onDemand)

    /// Decode everything at launch, from plain JSON.
    public static let eager = Self(.eager)
}
