public import Foundation

/// Everything that gets written to disk for one `RestorableStateMachine`:
/// the current state plus its undo/redo stacks, so undo/redo survives an
/// app restart, not just the current arrangement — and the checkpoints and
/// snapshots kept beside them.
///
/// On disk, the kept states are either plain arrays (`checkpoints`,
/// `snapshots`; `LoadingStrategy.eager`) or one encoded part (`keptStates`;
/// `.onDemand`), which decoding leaves as it is until `keptStates()` or the
/// machine needs them. With none kept, neither is written, and the file has
/// the shape of RestoreKit 1.4.
///
/// `PersistedSlots` writes the same format with more slots beside it, so each
/// type decodes the other's files.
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

    /// When this history last changed, as far as a `RestorableController`
    /// knows: it moves forward on a save only if the content differs from
    /// what was saved or restored before. `nil` in files from RestoreKit 1.6
    /// and earlier, and for a history never saved through a controller.
    ///
    /// Merging (`merged(with:)`, and a controller saving over a file another
    /// process or device wrote) keeps the history with the later `changedAt`;
    /// `nil` counts as older than any date.
    public var changedAt: Date?

    /// How the kept states are written by `encode(to:)`. After decoding:
    /// `.onDemand` if the file held them as an encoded part, else `.eager`.
    public var loading: LoadingStrategy

    /// Checkpoints and snapshots, decoded or not yet.
    @usableFromInline internal var keptStorage: DeferredKeptStates<State>

    /// A history as `RestorableStateMachine.persistedHistory(savedAt:)` makes it; written by hand mostly in tests
    /// and migrations.
    @inlinable
    public init(
        current: State,
        undoStack: [State],
        redoStack: [State],
        savedAt: Date = Date(),
        changedAt: Date? = nil,
        kept: KeptStates<State> = KeptStates(),
        loading: LoadingStrategy = .onDemand
    ) {
        self.init(
            current: current,
            undoStack: undoStack,
            redoStack: redoStack,
            savedAt: savedAt,
            changedAt: changedAt,
            keptStorage: .decoded(kept),
            loading: loading
        )
    }

    /// Memberwise, with kept states that may still be encoded.
    @inlinable
    internal init(
        current: State,
        undoStack: [State],
        redoStack: [State],
        savedAt: Date,
        changedAt: Date? = nil,
        keptStorage: DeferredKeptStates<State>,
        loading: LoadingStrategy
    ) {
        self.current = current
        self.undoStack = undoStack
        self.redoStack = redoStack
        self.savedAt = savedAt
        self.changedAt = changedAt
        self.keptStorage = keptStorage
        self.loading = loading
    }

    /// The checkpoints and snapshots, decoding them first if the file held
    /// them as an encoded part. Throws a `DeferredDecodingError` if they do
    /// not decode.
    public func keptStates() throws -> KeptStates<State> {
        switch keptStorage {
        case .decoded(let kept):
            return kept
        case .encoded(let data):
            do {
                return try DeferredCoding.decode(KeptStates<State>.self, from: data)
            } catch {
                throw DeferredDecodingError(underlying: error, data: data)
            }
        }
    }

    /// The keys of a history in the file; a `PersistedSlots` file holds the active slot under the same keys.
    private enum CodingKeys: String, CodingKey {
        case current, undoStack, redoStack, savedAt, changedAt, checkpoints, snapshots, keptStates
    }

    /// The key `PersistedSlots` writes the slots beside the active one under.
    private enum SlotsKey: String, CodingKey {
        case otherSlots
    }

    /// Decodes a history file, or the active slot of a `PersistedSlots` file.
    public init(from decoder: any Decoder) throws {
        try self.init(activeSlotFrom: decoder)
        if try decoder.container(keyedBy: SlotsKey.self).contains(.otherSlots) {
            RestoreKitLog.history.notice(
                "Read a slots file as one history: only the active slot; the next save drops the others"
            )
        }
    }

    // Written out for the kept states: the on-disk format is API, and files
    // from before them must keep decoding (AGENTS.md, rule 6).
    /// Decodes the keys of a history: a history file, or the active slot at the top of a slots file.
    internal init(activeSlotFrom decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        current = try container.decode(State.self, forKey: .current)
        undoStack = try container.decode([State].self, forKey: .undoStack)
        redoStack = try container.decode([State].self, forKey: .redoStack)
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        changedAt = try ChangeTime.decode(forKey: .changedAt, in: container)
        if let data = try container.decodeIfPresent(Data.self, forKey: .keptStates) {
            keptStorage = .encoded(data)
            loading = .onDemand
        } else {
            keptStorage = .decoded(
                KeptStates(
                    checkpoints: try container.decodeIfPresent([Checkpoint<State>].self, forKey: .checkpoints) ?? [],
                    snapshots: try container.decodeIfPresent([Snapshot<State>].self, forKey: .snapshots) ?? []
                )
            )
            loading = .eager
        }
    }

    /// Writes the history, with its kept states plain (`.eager`) or as one encoded part (`.onDemand`).
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(current, forKey: .current)
        try container.encode(undoStack, forKey: .undoStack)
        try container.encode(redoStack, forKey: .redoStack)
        try container.encode(savedAt, forKey: .savedAt)
        try ChangeTime.encode(changedAt, forKey: .changedAt, in: &container)
        switch (keptStorage, loading.kind) {
        case (.encoded(let data), .onDemand):
            // Never decoded since the launch: the same bytes go back.
            try container.encode(data, forKey: .keptStates)
        case (.encoded(let data), .eager):
            let kept: KeptStates<State>
            do {
                kept = try DeferredCoding.decode(KeptStates<State>.self, from: data)
            } catch {
                // They do not decode, so they cannot be written plain; keeping
                // the bytes beats failing the whole save over them.
                RestoreKitLog.history.error(
                    "Kept states do not decode; writing them back encoded: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
                )
                try container.encode(data, forKey: .keptStates)
                return
            }
            try Self.encodePlain(kept, into: &container)
        case (.decoded(let kept), .eager):
            try Self.encodePlain(kept, into: &container)
        case (.decoded(let kept), .onDemand):
            if !kept.isEmpty {
                try container.encode(DeferredCoding.encode(kept), forKey: .keptStates)
            }
        }
    }

    /// Writes checkpoints and snapshots as plain JSON, leaving out empty lists.
    private static func encodePlain(
        _ kept: KeptStates<State>,
        into container: inout KeyedEncodingContainer<CodingKeys>
    ) throws {
        if !kept.checkpoints.isEmpty {
            try container.encode(kept.checkpoints, forKey: .checkpoints)
        }
        if !kept.snapshots.isEmpty {
            try container.encode(kept.snapshots, forKey: .snapshots)
        }
    }
}

extension PersistedHistory {
    /// The later of the two by `changedAt` — `self` on a tie, or when
    /// neither has one. A history without `changedAt` is older than any with.
    public func merged(with other: PersistedHistory<State>) -> PersistedHistory<State> {
        (other.changedAt ?? .distantPast) > (changedAt ?? .distantPast) ? other : self
    }
}
