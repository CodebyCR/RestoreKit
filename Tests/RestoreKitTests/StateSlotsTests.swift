import Foundation
import Observation
import Testing

@testable import RestoreKit

private struct Params: Codable, Sendable, Equatable {
    var cutoff = 1_000
    var resonance = 0
}

@MainActor
private final class PluginView {
    var params = Params()
    var canUndo = false
    var slot = -1
}

@MainActor
@Suite("StateSlots")
struct StateSlotsTests {
    private static let capacity = HistoryCapacity.fixed(10)

    @Test("edits go to the active slot only; toggling switches the current state")
    func editsAreSlotLocal() {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        slots.active.set(\.cutoff, to: 500)
        slots.toggle()

        #expect(slots.activeIndex == 1)
        #expect(slots.active.current.cutoff == 1_000)
        slots.active.set(\.cutoff, to: 2_000)

        slots.toggle()
        #expect(slots.active.current.cutoff == 500)
    }

    @Test("each slot has its own undo history, and toggling is no undo step")
    func undoIsPerSlot() {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        slots.active.set(\.cutoff, to: 500) // A
        slots.toggle()
        slots.active.set(\.resonance, to: 3) // B

        slots.active.undo()
        #expect(slots.active.current == Params()) // B undone
        #expect(!slots.active.canUndo)

        slots.toggle()
        #expect(slots.active.current.cutoff == 500) // A untouched
        slots.active.undo()
        #expect(slots.active.current == Params())
    }

    @Test("copying the active slot over another is undoable there")
    func copyIsUndoable() {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        slots.active.set(\.cutoff, to: 500) // A
        slots.copyActive(to: 1)

        slots.toggle()
        #expect(slots.active.current.cutoff == 500)
        slots.active.undo()
        #expect(slots.active.current.cutoff == 1_000)
    }

    @Test("mirror follows the active slot through toggles and edits")
    func mirrorFollowsActiveSlot() {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        let view = PluginView()
        slots.mirror(into: view, state: \.params, canUndo: \.canUndo, activeIndex: \.slot)
        #expect(view.slot == 0)

        slots.active.set(\.cutoff, to: 500)
        #expect(view.params.cutoff == 500 && view.canUndo)

        slots.toggle()
        #expect(view.slot == 1)
        #expect(view.params.cutoff == 1_000 && !view.canUndo)

        // The inactive slot no longer writes: edit A directly while B is active.
        slots.machines[0].set(\.cutoff, to: 42)
        #expect(view.params.cutoff == 1_000)
    }

    @Test("all slots and the active index survive persistence")
    func persistsAllSlots() {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        slots.active.set(\.cutoff, to: 500)
        slots.toggle()
        slots.active.set(\.cutoff, to: 2_000)

        let restored = StateSlots(initial: Params(), capacity: Self.capacity)
        restored.restore(from: slots.persistedSlots())

        #expect(restored.activeIndex == 1)
        #expect(restored.active.current.cutoff == 2_000)
        #expect(restored.machines[0].current.cutoff == 500)
        #expect(restored.machines[0].canUndo)
    }

    // MARK: - Loading

    private static func roundTrip(_ slots: PersistedSlots<Params>) throws -> PersistedSlots<Params> {
        try JSONDecoder().decode(PersistedSlots<Params>.self, from: JSONEncoder().encode(slots))
    }

    private static func abSlots(loading: LoadingStrategy) -> StateSlots<Params> {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity, loading: loading)
        slots.active.set(\.cutoff, to: 500) // A
        slots.toggle()
        slots.active.set(\.cutoff, to: 2_000) // B, active
        return slots
    }

    @Test("onDemand: only the active slot is decoded at launch; the others on first use")
    func inactiveSlotsOnDemand() throws {
        let saved = try Self.roundTrip(Self.abSlots(loading: .onDemand).persistedSlots())
        guard case .encoded = saved.entries[0], case .decoded = saved.entries[1] else {
            Issue.record("expected A encoded and B (active) plain")
            return
        }

        let restored = StateSlots(initial: Params(), capacity: Self.capacity)
        restored.restore(from: saved)
        #expect(restored.active.current.cutoff == 2_000)

        // Saving before A is used passes its bytes on.
        let resaved = restored.persistedSlots()
        guard case .encoded(let untouched) = resaved.entries[0], case .encoded(let original) = saved.entries[0] else {
            Issue.record("A decoded without being used")
            return
        }
        #expect(untouched == original)

        restored.toggle() // first use of A
        #expect(restored.active.current.cutoff == 500)
        #expect(restored.active.canUndo)
        #expect(restored.slotDecodingError == nil)
    }

    @Test("eager: every slot is plain JSON")
    func eagerSlots() throws {
        let saved = try Self.roundTrip(Self.abSlots(loading: .eager).persistedSlots())
        #expect(saved.loading == .eager)
        for index in 0..<saved.count {
            guard case .decoded = saved.entries[index] else {
                Issue.record("slot \(index) encoded")
                return
            }
        }
        #expect(try saved.history(at: 0).current.cutoff == 500)
    }

    @Test("a slot that does not decode starts fresh, with the error kept")
    func undecodableSlot() throws {
        let garbage = Data("{}".utf8)
        let saved = PersistedSlots<Params>(
            entries: [
                .encoded(garbage), .decoded(PersistedHistory(current: Params(cutoff: 7), undoStack: [], redoStack: []))
            ],
            activeIndex: 1,
            loading: .onDemand
        )
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        slots.restore(from: saved)
        #expect(slots.active.current.cutoff == 7)

        slots.toggle()
        #expect(slots.active.current == Params())
        #expect(slots.slotDecodingError?.data == garbage)
    }

    @Test("a slot that does not decode drops the edits made before the restore")
    func undecodableSlotAfterEdits() throws {
        let slots = Self.abSlots(loading: .onDemand)
        try slots.machine(at: 0).makeCheckpoint(named: "before the restore")
        let active = PersistedHistory(current: Params(cutoff: 7), undoStack: [], redoStack: [])
        slots.restore(
            from: PersistedSlots(
                entries: [.encoded(Data("{}".utf8)), .decoded(active)],
                activeIndex: 1,
                loading: .onDemand
            )
        )

        let first = slots.machine(at: 0)
        #expect(first.current == Params())
        #expect(!first.canUndo)
        #expect(first.checkpoints.isEmpty)
        #expect(slots.slotDecodingError != nil)
    }

    @Test("restore decodes the active slot right away, also without a mirror")
    func activeSlotDecodedOnRestore() {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        slots.restore(from: PersistedSlots(entries: [.encoded(Data("{}".utf8))], activeIndex: 0, loading: .onDemand))
        #expect(slots.slotDecodingError != nil)
    }

    @Test("each slot keeps its own checkpoints and settings")
    func checkpointsPerSlot() throws {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity, checkpointLimit: 2)
        try slots.active.makeCheckpoint(named: "A original")
        slots.toggle()
        #expect(slots.active.checkpoints.isEmpty)
        #expect(slots.active.checkpointLimit == 2)
    }

    @Test("activeIndex is observable")
    func activeIndexIsObservable() async {
        let slots = StateSlots(initial: Params(), capacity: Self.capacity)
        await confirmation { changed in
            withObservationTracking {
                _ = slots.activeIndex
            } onChange: {
                changed()
            }
            slots.toggle()
        }
    }

    @Test("restoring into fewer slots clamps the active index")
    func restoreClampsIndex() {
        let four = StateSlots(initial: Params(), count: 4, capacity: Self.capacity)
        four.activate(3)
        let two = StateSlots(initial: Params(), capacity: Self.capacity)
        two.restore(from: four.persistedSlots())

        #expect(two.activeIndex == 1)
    }
}
