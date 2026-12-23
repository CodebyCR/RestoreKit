public import Foundation
public import Observation

/// Several versions of one state, each with its own undo/redo history —
/// an audio plugin's A/B comparison, the save games of a game, the
/// documents of a window each.
///
/// Edits and undo go to one slot's machine only; switching slots changes
/// which state is current without touching any history, and is not itself
/// an undo step. Checkpoints and snapshots belong to a slot too: each slot's
/// machine has its own.
///
/// ```swift
/// let slots = StateSlots(initial: params, capacity: HistoryCapacity(initial: 50, maximum: 200))
/// slots.active.set(\.cutoff, to: 1_200)   // edits A
/// slots.toggle()                          // now hearing B
/// slots.active.undo()                     // undoes in B only
/// slots.copyActive(to: 0)                 // B → A, undoable in A
/// ```
///
/// ## Live slots
///
/// A slot gets its `RestorableStateMachine` the first time it is used
/// (`active`, `machine(at:)`, `copyActive(to:)`), and keeps it until the
/// process ends. A slot nobody has opened holds only what was saved for it,
/// still encoded with `LoadingStrategy.onDemand`: no machine, no history
/// ring. Save games where one is played at a time cost one machine; two
/// windows showing two slots, two.
///
/// `active` is the slot in focus — the one written at the top of the file.
/// Other slots can be edited at the same time through `machine(at:)`: each
/// window keeps its own index. Two windows on the same slot share its
/// machine and see each other's edits.
///
/// `activeIndex` is observable (`@Observable`), so a view showing the A/B
/// switch redraws when it changes.
///
/// ## Memory
///
/// Every live slot is a full `RestorableStateMachine`: up to
/// `capacity + 1` states in its history, plus its checkpoints and
/// snapshots. Size `capacity` for that — a save game often needs a short
/// history, `.fixed(1)` for none to speak of.
///
/// Main actor, like `RestorableStateMachine`: this is the UI-side model. An
/// audio render thread must never read it directly; push the active state's
/// parameters to the audio side the way the plugin API wants (parameter tree,
/// atomics).
@MainActor
@Observable
public final class StateSlots<State: Codable & Sendable> {
    /// The machines of the live slots, by index; `nil` for a slot not used yet.
    @ObservationIgnored private var liveMachines: [RestorableStateMachine<State>?]
    /// What was restored for slots not used yet, by index: a history, or
    /// the bytes it was saved as. Turned into a machine by `machine(at:)`.
    @ObservationIgnored private var dormant: [Int: PersistedSlots<State>.Entry] = [:]
    /// What a slot starts from, and falls back to when its saved part does
    /// not decode.
    @ObservationIgnored private let initial: State
    /// Settings every slot's machine is made with.
    @ObservationIgnored private let capacity: HistoryCapacity
    @ObservationIgnored private let checkpointLimit: Int
    @ObservationIgnored private let snapshotStrategy: any SnapshotStrategy
    /// Set by `mirror(into:…)`: re-mirrors the newly active slot.
    @ObservationIgnored private var onActivate: ((RestorableStateMachine<State>, Int) -> Void)?

    /// The slot in focus: edited through `active`, and written at the top
    /// of the file.
    public private(set) var activeIndex: Int

    /// How `persistedSlots()` writes the slots that are not active, and so
    /// what the next launch decodes right away. Each slot's own `loading`
    /// covers its checkpoints and snapshots.
    @ObservationIgnored public var loading: LoadingStrategy

    /// Set when a slot's saved part did not decode when it was first used
    /// (or, for a live slot, when it was restored); that slot starts from
    /// `initial`, and the next save replaces it. Cleared by
    /// `restore(from:)`.
    public private(set) var slotDecodingError: DeferredDecodingError?

    /// - Parameters:
    ///   - initial: the state every slot starts from until it is used or restored.
    ///   - count: number of slots, at least 1; 2 for A/B.
    ///   - capacity: the undo history of each slot's machine.
    ///   - checkpointLimit: for every slot's machine; see `RestorableStateMachine`.
    ///   - snapshotStrategy: for every slot's machine; see `RestorableStateMachine`.
    ///   - loading: for the slots here and for every slot's machine.
    public init(
        initial: State,
        count: Int = 2,
        capacity: HistoryCapacity,
        checkpointLimit: Int = 1,
        snapshotStrategy: any SnapshotStrategy = .never,
        loading: LoadingStrategy = .onDemand
    ) {
        precondition(count > 0, "count must be greater than zero")
        precondition(checkpointLimit >= 0, "checkpointLimit must not be negative")
        liveMachines = Array(repeating: nil, count: count)
        self.initial = initial
        self.capacity = capacity
        self.checkpointLimit = checkpointLimit
        self.snapshotStrategy = snapshotStrategy
        activeIndex = 0
        self.loading = loading
    }

    /// The number of slots.
    public var count: Int { liveMachines.count }

    /// The machine of the slot in focus.
    public var active: RestorableStateMachine<State> { machine(at: activeIndex) }

    /// The machine of slot `index`, making the slot live first if it is not:
    /// a new machine, restored from what was saved for the slot, if anything.
    /// Every call for the same index returns the same machine.
    public func machine(at index: Int) -> RestorableStateMachine<State> {
        precondition(liveMachines.indices.contains(index), "slot \(index) does not exist")
        if let machine = liveMachines[index] {
            return machine
        }
        let machine = makeMachine()
        if let entry = dormant.removeValue(forKey: index) {
            restore(machine, slot: index, from: entry)
        }
        liveMachines[index] = machine
        return machine
    }

    /// Whether slot `index` has a machine yet. A slot becomes live on first
    /// use and stays live until the process ends.
    public func isLive(_ index: Int) -> Bool {
        liveMachines[index] != nil
    }

    /// Every slot's machine, in slot order. Makes every slot live; prefer
    /// `active` or `machine(at:)`.
    public var machines: [RestorableStateMachine<State>] {
        liveMachines.indices.map(machine(at:))
    }

    /// Makes slot `index` the one in focus.
    public func activate(_ index: Int) {
        let target = machine(at: index)
        guard index != activeIndex else { return }
        liveMachines[activeIndex]?.stopMirroring()
        activeIndex = index
        onActivate?(target, index)
    }

    /// Switches to the next slot, wrapping around: A ↔ B with two slots.
    public func toggle() {
        activate((activeIndex + 1) % count)
    }

    /// Applies the active slot's state to slot `index` as a new step there, so
    /// undo in that slot takes the copy back. No-op for the active slot itself.
    public func copyActive(to index: Int) {
        let target = machine(at: index)
        guard index != activeIndex else { return }
        target.apply(active.current)
    }

    /// Empties slot `index`: back to `initial`, with no history, checkpoints
    /// or snapshots — a save game thrown away, "new game". Not an undo step.
    /// A live slot keeps its machine (windows holding it see the reset); a
    /// dormant one simply forgets what was saved for it.
    public func reset(_ index: Int) {
        precondition(liveMachines.indices.contains(index), "slot \(index) does not exist")
        dormant[index] = nil
        liveMachines[index]?.restore(from: initialHistory())
    }

    /// Keeps `owner`'s properties in step with whichever slot is active — the
    /// same as `RestorableStateMachine.mirror(into:…)`, following `toggle()` and
    /// `activate(_:)`. `activeIndex` mirrors the slot number, e.g. for an A/B
    /// switch.
    public func mirror<Owner: AnyObject>(
        into owner: Owner,
        state: ReferenceWritableKeyPath<Owner, State>,
        canUndo: ReferenceWritableKeyPath<Owner, Bool>? = nil,
        canRedo: ReferenceWritableKeyPath<Owner, Bool>? = nil,
        activeIndex activeIndexPath: ReferenceWritableKeyPath<Owner, Int>? = nil
    ) {
        onActivate = { [weak owner] machine, index in
            guard let owner else { return }
            if let activeIndexPath {
                owner[keyPath: activeIndexPath] = index
            }
            machine.mirror(into: owner, state: state, canUndo: canUndo, canRedo: canRedo)
        }
        onActivate?(active, activeIndex)
    }

    /// Every slot's history plus which one is active — for a file, a
    /// plugin's saved state (`fullState`, a preset chunk), or a
    /// `RestorableController`. A slot never used is written as `initial`;
    /// with `.onDemand`, a slot still dormant from a restore is passed on as
    /// it was read, without decoding it. `.eager` makes such slots live, to
    /// write them plain.
    public func persistedSlots() -> PersistedSlots<State> {
        let entries = liveMachines.indices.map { index -> PersistedSlots<State>.Entry in
            if let machine = liveMachines[index] {
                return .decoded(machine.persistedHistory())
            }
            switch dormant[index] {
            case .decoded(let history):
                return .decoded(history)
            case .encoded(let data, let changedAt) where loading == .onDemand:
                return .encoded(data, changedAt: changedAt)
            case .encoded(_, let changedAt):
                var history = machine(at: index).persistedHistory()
                history.changedAt = changedAt
                return .decoded(history)
            case nil:
                return .decoded(initialHistory())
            }
        }
        return PersistedSlots(entries: entries, activeIndex: activeIndex, loading: loading)
    }

    /// Restores slots in order. Extra saved slots are ignored, missing ones
    /// keep their state; the active index is clamped to the slots there are.
    ///
    /// A live slot is restored into its machine right away — windows holding
    /// it keep the same object. A slot not used yet stays dormant: with
    /// `.onDemand` its saved part is decoded only when it is first used. The
    /// active slot is made live.
    ///
    /// A file saved from a single `RestorableStateMachine` decodes as one
    /// slot (see `PersistedSlots`), so it comes back as slot 0, active, with
    /// its undo/redo history; the other slots keep their state.
    public func restore(from saved: consuming PersistedSlots<State>) {
        slotDecodingError = nil
        for (index, entry) in zip(liveMachines.indices, saved.entries) {
            if let machine = liveMachines[index] {
                restore(machine, slot: index, from: entry)
            } else {
                dormant[index] = entry
            }
        }
        liveMachines[activeIndex]?.stopMirroring()
        activeIndex = min(max(saved.activeIndex, 0), count - 1)
        // Outside the optional call, which would skip making it live without a mirror.
        let target = active
        onActivate?(target, activeIndex)
    }

    /// A machine with this instance's settings, at `initial`.
    private func makeMachine() -> RestorableStateMachine<State> {
        RestorableStateMachine(
            initial: initial,
            capacity: capacity,
            checkpointLimit: checkpointLimit,
            snapshotStrategy: snapshotStrategy,
            loading: loading
        )
    }

    /// `initial` with an empty history: what a slot never used is saved as.
    private func initialHistory() -> PersistedHistory<State> {
        PersistedHistory(current: initial, undoStack: [], redoStack: [], loading: loading)
    }

    /// Restores `machine` from a saved slot, decoding it if it is still the
    /// bytes from the file. A part that does not decode is logged and kept in
    /// `slotDecodingError`, and the slot starts from `initial`.
    private func restore(
        _ machine: RestorableStateMachine<State>,
        slot index: Int,
        from entry: PersistedSlots<State>.Entry
    ) {
        switch entry {
        case .decoded(let history):
            machine.restore(from: history)
        case .encoded(let data, _):
            do {
                machine.restore(from: try DeferredCoding.decode(PersistedHistory<State>.self, from: data))
            } catch {
                RestoreKitLog.history.error(
                    "Slot \(index, privacy: .public) (\(data.count, privacy: .public) bytes) does not decode; starting it fresh: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
                )
                machine.restore(from: initialHistory())
                slotDecodingError = DeferredDecodingError(underlying: error, data: data)
            }
        }
    }
}

/// Slots are a `Restorable` themselves: hand them to a `RestorableController` as they are.
extension StateSlots: Restorable {
    /// `persistedSlots()`, for a `RestorableController`.
    public func snapshotForPersistence() -> PersistedSlots<State> {
        persistedSlots()
    }
}

/// What `StateSlots` persists: every slot's history and the active index.
///
/// ## One format with `PersistedHistory`
///
/// A slots file is a history file with more in it: the active slot's history
/// is written exactly as `PersistedHistory` writes it, the other slots beside
/// it. So the two read each other's files:
///
/// - A file with a single undo/redo history — any version of RestoreKit —
///   decodes as one slot, the active one. An app that moves from
///   `RestorableStateMachine` to `StateSlots` keeps its file and its history.
/// - A slots file decodes as a `PersistedHistory`: the active slot. This also
///   holds for RestoreKit 1.4 and earlier. Saving it as a history again
///   writes that one slot; the others are gone then.
///
/// To bring several separate files together, load each as a
/// `PersistedHistory` and pass them to `init(slots:activeIndex:loading:)`.
///
/// With `LoadingStrategy.onDemand`, every slot but the active one is written
/// as an encoded part, which decoding leaves as it is until the slot is used;
/// with `.eager`, every slot is plain JSON.
public struct PersistedSlots<State: Codable & Sendable>: Codable, Sendable {
    /// One slot: its history, or the bytes it was read as.
    @usableFromInline
    internal enum Entry: Sendable {
        /// Decoded, ready to restore.
        case decoded(PersistedHistory<State>)
        /// Still the bytes from the file; decoded when the slot is first used.
        /// `changedAt` is written beside the bytes, so a merge can compare
        /// slots without decoding them.
        case encoded(Data, changedAt: Date? = nil)

        /// When the slot last changed (`PersistedHistory.changedAt`).
        @usableFromInline var changedAt: Date? {
            switch self {
            case .decoded(let history): history.changedAt
            case .encoded(_, let changedAt): changedAt
            }
        }
    }

    /// The slot written at the top of the file, in the shape of a single history.
    /// Every slot, in slot order.
    @usableFromInline internal var entries: [Entry]
    public var activeIndex: Int
    /// How `encode(to:)` writes the inactive slots. After decoding:
    /// `.onDemand` if any slot was an encoded part, else `.eager`.
    public var loading: LoadingStrategy

    /// - Precondition: `slots` is not empty.
    public init(slots: [PersistedHistory<State>], activeIndex: Int, loading: LoadingStrategy = .onDemand) {
        precondition(!slots.isEmpty, "slots must not be empty")
        self.init(entries: slots.map(Entry.decoded), activeIndex: activeIndex, loading: loading)
    }

    /// Slots that may still be encoded, as `StateSlots.persistedSlots()` makes them.
    internal init(entries: [Entry], activeIndex: Int, loading: LoadingStrategy) {
        self.entries = entries
        self.activeIndex = activeIndex
        self.loading = loading
    }

    /// The number of slots saved.
    public var count: Int { entries.count }

    /// Slot `index`'s history, decoding it first if it was saved encoded.
    /// Throws a `DeferredDecodingError` if it does not decode.
    public func history(at index: Int) throws -> PersistedHistory<State> {
        switch entries[index] {
        case .decoded(let history):
            return history
        case .encoded(let data, let changedAt):
            do {
                var history = try DeferredCoding.decode(PersistedHistory<State>.self, from: data)
                // The date beside the bytes is the one merges and saves update.
                history.changedAt = changedAt
                return history
            } catch {
                throw DeferredDecodingError(underlying: error, data: data)
            }
        }
    }

    /// Beside the keys of `PersistedHistory`, which hold the active slot.
    private enum CodingKeys: String, CodingKey {
        /// The index of the active slot, and the slots beside it.
        case activeIndex, otherSlots
    }

    /// The keys of a slot written as an encoded part.
    private enum EncodedSlotKey: String, CodingKey {
        /// The bytes of a slot written as one encoded part.
        case encodedSlot
        /// When it last changed, beside the bytes (RestoreKit 1.7 and later).
        case changedAt
    }

    /// Decodes a slots file, or a file with a single `PersistedHistory` as
    /// one slot. An active index out of range is clamped.
    public init(from decoder: any Decoder) throws {
        let active = try PersistedHistory<State>(activeSlotFrom: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var entries: [Entry] = []
        if container.contains(.otherSlots) {
            var slots = try container.nestedUnkeyedContainer(forKey: .otherSlots)
            while !slots.isAtEnd {
                let slot = try slots.superDecoder()
                let marker = try slot.container(keyedBy: EncodedSlotKey.self)
                if let data = try marker.decodeIfPresent(Data.self, forKey: .encodedSlot) {
                    let changedAt = try ChangeTime.decode(forKey: .changedAt, in: marker)
                    entries.append(.encoded(data, changedAt: changedAt))
                } else {
                    entries.append(.decoded(try PersistedHistory(from: slot)))
                }
            }
        }
        loading = entries.contains { if case .encoded = $0 { true } else { false } } ? .onDemand : .eager
        let savedIndex = try container.decodeIfPresent(Int.self, forKey: .activeIndex) ?? 0
        activeIndex = min(max(savedIndex, 0), entries.count)
        entries.insert(.decoded(active), at: activeIndex)
        self.entries = entries
    }

    /// Writes the active slot as a plain history at the top level, the others under `otherSlots`.
    public func encode(to encoder: any Encoder) throws {
        let activeIndex = min(max(activeIndex, 0), entries.count - 1)
        // The active slot as a plain history, at the top level of the file.
        try history(at: activeIndex).encode(to: encoder)

        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(activeIndex, forKey: .activeIndex)
        guard entries.count > 1 else { return }
        var slots = container.nestedUnkeyedContainer(forKey: .otherSlots)
        for (index, entry) in entries.enumerated() where index != activeIndex {
            switch entry {
            case .encoded(let data, let changedAt):
                var marker = slots.nestedContainer(keyedBy: EncodedSlotKey.self)
                try marker.encode(data, forKey: .encodedSlot)
                try ChangeTime.encode(changedAt, forKey: .changedAt, in: &marker)
            case .decoded(var history):
                if loading == .onDemand {
                    // Inside an encoded slot the kept states are plain: the
                    // whole slot is decoded on demand already.
                    history.loading = .eager
                    var marker = slots.nestedContainer(keyedBy: EncodedSlotKey.self)
                    try marker.encode(DeferredCoding.encode(history), forKey: .encodedSlot)
                    try ChangeTime.encode(history.changedAt, forKey: .changedAt, in: &marker)
                } else {
                    try slots.encode(history)
                }
            }
        }
    }
}

extension PersistedSlots {
    /// When slot `index` last changed (`PersistedHistory.changedAt`), without
    /// decoding a slot saved as an encoded part. `nil` if it never changed
    /// through a controller, or was saved by RestoreKit 1.6 or earlier.
    public func changedAt(at index: Int) -> Date? {
        entries[index].changedAt
    }

    /// Slot by slot, the one that changed later (`changedAt(at:)`): what two
    /// processes or devices that wrote the same file have together. `self`
    /// wins a tie, and when neither slot has a date; a slot only one side has
    /// is kept. The active index and loading strategy are `self`'s.
    ///
    /// Slots are compared, not merged inside: when both sides changed the
    /// same slot, the later one wins whole.
    public func merged(with other: PersistedSlots<State>) -> PersistedSlots<State> {
        let merged = (0..<Swift.max(count, other.count)).map { index -> Entry in
            guard index < other.count else { return entries[index] }
            guard index < count else { return other.entries[index] }
            let mine = entries[index].changedAt ?? .distantPast
            let theirs = other.entries[index].changedAt ?? .distantPast
            return theirs > mine ? other.entries[index] : entries[index]
        }
        return PersistedSlots(entries: merged, activeIndex: activeIndex, loading: loading)
    }

    /// The same slots with slot `index`'s `changedAt` replaced; an encoded
    /// slot stays encoded.
    internal func settingChangedAt(_ date: Date?, at index: Int) -> PersistedSlots<State> {
        var copy = self
        switch entries[index] {
        case .decoded(var history):
            history.changedAt = date
            copy.entries[index] = .decoded(history)
        case .encoded(let data, _):
            copy.entries[index] = .encoded(data, changedAt: date)
        }
        return copy
    }
}
