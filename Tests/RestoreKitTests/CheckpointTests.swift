import Foundation
import Testing

@testable import RestoreKit

@MainActor
@Suite("Checkpoints")
struct CheckpointTests {
    @Test("returning to a checkpoint is a new step that undo takes back")
    func returnToIsUndoable() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        let origin = machine.makeCheckpoint(named: "Original")
        machine.apply(1)
        machine.apply(2)

        #expect(machine.returnTo(origin.id))
        #expect(machine.current == 0)
        #expect(!machine.canRedo)

        machine.undo()
        #expect(machine.current == 2) // back to where the user was
        machine.undo()
        #expect(machine.current == 1) // the history before is intact
    }

    @Test("a checkpoint outlives the history dropping its oldest steps")
    func checkpointSurvivesCapacity() {
        let machine = RestorableStateMachine(initial: 0, capacity: 2)
        let origin = machine.makeCheckpoint(named: "Original")
        for value in 1...20 { machine.apply(value) }

        #expect(machine.persistedHistory().undoStack == [18, 19]) // 0 is long gone from the timeline
        #expect(machine.returnTo(origin.id))
        #expect(machine.current == 0)
    }

    @Test("checkpoints keep the state of the moment they were made")
    func checkpointIsASnapshot() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        machine.apply(5)
        let five = machine.makeCheckpoint(named: "Five")
        machine.apply(6)

        #expect(five.state == 5)
        #expect(machine.checkpoints.map(\.name) == ["Five"])
    }

    @Test("rename and remove; unknown ids change nothing")
    func renameAndRemove() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        let checkpoint = machine.makeCheckpoint(named: "A")

        #expect(machine.renameCheckpoint(checkpoint.id, to: "B"))
        #expect(machine.checkpoints.first?.name == "B")
        #expect(machine.removeCheckpoint(checkpoint.id)?.name == "B")
        #expect(machine.checkpoints.isEmpty)

        #expect(!machine.returnTo(checkpoint.id))
        #expect(machine.removeCheckpoint(checkpoint.id) == nil)
        #expect(!machine.renameCheckpoint(checkpoint.id, to: "C"))
        #expect(!machine.canUndo) // a failed returnTo records no step
    }

    @Test("checkpoints are persisted with the history and restored")
    func checkpointsArePersisted() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        let checkpoint = machine.makeCheckpoint(named: "Original", at: Date(timeIntervalSince1970: 100))
        machine.apply(1)

        let data = try AtomicJSONFileStore<PersistedHistory<Int>>.defaultEncoder().encode(machine.persistedHistory())
        let decoded = try AtomicJSONFileStore<PersistedHistory<Int>>.defaultDecoder()
            .decode(PersistedHistory<Int>.self, from: data)

        let restored = RestorableStateMachine(initial: 99, capacity: 10)
        restored.restore(from: decoded)
        #expect(restored.checkpoints == [checkpoint])
        #expect(restored.returnTo(checkpoint.id))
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
        #expect(history.checkpoints.isEmpty)
    }
}
