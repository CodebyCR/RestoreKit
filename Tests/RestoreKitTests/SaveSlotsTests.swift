import Foundation
import Observation
import Testing

@testable import RestoreKit

private struct Snapshot: Codable, Sendable, Equatable {
    var values: [Int]
}

private enum Slot: Codable, Sendable, Hashable {
    case classic(level: Int)
    case daily(dayKey: String)
}

@MainActor
@Suite("SaveSlots")
struct SaveSlotsTests {
    @Test("a slot holds the latest state only; nil empties it")
    func latestStateOnly() {
        let slots = SaveSlots<Slot, Snapshot>()
        slots[.classic(level: 1)] = Snapshot(values: [1])
        slots[.classic(level: 1)] = Snapshot(values: [2])
        slots[.classic(level: 2)] = Snapshot(values: [3])

        #expect(slots[.classic(level: 1)] == Snapshot(values: [2]))
        #expect(Set(slots.keys) == [.classic(level: 1), .classic(level: 2)])

        slots[.classic(level: 1)] = nil
        #expect(slots[.classic(level: 1)] == nil)
        #expect(slots.states.count == 1)

        slots.active = .classic(level: 2)
        slots.removeAll()
        #expect(slots.isEmpty)
        #expect(slots.active == nil)
    }

    @Test("active may name a key without a state")
    func activeWithoutState() throws {
        let slots = SaveSlots<Slot, Snapshot>(
            [.classic(level: 3): Snapshot(values: [1])],
            active: .daily(dayKey: "2026-12-23")
        )
        let data = try JSONEncoder().encode(slots.persistedSlots())
        let decoded = try JSONDecoder().decode(PersistedSaveSlots<Slot, Snapshot>.self, from: data)

        let restored = SaveSlots<Slot, Snapshot>()
        restored.restore(from: decoded)
        #expect(restored.active == .daily(dayKey: "2026-12-23"))
        #expect(restored.states == [.classic(level: 3): Snapshot(values: [1])])
        #expect(restored.droppedSlotCount == 0)
    }

    @Test("restore replaces every slot and active")
    func restoreReplaces() {
        let slots = SaveSlots<Slot, Snapshot>([.classic(level: 1): Snapshot(values: [1])], active: .classic(level: 1))
        slots.restore(from: PersistedSaveSlots(states: [.classic(level: 2): Snapshot(values: [2])]))
        #expect(slots.states == [.classic(level: 2): Snapshot(values: [2])])
        #expect(slots.active == nil)
    }

    @Test("a broken entry is dropped alone and counted; the others are restored")
    func brokenEntryIsDroppedAlone() throws {
        let json = """
            {
              "slots": [
                { "key": 1, "state": { "values": [1] } },
                { "key": 2, "state": { "values": "not an array" } },
                { "key": "not an int", "state": { "values": [3] } },
                { "key": 4, "state": { "values": [4] } }
              ],
              "active": 4
            }
            """
        let decoded = try JSONDecoder().decode(PersistedSaveSlots<Int, Snapshot>.self, from: Data(json.utf8))
        #expect(decoded.states == [1: Snapshot(values: [1]), 4: Snapshot(values: [4])])
        #expect(decoded.active == 4)
        #expect(decoded.droppedSlotCount == 2)

        let slots = SaveSlots<Int, Snapshot>()
        slots.restore(from: decoded)
        #expect(slots.droppedSlotCount == 2)
    }

    @Test("an active key that no longer decodes is dropped, the slots stay")
    func brokenActiveKeyIsDropped() throws {
        let json = #"{ "slots": [ { "key": 1, "state": { "values": [1] } } ], "active": "gone" }"#
        let decoded = try JSONDecoder().decode(PersistedSaveSlots<Int, Snapshot>.self, from: Data(json.utf8))
        #expect(decoded.active == nil)
        #expect(decoded.states == [1: Snapshot(values: [1])])
        #expect(decoded.droppedSlotCount == 1)
    }

    @Test("a file that is not this shape at all does not decode")
    func wrongShapeThrows() {
        let json = #"{ "current": { "values": [1] }, "undoStack": [], "redoStack": [] }"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(PersistedSaveSlots<Int, Snapshot>.self, from: Data(json.utf8))
        }
    }

    @Test("empty slots and no active key round-trip")
    func emptyRoundTrip() throws {
        let data = try JSONEncoder().encode(PersistedSaveSlots<Int, Snapshot>(states: [:]))
        let decoded = try JSONDecoder().decode(PersistedSaveSlots<Int, Snapshot>.self, from: data)
        #expect(decoded == PersistedSaveSlots(states: [:]))
        #expect(decoded.active == nil)
    }

    @Test("reading a slot is observed: changing any slot notifies")
    func slotsAreObservable() async {
        let slots = SaveSlots<Int, Snapshot>()
        await confirmation { changed in
            withObservationTracking {
                _ = slots[1]
            } onChange: {
                changed()
            }
            slots[2] = Snapshot(values: [2])
        }
    }
}
