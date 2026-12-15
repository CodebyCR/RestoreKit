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
}

@MainActor
@Suite("RestorableStateMachine capacity")
struct RestorableStateMachineCapacityTests {
    @Test("starts at the initial capacity")
    func startsAtInitial() {
        let machine = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 4, maximum: 20))
        #expect(machine.capacity == 4)
        #expect(machine.historyCapacity.maximum == 20)
    }

    @Test("the Int capacity initializer is a fixed capacity")
    func legacyInitializerIsFixed() {
        let machine = RestorableStateMachine(initial: 0, capacity: 6)
        #expect(machine.historyCapacity == .fixed(6))
        #expect(machine.setCapacity(100) == 6)
    }

    @Test("the default capacity is 10 steps in 11 slots")
    func defaultCapacityAndSlots() {
        let machine = RestorableStateMachine(initial: 0)
        #expect(machine.capacity == 10)
        #expect(machine.slotCount == 11)
    }

    @Test("shrinking reports a changed canRedo to a mirror")
    func shrinkingNotifiesMirror() {
        final class Owner {
            var value = 0
            var canRedo = false
        }
        let owner = Owner()
        let machine = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 10, maximum: 10))
        machine.mirror(into: owner, state: \.value, canRedo: \.canRedo)
        machine.apply(1)
        machine.apply(2)
        machine.undo() // undo [0], current 1, redo [2]
        #expect(owner.canRedo)

        machine.setCapacity(1) // one step left: the redo step goes, the undo step stays
        #expect(!owner.canRedo)
    }

    @Test("setCapacity never goes beyond the maximum")
    func cannotExceedMaximum() {
        let machine = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 4, maximum: 20))
        #expect(machine.setCapacity(1_000) == 20)
        #expect(machine.capacity == 20)
        for value in 1...50 {
            machine.apply(value)
        }
        #expect(machine.persistedHistory().undoStack.count == 20)
    }

    @Test("shrinking drops the furthest redo steps, then the oldest undo steps")
    func shrinkingDropsOldest() {
        let machine = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 10, maximum: 10))
        for value in 1...8 {
            machine.apply(value)
        }
        for _ in 1...3 {
            machine.undo()
        }
        // current 5; undo stack [0, 1, 2, 3, 4]; redo stack [8, 7, 6] (next redo last).
        #expect(machine.setCapacity(2) == 2)

        let history = machine.persistedHistory()
        #expect(history.current == 5)
        #expect(history.undoStack == [3, 4])
        #expect(history.redoStack.isEmpty)
        #expect(machine.redo() == nil)
        #expect(machine.undo() == 4)
    }

    @Test("a restored history is trimmed to the capacity set at runtime")
    func restoreUsesCurrentCapacity() {
        let source = RestorableStateMachine(initial: 0, capacity: 10)
        for value in 1...10 {
            source.apply(value)
        }
        let target = RestorableStateMachine(initial: 0, capacity: HistoryCapacity(initial: 10, maximum: 10))
        target.setCapacity(3)
        target.restore(from: source.persistedHistory())
        #expect(target.persistedHistory().undoStack == [7, 8, 9])
    }
}
