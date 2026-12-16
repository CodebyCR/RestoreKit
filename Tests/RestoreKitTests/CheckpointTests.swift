import Foundation
import Testing

@testable import RestoreKit

@MainActor
@Suite("Checkpoints")
struct CheckpointTests {
    @Test("returning to a checkpoint is a new step that undo takes back")
    func returnToIsUndoable() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        let origin = try machine.makeCheckpoint(named: "Original")
        machine.apply(1)
        machine.apply(2)

        #expect(machine.returnTo(checkpoint: origin.id))
        #expect(machine.current == 0)
        #expect(!machine.canRedo)

        machine.undo()
        #expect(machine.current == 2) // back to where the user was
        machine.undo()
        #expect(machine.current == 1) // the history before is intact
    }

    @Test("a checkpoint outlives the history dropping its oldest steps")
    func checkpointSurvivesCapacity() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 2)
        let origin = try machine.makeCheckpoint(named: "Original")
        for value in 1...20 { machine.apply(value) }

        #expect(machine.persistedHistory().undoStack == [18, 19]) // 0 is long gone from the timeline
        #expect(machine.returnTo(checkpoint: origin.id))
        #expect(machine.current == 0)
    }

    @Test("checkpoints keep the state of the moment they were made")
    func checkpointIsASnapshot() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        machine.apply(5)
        let five = try machine.makeCheckpoint(named: "Five")
        machine.apply(6)

        #expect(five.state == 5)
        #expect(machine.checkpoints.map(\.name) == ["Five"])
    }

    @Test("rename and remove; unknown ids change nothing")
    func renameAndRemove() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        let checkpoint = try machine.makeCheckpoint(named: "A")

        #expect(machine.renameCheckpoint(checkpoint.id, to: "B"))
        #expect(machine.checkpoints.first?.name == "B")
        #expect(machine.removeCheckpoint(checkpoint.id)?.name == "B")
        #expect(machine.checkpoints.isEmpty)

        #expect(!machine.returnTo(checkpoint: checkpoint.id))
        #expect(machine.removeCheckpoint(checkpoint.id) == nil)
        #expect(!machine.renameCheckpoint(checkpoint.id, to: "C"))
        #expect(!machine.canUndo) // a failed returnTo records no step
    }

    // MARK: - Limit

    @Test("one checkpoint by default; the next is refused, none is dropped")
    func defaultLimitIsOne() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        let first = try machine.makeCheckpoint(named: "Original")
        machine.apply(1)

        #expect(throws: CheckpointError.limitReached(limit: 1)) {
            try machine.makeCheckpoint(named: "Second")
        }
        #expect(machine.checkpoints == [first])

        machine.removeCheckpoint(first.id)
        #expect(try machine.makeCheckpoint(named: "Second").state == 1)
    }

    @Test("the app sets the limit, at creation or later")
    func limitIsConfigurable() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, checkpointLimit: 3)
        for name in ["A", "B", "C"] { try machine.makeCheckpoint(named: name) }
        #expect(throws: CheckpointError.limitReached(limit: 3)) { try machine.makeCheckpoint(named: "D") }

        machine.checkpointLimit = 4
        try machine.makeCheckpoint(named: "D")
        #expect(machine.checkpoints.count == 4)
    }

    @Test("lowering the limit, or restoring more than it allows, keeps every checkpoint")
    func limitNeverDrops() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, checkpointLimit: 3)
        for name in ["A", "B", "C"] { try machine.makeCheckpoint(named: name) }
        machine.checkpointLimit = 1
        #expect(machine.checkpoints.map(\.name) == ["A", "B", "C"])

        let restored = RestorableStateMachine(initial: 0, capacity: 10) // limit 1
        restored.restore(from: machine.persistedHistory())
        #expect(restored.checkpoints.count == 3)
        #expect(throws: CheckpointError.limitReached(limit: 1)) { try restored.makeCheckpoint(named: "D") }
    }

    // MARK: - Equal states

    @Test("reusingEqual returns the checkpoint that already holds the state")
    func reusingEqual() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        let original = try machine.makeCheckpoint(named: "Original")
        machine.apply(1)
        machine.apply(0)

        // At the limit, but the state is already kept: no error, no second checkpoint.
        let again = try machine.makeCheckpoint(named: "Again", reusingEqual: true)
        #expect(again == original)
        #expect(again.name == "Original")
        #expect(machine.checkpoints.count == 1)
        #expect(machine.checkpoint(equalTo: machine.current) == original)

        machine.apply(2)
        #expect(machine.checkpoint(equalTo: machine.current) == nil)
        #expect(throws: CheckpointError.limitReached(limit: 1)) {
            try machine.makeCheckpoint(named: "Two", reusingEqual: true)
        }
    }

    @Test("without reusingEqual an equal state gets a checkpoint of its own")
    func duplicatesWithoutReusingEqual() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, checkpointLimit: 2)
        try machine.makeCheckpoint(named: "A")
        try machine.makeCheckpoint(named: "B", reusingEqual: false)
        #expect(machine.checkpoints.map(\.name) == ["A", "B"])
    }

    // MARK: - Persistence

    @Test("checkpoints are persisted with the history and restored", arguments: [LoadingStrategy.onDemand, .eager])
    func checkpointsArePersisted(loading: LoadingStrategy) throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, loading: loading)
        let checkpoint = try machine.makeCheckpoint(named: "Original", at: Date(timeIntervalSince1970: 100))
        machine.apply(1)

        let restored = RestorableStateMachine(initial: 99, capacity: 10)
        restored.restore(from: try Self.roundTrip(machine.persistedHistory()))
        #expect(restored.checkpoints == [checkpoint])
        #expect(restored.returnTo(checkpoint: checkpoint.id))
        #expect(restored.current == 0)
    }

    @Test("a file written before checkpoints existed still decodes, with none")
    func oldFormatDecodes() throws {
        // The shape of PersistedHistory up to 1.4.x, as the store writes it.
        let old = Data(#"{"current":2,"undoStack":[0,1],"redoStack":[],"savedAt":"2026-12-01T10:00:00Z"}"#.utf8)
        let history = try AtomicJSONFileStore<PersistedHistory<Int>>.defaultDecoder()
            .decode(PersistedHistory<Int>.self, from: old)

        #expect(history.current == 2)
        #expect(history.undoStack == [0, 1])
        #expect(try history.keptStates().isEmpty)

        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        machine.restore(from: history)
        #expect(machine.checkpoints.isEmpty)
        #expect(machine.keptStatesError == nil)
    }

    static func roundTrip(_ history: PersistedHistory<Int>) throws -> PersistedHistory<Int> {
        let data = try AtomicJSONFileStore<PersistedHistory<Int>>.defaultEncoder().encode(history)
        return try AtomicJSONFileStore<PersistedHistory<Int>>.defaultDecoder().decode(
            PersistedHistory<Int>.self,
            from: data
        )
    }
}
