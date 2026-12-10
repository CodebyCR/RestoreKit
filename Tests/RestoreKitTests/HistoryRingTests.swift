import Testing

@testable import RestoreKit

/// Deterministic generator, so a failing differential run can be replayed.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// The two bounded stacks `RestorableStateMachine` used before the ring, as
/// the reference the ring must match during apply/undo/redo.
private struct TwoStackReference {
    let capacity: Int
    var current: Int
    var undo: [Int] = []
    var redo: [Int] = []

    mutating func apply(_ value: Int) {
        push(current, onto: &undo)
        current = value
        redo.removeAll()
    }

    mutating func undoStep() -> Bool {
        guard let previous = undo.popLast() else { return false }
        push(current, onto: &redo)
        current = previous
        return true
    }

    mutating func redoStep() -> Bool {
        guard let next = redo.popLast() else { return false }
        push(current, onto: &undo)
        current = next
        return true
    }

    private func push(_ value: Int, onto stack: inout [Int]) {
        if stack.count >= capacity { stack.removeFirst() }
        stack.append(value)
    }
}

@MainActor
@Suite("HistoryRing")
struct HistoryRingTests {
    @Test("apply, undo and redo move through the history")
    func basicHistory() {
        var ring = HistoryRing(current: 0, capacity: 5)
        ring.apply(1)
        ring.apply(2)
        #expect(ring.current == 2)
        let undone = ring.undo()
        #expect(undone && ring.current == 1)
        ring.undo()
        #expect(ring.current == 0)
        let undoneAtStart = ring.undo()
        #expect(!undoneAtStart)
        ring.redo()
        #expect(ring.current == 1)
        #expect(ring.undoElements == [0])
        #expect(ring.redoElements == [2])
    }

    @Test("a full ring drops its oldest entry and keeps capacity + 1 entries")
    func fullRingWraps() {
        var ring = HistoryRing(current: 0, capacity: 3)
        for value in 1...10 { ring.apply(value) }

        #expect(ring.current == 10)
        #expect(ring.undoElements == [7, 8, 9])
        #expect(ring.storage.count == 4) // never grew past capacity + 1
    }

    @Test("apply after undo cuts off the redo branch, also across the wrap point")
    func applyCutsRedoAcrossWrap() {
        var ring = HistoryRing(current: 0, capacity: 3)
        for value in 1...5 { ring.apply(value) } // wrapped: 2 3 4 | 5
        ring.undo()
        ring.undo() // current 3, redo [5, 4]
        #expect(ring.redoElements == [5, 4])

        ring.apply(99)
        #expect(!ring.canRedo)
        #expect(ring.undoElements == [2, 3])
        #expect(ring.current == 99)
    }

    @Test("replacing current changes no step")
    func replaceCurrent() {
        var ring = HistoryRing(current: 0, capacity: 3)
        ring.apply(1)
        ring.current = 2
        #expect(ring.undoElements == [0])
        ring.undo()
        #expect(ring.current == 0)
    }

    @Test("restoring stacks over capacity drops redo steps furthest ahead, then oldest undo steps")
    func restoreTrims() {
        // undo oldest first; redo with next redo last: next redo is 4, then 5, 6.
        let redoTrimmed = HistoryRing(current: 3, undo: [0, 1, 2], redo: [6, 5, 4], capacity: 4)
        #expect(redoTrimmed.undoElements == [0, 1, 2])
        #expect(redoTrimmed.redoElements == [4]) // 6 and 5, furthest ahead, dropped

        let bothTrimmed = HistoryRing(current: 3, undo: [0, 1, 2], redo: [6, 5, 4], capacity: 2)
        #expect(bothTrimmed.undoElements == [1, 2]) // 0, oldest, dropped
        #expect(bothTrimmed.current == 3)
        #expect(bothTrimmed.redoElements == [])

        let roomy = HistoryRing(current: 3, undo: [0, 1, 2], redo: [6, 5, 4], capacity: 4 + 3)
        #expect(roomy.undoElements == [0, 1, 2])
        #expect(roomy.redoElements == [6, 5, 4])
    }

    @Test("setCapacity shrinks and grows a wrapped ring")
    func setCapacity() {
        var ring = HistoryRing(current: 0, capacity: 3)
        for value in 1...5 { ring.apply(value) } // 2 3 4 | 5
        ring.undo() // 2 3 | 4 | 5

        ring.setCapacity(2)
        #expect(ring.undoElements == [2, 3])
        #expect(ring.current == 4)
        #expect(ring.redoElements == [])

        ring.setCapacity(10)
        ring.apply(6)
        #expect(ring.undoElements == [2, 3, 4])
    }

    @Test("matches the former two-stack history over random apply/undo/redo runs", arguments: [1, 2, 3, 10])
    func differentialAgainstStacks(capacity: Int) {
        var rng = SplitMix64(state: UInt64(capacity))
        var reference = TwoStackReference(capacity: capacity, current: 0)
        var ring = HistoryRing(current: 0, capacity: capacity)
        var next = 1

        for step in 0..<2_000 {
            switch Int.random(in: 0..<3, using: &rng) {
            case 0:
                reference.apply(next)
                ring.apply(next)
                next += 1
            case 1:
                let referenceUndid = reference.undoStep()
                let ringUndid = ring.undo()
                #expect(referenceUndid == ringUndid, "step \(step)")
            default:
                let referenceRedid = reference.redoStep()
                let ringRedid = ring.redo()
                #expect(referenceRedid == ringRedid, "step \(step)")
            }
            #expect(ring.current == reference.current, "step \(step)")
            #expect(ring.undoElements == reference.undo, "step \(step)")
            #expect(ring.redoElements == reference.redo, "step \(step)")
            #expect(ring.storage.count <= capacity + 1)
        }
    }
}
