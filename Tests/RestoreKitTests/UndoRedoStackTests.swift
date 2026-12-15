import Testing

@testable import RestoreKit

// Tests the deprecated type until it is removed in 2.0. Swift Testing does not
// allow a deprecated suite, so these tests warn about the deprecation.
@Suite("UndoRedoStack")
struct UndoRedoStackTests {
    @Test("respects its capacity by dropping the oldest entry")
    func dropsOldestBeyondCapacity() {
        var stack = UndoRedoStack<Int>(capacity: 10)
        for value in 0..<12 {
            stack.push(value)
        }
        #expect(stack.count == 10)
        // Values 0 and 1 should have been dropped; 2...11 remain, oldest first.
        #expect(stack.elements == Array(2...11))
    }

    @Test("pop returns entries in LIFO order")
    func popIsLastInFirstOut() {
        var stack = UndoRedoStack<String>(capacity: 10)
        stack.push("a")
        stack.push("b")
        stack.push("c")
        #expect(stack.pop() == "c")
        #expect(stack.pop() == "b")
        #expect(stack.pop() == "a")
        #expect(stack.pop() == nil)
    }

    @Test("restoring with more elements than capacity keeps the newest ones")
    func restoreTrimsToCapacity() {
        let stack = UndoRedoStack<Int>(capacity: 10, elements: Array(0..<15))
        #expect(stack.count == 10)
        #expect(stack.elements == Array(5..<15))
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
