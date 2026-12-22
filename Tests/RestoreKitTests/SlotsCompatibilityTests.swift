import Foundation
import Testing

@testable import RestoreKit

/// `PersistedHistory` as RestoreKit 1.4 declared it, with the synthesized
/// `Codable`: writes the files that are out there, and stands in for an app
/// that still has the old version.
private struct History14: Codable, Sendable {
    var current: Int
    var undoStack: [Int]
    var redoStack: [Int]
    var savedAt: Date
}

@MainActor
@Suite("History and slots files read each other")
struct SlotsCompatibilityTests {
    private typealias HistoryStore = AtomicJSONFileStore<PersistedHistory<Int>>
    private typealias SlotsStore = AtomicJSONFileStore<PersistedSlots<Int>>

    private static func withFile(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        do {
            try await body(url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        try FileManager.default.removeItem(at: url)
    }

    private static func abSlots(loading: LoadingStrategy) -> StateSlots<Int> {
        let slots = StateSlots(initial: 0, capacity: .fixed(10), loading: loading)
        slots.active.apply(1) // A
        slots.toggle()
        slots.active.apply(20) // B, active
        slots.active.apply(21)
        return slots
    }

    @Test("a 1.4 history file opens as slot A, with undo and redo; B is free")
    func oldFileIntoSlots() async throws {
        try await Self.withFile { url in
            try await AtomicJSONFileStore<History14>(fileURL: url)
                .save(History14(current: 2, undoStack: [0, 1], redoStack: [3], savedAt: Date()))
            guard case .restore(let saved) = await SlotsStore(fileURL: url).load(using: .setAndForget) else {
                Issue.record("the history file did not load as slots")
                return
            }

            let slots = StateSlots(initial: 0, capacity: .fixed(10))
            slots.restore(from: saved)
            #expect(slots.activeIndex == 0)
            #expect(slots.active.current == 2)
            #expect(slots.active.redo() == 3)
            #expect(slots.active.undo() == 2)
            #expect(slots.active.undo() == 1)
            slots.toggle()
            #expect(slots.active.current == 0)
            #expect(!slots.active.canUndo)

            // Saved as slots from now on, with both.
            slots.active.apply(9)
            try await SlotsStore(fileURL: url).save(slots.persistedSlots())
            guard case .loaded(let again) = await SlotsStore(fileURL: url).load() else {
                Issue.record("the slots file did not load")
                return
            }
            #expect(again.activeIndex == 1)
            #expect(try again.history(at: 0).current == 1)
            #expect(try again.history(at: 1).current == 9)
        }
    }

    @Test("checkpoints of a single history come along", arguments: [LoadingStrategy.onDemand, .eager])
    func checkpointsComeAlong(loading: LoadingStrategy) throws {
        let machine = RestorableStateMachine(initial: 5, capacity: 10, loading: loading)
        try machine.makeCheckpoint(named: "Original")
        let data = try HistoryStore.defaultEncoder().encode(machine.persistedHistory())

        let slots = StateSlots(initial: 0, capacity: .fixed(10))
        slots.restore(from: try SlotsStore.defaultDecoder().decode(PersistedSlots<Int>.self, from: data))
        #expect(slots.active.checkpoints.map(\.name) == ["Original"])
    }

    @Test("a slots file opens as a single history: the active slot", arguments: [LoadingStrategy.onDemand, .eager])
    func slotsIntoHistory(loading: LoadingStrategy) throws {
        let data = try SlotsStore.defaultEncoder().encode(Self.abSlots(loading: loading).persistedSlots())

        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        machine.restore(from: try HistoryStore.defaultDecoder().decode(PersistedHistory<Int>.self, from: data))
        #expect(machine.current == 21)
        #expect(machine.undo() == 20)

        // And in an app that still has RestoreKit 1.4.
        let old = try HistoryStore.defaultDecoder().decode(History14.self, from: data)
        #expect(old.current == 21)
        #expect(old.undoStack == [0, 20])
    }

    @Test("every slot keeps its place, whichever is active", arguments: 0..<3, [LoadingStrategy.onDemand, .eager])
    func slotOrder(active: Int, loading: LoadingStrategy) throws {
        let histories = [10, 11, 12].map { PersistedHistory(current: $0, undoStack: [], redoStack: []) }
        let saved = PersistedSlots(slots: histories, activeIndex: active, loading: loading)
        let decoded = try SlotsStore.defaultDecoder().decode(
            PersistedSlots<Int>.self,
            from: SlotsStore.defaultEncoder().encode(saved)
        )
        #expect(decoded.activeIndex == active)
        #expect(try (0..<decoded.count).map { try decoded.history(at: $0).current } == [10, 11, 12])
    }

    @Test("separate history files come together as slots")
    func severalFilesIntoSlots() throws {
        let files = try [1, 2].map { value in
            let machine = RestorableStateMachine(initial: 0, capacity: 10)
            machine.apply(value)
            return try HistoryStore.defaultEncoder().encode(machine.persistedHistory())
        }
        let histories = try files.map {
            try HistoryStore.defaultDecoder().decode(PersistedHistory<Int>.self, from: $0)
        }
        let slots = StateSlots(initial: 0, capacity: .fixed(10))
        slots.restore(from: PersistedSlots(slots: histories, activeIndex: 1))
        #expect(slots.machines.map(\.current) == [1, 2])
        #expect(slots.machine(at: 0).undo() == 0)
        #expect(slots.machine(at: 1).current == 2)
    }

    @Test("an active index out of range in the file is clamped")
    func clampsIndex() throws {
        let json = #"{"current":4,"undoStack":[],"redoStack":[],"savedAt":"2026-12-01T00:00:00Z","activeIndex":7}"#
        let decoded = try SlotsStore.defaultDecoder().decode(PersistedSlots<Int>.self, from: Data(json.utf8))
        #expect(decoded.activeIndex == 0)
        #expect(try decoded.history(at: 0).current == 4)
    }
}
