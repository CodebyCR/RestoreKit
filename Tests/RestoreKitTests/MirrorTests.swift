import Testing

@testable import RestoreKit

private struct Counter: Codable, Sendable, Equatable {
    var value = 0
}

@MainActor
private final class Owner {
    var state = Counter()
    var canUndo = false
    var canRedo = false
}

@MainActor
private final class WriteCountingOwner {
    var state = Counter()
    var canUndo = false {
        didSet { canUndoWrites += 1 }
    }
    var canUndoWrites = 0
}

@MainActor
@Suite("RestorableStateMachine status and mirror")
struct MirrorTests {
    @Test("status returns state, canUndo and canRedo, ready to take apart")
    func statusTuple() {
        let machine = RestorableStateMachine(initial: Counter())
        machine.set(\.value, to: 1)
        machine.undo()

        let (state, canUndo, canRedo) = machine.status
        #expect(state == Counter())
        #expect(!canUndo)
        #expect(canRedo)
        #expect(machine.status.state == machine.current)
    }

    @Test("mirror writes at once and after every kind of change")
    func mirrorFollowsEveryChange() {
        let machine = RestorableStateMachine(initial: Counter(value: 7))
        let owner = Owner()
        machine.mirror(into: owner, state: \.state, canUndo: \.canUndo, canRedo: \.canRedo)
        #expect(owner.state.value == 7) // written immediately

        machine.set(\.value, to: 8)
        #expect(owner.state.value == 8 && owner.canUndo && !owner.canRedo)

        machine.undo()
        #expect(owner.state.value == 7 && !owner.canUndo && owner.canRedo)

        machine.redo()
        #expect(owner.state.value == 8 && owner.canUndo && !owner.canRedo)

        machine.set(\.value, to: 9, coalescing: true)
        machine.set(\.value, to: 10, coalescing: true) // merged step still mirrors
        #expect(owner.state.value == 10)

        machine.setCurrentWithoutHistory(Counter(value: 0))
        #expect(owner.state.value == 0)

        machine.restore(from: PersistedHistory(current: Counter(value: 3), undoStack: [], redoStack: [Counter()]))
        #expect(owner.state.value == 3 && !owner.canUndo && owner.canRedo)
    }

    @Test("mirroring only the state leaves the other properties alone")
    func stateOnlyMirror() {
        let machine = RestorableStateMachine(initial: Counter())
        let owner = Owner()
        machine.mirror(into: owner, state: \.state)
        machine.set(\.value, to: 1)

        #expect(owner.state.value == 1)
        #expect(!owner.canUndo) // not mirrored
    }

    @Test("canUndo is written only when it changes")
    func boolWrittenOnlyOnChange() {
        let machine = RestorableStateMachine(initial: Counter())
        let owner = WriteCountingOwner()
        machine.mirror(into: owner, state: \.state, canUndo: \.canUndo)
        machine.set(\.value, to: 1) // false -> true
        machine.set(\.value, to: 2) // stays true
        machine.set(\.value, to: 3)

        #expect(owner.canUndoWrites == 1)
    }

    @Test("stopMirroring() ends the updates")
    func stopMirroring() {
        let machine = RestorableStateMachine(initial: Counter())
        let owner = Owner()
        machine.mirror(into: owner, state: \.state)
        machine.stopMirroring()
        machine.set(\.value, to: 1)

        #expect(owner.state.value == 0)
    }

    @Test("the owner is held weakly")
    func ownerIsWeak() {
        let machine = RestorableStateMachine(initial: Counter())
        weak var weakOwner: Owner?
        do {
            let owner = Owner()
            weakOwner = owner
            machine.mirror(into: owner, state: \.state)
        }
        #expect(weakOwner == nil)
        machine.set(\.value, to: 1) // owner gone: no crash
    }
}
