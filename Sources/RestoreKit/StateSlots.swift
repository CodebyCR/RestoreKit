public import Foundation
public import Observation

/// Parallel versions of one state, each with its own undo/redo history, one of
/// them active — an audio plugin's A/B comparison, a synth's scene slots.
///
/// Edits and undo go to the active slot only (`active`); switching slots
/// changes which state is current without touching any history, and is not
/// itself an undo step. Checkpoints and snapshots belong to a slot too: each
/// slot's machine has its own.
///
/// ```swift
/// let slots = StateSlots(initial: params, capacity: HistoryCapacity(initial: 50, maximum: 200))
/// slots.active.set(\.cutoff, to: 1_200)   // edits A
/// slots.toggle()                          // now hearing B
/// slots.active.undo()                     // undoes in B only
/// slots.copyActive(to: 0)                 // B → A, undoable in A
/// ```
///
/// `activeIndex` is observable (`@Observable`), so a view showing the A/B
/// switch redraws when it changes.
///
/// ## Memory
///
/// Every slot is a full `RestorableStateMachine`: up to
/// `count × (capacity + 1)` states in the histories, plus each slot's
/// checkpoints and snapshots. Size `capacity` for that — a slot often needs
/// a shorter history than a single document would. With
/// `LoadingStrategy.onDemand`, restored inactive slots stay encoded, and take
/// no memory, until they are first used.
///
/// Main actor, like `RestorableStateMachine`: this is the UI-side model. An
/// audio render thread must never read it directly; push the active state's
/// parameters to the audio side the way the plugin API wants (parameter tree,
/// atomics).
@MainActor
@Observable
public final class StateSlots<State: Codable & Sendable> {
    /// One state machine per slot, in slot order (0 = A, 1 = B, …).
    @ObservationIgnored private let slotMachines: [RestorableStateMachine<State>]
    /// What a slot starts from when its saved part does not decode.
    @ObservationIgnored private let initial: State
    /// Restored slots still encoded, by index; decoded by `machine(at:)`.
    @ObservationIgnored private var pendingSlots: [Int: Data] = [:]
    /// Set by `mirror(into:…)`: re-mirrors the newly active slot.
    @ObservationIgnored private var onActivate: ((RestorableStateMachine<State>, Int) -> Void)?

    /// The slot being edited and heard.
    public private(set) var activeIndex: Int

    /// How `persistedSlots()` writes the inactive slots, and so what the next
    /// launch decodes right away. Each slot's own `loading` covers its
    /// checkpoints and snapshots.
    @ObservationIgnored public var loading: LoadingStrategy

    /// Set when a slot kept encoded at launch did not decode when it was
    /// first used; that slot starts from `initial`, and the next save
    /// replaces it. Cleared by `restore(from:)`.
    public private(set) var slotDecodingError: DeferredDecodingError?

    /// - Parameters:
    ///   - count: number of slots, at least 1; 2 for A/B.
    ///   - checkpointLimit, snapshotStrategy: for every slot's machine; see
    ///     `RestorableStateMachine`.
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
        slotMachines = (0..<count).map { _ in
            RestorableStateMachine(
                initial: initial,
                capacity: capacity,
                checkpointLimit: checkpointLimit,
                snapshotStrategy: snapshotStrategy,
                loading: loading
            )
        }
        self.initial = initial
        activeIndex = 0
        self.loading = loading
    }

    /// The number of slots.
    public var count: Int { slotMachines.count }

    /// The slot being edited and heard.
    public var active: RestorableStateMachine<State> { machine(at: activeIndex) }

    /// The machine of slot `index`, decoding the slot first if it is still
    /// encoded from a restore.
    public func machine(at index: Int) -> RestorableStateMachine<State> {
        precondition(slotMachines.indices.contains(index), "slot \(index) does not exist")
        if let data = pendingSlots.removeValue(forKey: index) {
            decodeSlot(index, from: data)
        }
        return slotMachines[index]
    }

    /// Every slot's machine, in slot order. Decodes all slots still encoded
    /// from a restore; prefer `active` or `machine(at:)`.
    public var machines: [RestorableStateMachine<State>] {
        slotMachines.indices.map(machine(at:))
    }

    /// Makes slot `index` active.
    public func activate(_ index: Int) {
        let target = machine(at: index)
        guard index != activeIndex else { return }
        slotMachines[activeIndex].stopMirroring()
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

    /// Every slot's history plus which one is active — for a plugin's
    /// saved state (`fullState`, a preset chunk) or a file. With `.onDemand`,
    /// slots still encoded from a restore are passed on as they were read;
    /// `.eager` decodes them, to write them plain.
    public func persistedSlots() -> PersistedSlots<State> {
        let entries = slotMachines.indices.map { index -> PersistedSlots<State>.Entry in
            if loading == .onDemand, let data = pendingSlots[index] {
                return .encoded(data)
            }
            return .decoded(machine(at: index).persistedHistory())
        }
        return PersistedSlots(entries: entries, activeIndex: activeIndex, loading: loading)
    }

    /// Restores slots in order. Extra saved slots are ignored, missing ones
    /// keep their state; the active index is clamped to the slots there are.
    /// Slots saved encoded stay encoded until they are first used, except the
    /// active one.
    ///
    /// A file saved from a single `RestorableStateMachine` decodes as one
    /// slot (see `PersistedSlots`), so it comes back as slot 0, active, with
    /// its undo/redo history; the other slots keep their state.
    public func restore(from saved: PersistedSlots<State>) {
        slotDecodingError = nil
        pendingSlots = [:]
        for (index, entry) in zip(slotMachines.indices, saved.entries) {
            switch entry {
            case .decoded(let history):
                slotMachines[index].restore(from: history)
            case .encoded(let data):
                pendingSlots[index] = data
            }
        }
        slotMachines[activeIndex].stopMirroring()
        activeIndex = min(max(saved.activeIndex, 0), count - 1)
        // Outside the optional call, which would skip decoding without a mirror.
        let target = active
        onActivate?(target, activeIndex)
    }

    private func decodeSlot(_ index: Int, from data: Data) {
        do {
            slotMachines[index].restore(from: try DeferredCoding.decode(PersistedHistory<State>.self, from: data))
        } catch {
            RestoreKitLog.history.error(
                "Slot \(index, privacy: .public) (\(data.count, privacy: .public) bytes) does not decode; starting it fresh: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
            )
            slotMachines[index].restore(from: PersistedHistory(current: initial, undoStack: [], redoStack: []))
            slotDecodingError = DeferredDecodingError(underlying: error, data: data)
        }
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
        case decoded(PersistedHistory<State>)
        case encoded(Data)
    }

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
        case .encoded(let data):
            do {
                return try DeferredCoding.decode(PersistedHistory<State>.self, from: data)
            } catch {
                throw DeferredDecodingError(underlying: error, data: data)
            }
        }
    }

    /// Beside the keys of `PersistedHistory`, which hold the active slot.
    private enum CodingKeys: String, CodingKey {
        case activeIndex, otherSlots
    }

    /// The key that marks a slot written as an encoded part.
    private enum EncodedSlotKey: String, CodingKey {
        case encodedSlot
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
                    entries.append(.encoded(data))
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
            case .encoded(let data):
                var marker = slots.nestedContainer(keyedBy: EncodedSlotKey.self)
                try marker.encode(data, forKey: .encodedSlot)
            case .decoded(var history):
                if loading == .onDemand {
                    // Inside an encoded slot the kept states are plain: the
                    // whole slot is decoded on demand already.
                    history.loading = .eager
                    var marker = slots.nestedContainer(keyedBy: EncodedSlotKey.self)
                    try marker.encode(DeferredCoding.encode(history), forKey: .encodedSlot)
                } else {
                    try slots.encode(history)
                }
            }
        }
    }
}
