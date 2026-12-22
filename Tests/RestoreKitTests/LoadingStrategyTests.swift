import Foundation
import Testing

@testable import RestoreKit

@MainActor
@Suite("LoadingStrategy")
struct LoadingStrategyTests {
    private typealias Store = AtomicJSONFileStore<PersistedHistory<Int>>

    private static func json(_ history: PersistedHistory<Int>) throws -> [String: Any] {
        let data = try Store.defaultEncoder().encode(history)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func machineWithCheckpoint(loading: LoadingStrategy) throws -> RestorableStateMachine<Int> {
        let machine = RestorableStateMachine(
            initial: 0,
            capacity: 10,
            snapshotStrategy: .manual(keep: 1),
            loading: loading
        )
        try machine.makeCheckpoint(named: "Original")
        machine.takeSnapshot()
        machine.apply(1)
        return machine
    }

    @Test("onDemand writes the kept states as one encoded part")
    func onDemandShape() throws {
        let object = try Self.json(Self.machineWithCheckpoint(loading: .onDemand).persistedHistory())
        #expect(object["keptStates"] is String) // base64
        #expect(object["checkpoints"] == nil)
        #expect(object["snapshots"] == nil)
    }

    @Test("eager writes them as plain arrays")
    func eagerShape() throws {
        let object = try Self.json(Self.machineWithCheckpoint(loading: .eager).persistedHistory())
        #expect((object["checkpoints"] as? [Any])?.count == 1)
        #expect((object["snapshots"] as? [Any])?.count == 1)
        #expect(object["keptStates"] == nil)
    }

    @Test("with nothing kept, the file has the shape of 1.4", arguments: [LoadingStrategy.onDemand, .eager])
    func emptyKeepsOldShape(loading: LoadingStrategy) throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, loading: loading)
        machine.apply(1)
        #expect(Set(try Self.json(machine.persistedHistory()).keys) == ["current", "undoStack", "redoStack", "savedAt"])
    }

    @Test("a restore leaves them encoded; a save before first use passes the same bytes on")
    func passThrough() throws {
        let saved = try CheckpointTests.roundTrip(Self.machineWithCheckpoint(loading: .onDemand).persistedHistory())
        guard case .encoded(let bytes) = saved.keptStorage else {
            Issue.record("decoded at launch")
            return
        }

        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        machine.restore(from: saved)
        guard case .encoded = machine.keptStorage else {
            Issue.record("decoded by restore")
            return
        }
        guard case .encoded(let resaved) = machine.persistedHistory().keptStorage else {
            Issue.record("decoded by the save")
            return
        }
        #expect(resaved == bytes)

        #expect(machine.checkpoints.map(\.name) == ["Original"]) // first use decodes
        guard case .decoded = machine.keptStorage else {
            Issue.record("still encoded after use")
            return
        }
    }

    nonisolated private static let switches = [(LoadingStrategy.onDemand, LoadingStrategy.eager), (.eager, .onDemand)]

    @Test("switching strategy between launches keeps everything", arguments: switches)
    func switching(written: LoadingStrategy, now: LoadingStrategy) throws {
        let saved = try CheckpointTests.roundTrip(Self.machineWithCheckpoint(loading: written).persistedHistory())

        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: .manual(keep: 1), loading: now)
        machine.restore(from: saved)
        let resaved = try CheckpointTests.roundTrip(machine.persistedHistory())

        #expect(resaved.loading == now)
        let kept = try resaved.keptStates()
        #expect(kept.checkpoints.map(\.name) == ["Original"])
        #expect(kept.snapshots.map(\.state) == [0])
    }

    @Test("kept states that do not decode start empty, with the error and the bytes kept")
    func undecodableKeptStates() throws {
        let garbage = Data(#"{"checkpoints":"not an array"}"#.utf8)
        let history = PersistedHistory(
            current: 3,
            undoStack: [1, 2],
            redoStack: [],
            savedAt: Date(),
            keptStorage: .encoded(garbage),
            loading: .onDemand
        )
        #expect(throws: DeferredDecodingError.self) { try history.keptStates() }

        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        machine.restore(from: history)
        #expect(machine.current == 3) // the timeline is not affected
        #expect(machine.checkpoints.isEmpty)
        #expect(machine.keptStatesError?.data == garbage)
        try machine.makeCheckpoint(named: "New") // the next save replaces them

        machine.restore(from: PersistedHistory(current: 0, undoStack: [], redoStack: []))
        #expect(machine.keptStatesError == nil)
    }

    @Test("an eager save of undecodable kept states writes the bytes back rather than failing")
    func eagerSaveKeepsUndecodableBytes() throws {
        let garbage = Data(#"{"checkpoints":"not an array"}"#.utf8)
        let history = PersistedHistory(
            current: 3,
            undoStack: [],
            redoStack: [],
            savedAt: Date(),
            keptStorage: .encoded(garbage),
            loading: .eager
        )
        let decoded = try CheckpointTests.roundTrip(history)
        guard case .encoded(let bytes) = decoded.keptStorage else {
            Issue.record("bytes lost")
            return
        }
        #expect(bytes == garbage)
    }
}
