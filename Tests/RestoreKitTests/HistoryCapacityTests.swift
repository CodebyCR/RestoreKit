import Testing

@testable import RestoreKit

@Suite("HistoryCapacity")
struct HistoryCapacityTests {
    @Test("fixed uses the same value as start and upper bound")
    func fixedCapacity() {
        let capacity = HistoryCapacity.fixed(7)
        #expect(capacity.initial == 7)
        #expect(capacity.maximum == 7)
    }

    @Test("clamped limits a requested capacity to 1...maximum")
    func clampsToRange() {
        let capacity = HistoryCapacity(initial: 10, maximum: 50)
        #expect(capacity.clamped(0) == 1)
        #expect(capacity.clamped(-5) == 1)
        #expect(capacity.clamped(30) == 30)
        #expect(capacity.clamped(500) == 50)
    }

    @Test("a stack can grow and keeps its entries")
    func stackGrows() {
        var stack = UndoRedoStack<Int>(capacity: 3, elements: [1, 2, 3])
        stack.setCapacity(5)
        stack.push(4)
        stack.push(5)
        #expect(stack.capacity == 5)
        #expect(stack.elements == [1, 2, 3, 4, 5])
    }

    @Test("shrinking a stack drops the oldest entries")
    func stackShrinks() {
        var stack = UndoRedoStack<Int>(capacity: 5, elements: [1, 2, 3, 4, 5])
        stack.setCapacity(2)
        #expect(stack.elements == [4, 5])
        stack.push(6)
        #expect(stack.elements == [5, 6])
    }
}

@MainActor
@Suite("RestorableStateMachine capacity")
struct RestorableStateMachineCapacityTests {
    @Test("starts at the initial capacity")
    func startsAtInitial() {
        let machine = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 4, maximum: 20))
        #expect(machine.stackCapacity == 4)
        #expect(machine.historyCapacity.maximum == 20)
    }

    @Test("the stackCapacity initializer is a fixed capacity")
    func legacyInitializerIsFixed() {
        let machine = RestorableStateMachine(initial: 0, stackCapacity: 6)
        #expect(machine.historyCapacity == .fixed(6))
        #expect(machine.setStackCapacity(100) == 6)
    }

    @Test("setStackCapacity never goes beyond the maximum")
    func cannotExceedMaximum() {
        let machine = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 4, maximum: 20))
        #expect(machine.setStackCapacity(1_000) == 20)
        #expect(machine.stackCapacity == 20)
        for value in 1...50 {
            machine.apply(value)
        }
        #expect(machine.persistedHistory().undoStack.count == 20)
    }

    @Test("shrinking drops the oldest undo steps and the furthest redo steps")
    func shrinkingDropsOldest() {
        let machine = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 10, maximum: 10))
        for value in 1...8 {
            machine.apply(value)
        }
        for _ in 1...3 {
            machine.undo()
        }
        // current 5; undo stack [0, 1, 2, 3, 4]; redo stack [8, 7, 6] (next redo last).
        #expect(machine.setStackCapacity(2) == 2)

        let history = machine.persistedHistory()
        #expect(history.current == 5)
        #expect(history.undoStack == [3, 4])
        #expect(history.redoStack == [7, 6])
        #expect(machine.redo() == 6)
        #expect(machine.undo() == 5)
    }

    @Test("a restored history is trimmed to the capacity set at runtime")
    func restoreUsesCurrentCapacity() {
        let source = RestorableStateMachine(initial: 0, stackCapacity: 10)
        for value in 1...10 {
            source.apply(value)
        }
        let target = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 10, maximum: 10))
        target.setStackCapacity(3)
        target.restore(from: source.persistedHistory())
        #expect(target.persistedHistory().undoStack == [7, 8, 9])
    }
}
