public import Observation

/// Save games: the latest state per slot, nothing else — one game in
/// progress per difficulty, "Slot 1–3", one board per mode.
///
/// Unlike `StateSlots` there is no undo history, no checkpoint and no
/// snapshot: a slot holds one value, replaced by the next, like a current
/// value subject. No `HistoryRing` is allocated, so a slot costs exactly its
/// state. Crash safety comes from the file, not from memory: save through a
/// `SlotsRestorableController`, which writes atomically and never overwrites
/// a file it could not read.
///
/// ```swift
/// let games = SaveSlots<Level, GameSnapshot>()
/// games[.hard] = snapshot          // store or replace
/// games.active = .hard             // the game that is open
/// games[.easy] = nil               // empty the slot
/// ```
///
/// Slots are named by any `Hashable & Codable & Sendable` key. `active` may
/// name a key that holds no state, e.g. a mode whose progress lives
/// elsewhere, so a cold start knows what to reopen.
///
/// `@Observable`: a view that reads a slot (a "continue" button) redraws when
/// any slot or `active` changes.
@MainActor
@Observable
public final class SaveSlots<Key: Hashable & Codable & Sendable, State: Codable & Sendable> {
    /// Every filled slot.
    public private(set) var states: [Key: State]

    /// The slot or mode that is open, if any; may name a key without a state.
    public var active: Key?

    /// How many saved slots the last `restore(from:)` had to drop because
    /// they did not decode (an enum case the app no longer has, a changed
    /// type). Each one is logged; the others were restored.
    public private(set) var droppedSlotCount = 0

    public init(_ states: [Key: State] = [:], active: Key? = nil) {
        self.states = states
        self.active = active
    }

    /// The state in slot `key`; `nil` for an empty slot. Setting `nil`
    /// empties it.
    public subscript(key: Key) -> State? {
        get { states[key] }
        set { states[key] = newValue }
    }

    /// The keys of the filled slots, in no particular order.
    public var keys: Dictionary<Key, State>.Keys { states.keys }

    /// `true` when no slot holds a state.
    public var isEmpty: Bool { states.isEmpty }

    /// Empties every slot and clears `active`.
    public func removeAll() {
        states.removeAll()
        active = nil
    }

    /// Every slot and `active`, to write to a file.
    public func persistedSlots() -> PersistedSaveSlots<Key, State> {
        PersistedSaveSlots(states: states, active: active)
    }

    /// Replaces every slot and `active` with what was saved. Slots that did
    /// not decode are gone; `droppedSlotCount` says how many.
    ///
    /// To keep slots filled since launch instead, merge yourself:
    /// `for (key, state) in saved.states where games[key] == nil { games[key] = state }`.
    public func restore(from saved: consuming PersistedSaveSlots<Key, State>) {
        droppedSlotCount = saved.droppedSlotCount
        active = saved.active
        states = saved.states
    }
}

extension SaveSlots: SlotsRestorable {}

/// What `SaveSlots` writes: each filled slot as an entry `{key, state}`, and
/// the active key.
///
/// ```json
/// { "slots": [ { "key": 3, "state": { … } }, { "key": 1, "state": { … } } ], "active": 3 }
/// ```
///
/// Each entry decodes on its own: one that does not — a key or state the app
/// can no longer read — is dropped and logged, and the others are restored
/// (`droppedSlotCount`). The same holds for an `active` key that does not
/// decode. Only a file that is not this shape at all is `.undecodable`.
public struct PersistedSaveSlots<Key: Hashable & Codable & Sendable, State: Codable & Sendable>: Codable, Sendable {
    public var states: [Key: State]
    public var active: Key?
    /// Entries (and an `active` key) that did not decode; 0 for a value made
    /// in code. Not written.
    public private(set) var droppedSlotCount: Int

    public init(states: [Key: State], active: Key? = nil) {
        self.states = states
        self.active = active
        droppedSlotCount = 0
    }

    private enum CodingKeys: String, CodingKey {
        case slots, active
    }

    private struct Entry: Codable {
        var key: Key
        var state: State
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var states: [Key: State] = [:]
        var dropped = 0
        var slots = try container.nestedUnkeyedContainer(forKey: .slots)
        while !slots.isAtEnd {
            let index = slots.currentIndex
            // `superDecoder()` moves on even when the entry then fails, so
            // one broken entry does not stop the others.
            let slot = try slots.superDecoder()
            do {
                let entry = try Entry(from: slot)
                states[entry.key] = entry.state
            } catch {
                dropped += 1
                RestoreKitLog.history.error(
                    "Save slot \(index, privacy: .public) does not decode; dropping it: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
                )
            }
        }
        var active: Key?
        if container.contains(.active) {
            do {
                active = try container.decodeIfPresent(Key.self, forKey: .active)
            } catch {
                dropped += 1
                RestoreKitLog.history.error(
                    "Active save slot key does not decode; dropping it: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
                )
            }
        }
        self.states = states
        self.active = active
        droppedSlotCount = dropped
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        var slots = container.nestedUnkeyedContainer(forKey: .slots)
        for (key, state) in states {
            try slots.encode(Entry(key: key, state: state))
        }
        try container.encodeIfPresent(active, forKey: .active)
    }
}

extension PersistedSaveSlots: Equatable where State: Equatable {
    /// Compares slots and `active`; `droppedSlotCount` is not part of the value.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.states == rhs.states && lhs.active == rhs.active
    }
}
