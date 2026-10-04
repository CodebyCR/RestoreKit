import Testing

@testable import RestoreKit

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
}
