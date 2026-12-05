import Testing

@testable import RestoreKit

@MainActor
@Suite("RestorableStateMachine")
struct RestorableStateMachineTests {
    @Test("apply pushes the previous state onto undo and clears redo")
    func applyUpdatesStacksAndCurrent() {
        let machine = RestorableStateMachine(initial: PDFPageArrangement.fixture("a"))
        machine.apply(.fixture("b"))
        machine.apply(.fixture("c"))

        #expect(machine.current == .fixture("c"))
        #expect(machine.canUndo)
        #expect(!machine.canRedo)
    }

    @Test("undo then redo returns to the same state")
    func undoRedoRoundTrips() {
        let machine = RestorableStateMachine(initial: PDFPageArrangement.fixture("a"))
        machine.apply(.fixture("b"))
        machine.apply(.fixture("c"))

        #expect(machine.undo() == .fixture("b"))
        #expect(machine.undo() == .fixture("a"))
        #expect(machine.undo() == nil) // undo stack exhausted, current unchanged
        #expect(machine.current == .fixture("a"))

        #expect(machine.redo() == .fixture("b"))
        #expect(machine.redo() == .fixture("c"))
        #expect(machine.redo() == nil)
        #expect(machine.current == .fixture("c"))
    }

    @Test("a new action after undo drops the old redo branch")
    func newActionAfterUndoClearsRedo() {
        let machine = RestorableStateMachine(initial: PDFPageArrangement.fixture("a"))
        machine.apply(.fixture("b"))
        _ = machine.undo()
        #expect(machine.canRedo)

        machine.apply(.fixture("c"))
        #expect(!machine.canRedo)
        #expect(machine.current == .fixture("c"))
    }

    @Test("undo/redo stacks are capped at stackCapacity")
    func stacksAreCapped() {
        let machine = RestorableStateMachine(initial: PDFPageArrangement.empty, stackCapacity: 3)
        for i in 0..<10 {
            machine.apply(.fixture("v\(i)"))
        }
        let history = machine.persistedHistory()
        #expect(history.undoStack.count == 3)
    }

    @Test("persistedHistory and restore(from:) round-trip current state and both stacks")
    func historyRoundTrips() {
        let original = RestorableStateMachine(initial: PDFPageArrangement.fixture("a"), stackCapacity: 10)
        original.apply(.fixture("b"))
        original.apply(.fixture("c"))
        _ = original.undo() // current = b, redo stack now has c

        let history = original.persistedHistory()

        let restored = RestorableStateMachine(initial: PDFPageArrangement.empty, stackCapacity: 10)
        restored.restore(from: history)

        #expect(restored.current == .fixture("b"))
        #expect(restored.canUndo)
        #expect(restored.canRedo)
        #expect(restored.redo() == .fixture("c"))
    }

    @Test("restore(from:) consumes its argument without touching the caller's copy")
    func restoreLeavesCallersHistoryIntact() {
        let original = RestorableStateMachine(initial: PDFPageArrangement.fixture("a"), stackCapacity: 10)
        original.apply(.fixture("b"))
        original.apply(.fixture("c"))
        _ = original.undo()
        let history = original.persistedHistory()

        let restored = RestorableStateMachine(initial: PDFPageArrangement.empty, stackCapacity: 10)
        restored.restore(from: history)
        restored.apply(.fixture("d"))

        // `history` is still used here, so the call had to pass a copy: the
        // moves inside restore(from:) must not reach the caller's value.
        #expect(history.current == .fixture("b"))
        #expect(history.undoStack == [.fixture("a")])
        #expect(history.redoStack == [.fixture("c")])
        #expect(original.current == .fixture("b"))
    }

    @Test("restore(from:) trims oversized stacks to its capacity, keeping the newest")
    func restoreTrimsOversizedHistory() {
        let history = PersistedHistory(
            current: PDFPageArrangement.fixture("now"),
            undoStack: (0..<8).map { PDFPageArrangement.fixture("u\($0)") },
            redoStack: (0..<5).map { PDFPageArrangement.fixture("r\($0)") }
        )
        let machine = RestorableStateMachine(initial: PDFPageArrangement.empty, stackCapacity: 3)
        machine.restore(from: history)

        let persisted = machine.persistedHistory()
        #expect(persisted.undoStack == (5..<8).map { PDFPageArrangement.fixture("u\($0)") })
        #expect(persisted.redoStack == (2..<5).map { PDFPageArrangement.fixture("r\($0)") })
        #expect(history.undoStack.count == 8)
    }

    @Test("a long apply/undo/redo walk keeps every state, in order")
    func longWalkKeepsOrder() {
        let machine = RestorableStateMachine(initial: PDFPageArrangement.fixture("0"), stackCapacity: 5)
        for i in 1...20 {
            machine.apply(.fixture("\(i)"))
        }
        var undone: [PDFPageArrangement] = []
        while let state = machine.undo() {
            undone.append(state)
        }
        #expect(undone == (15...19).reversed().map { PDFPageArrangement.fixture("\($0)") })
        var redone: [PDFPageArrangement] = []
        while let state = machine.redo() {
            redone.append(state)
        }
        #expect(redone == (16...20).map { PDFPageArrangement.fixture("\($0)") })
        #expect(machine.current == .fixture("20"))
    }
}
