import Testing

@testable import RestoreKit

private struct Note: Codable, Sendable, Equatable {
    var title: String
    var tags: [String]

    static let empty = Self(title: "", tags: [])
}

@MainActor
@Suite("RestorableStateMachine key-path API")
struct KeyPathAPITests {
    @Test("set(_:to:) records one step per call")
    func setRecordsOneStep() {
        let machine = RestorableStateMachine(initial: Note.empty)
        machine.set(\.title, to: "A")
        machine.set(\.title, to: "B")

        #expect(machine.current.title == "B")
        #expect(machine.undo()?.title == "A")
        #expect(machine.undo()?.title.isEmpty == true)
        #expect(!machine.canUndo)
    }

    @Test("setting an Equatable field to the value it holds records nothing")
    func setSameValueIsNoStep() {
        let machine = RestorableStateMachine(initial: Note(title: "A", tags: []))
        #expect(machine.set(\.title, to: "A") == false)
        #expect(!machine.canUndo)
    }

    @Test("update(_:) records one step, and none when nothing changed")
    func updateRecordsChangesOnly() {
        let machine = RestorableStateMachine(initial: Note.empty)
        #expect(machine.update { $0.tags.append("x") })
        #expect(machine.update { _ in } == false)

        #expect(machine.current.tags == ["x"])
        #expect(machine.undo() == .empty)
        #expect(!machine.canUndo)
    }

    @Test("update(_:) rethrows and records nothing when the closure throws")
    func updateRethrows() {
        struct Failure: Error {}
        let machine = RestorableStateMachine(initial: Note.empty)
        #expect(throws: Failure.self) {
            try machine.update { _ in throw Failure() }
        }
        #expect(!machine.canUndo)
    }

    @Test("coalesced sets of one key path are one undo step")
    func coalescedTypingIsOneStep() {
        let machine = RestorableStateMachine(initial: Note.empty)
        for prefix in ["H", "He", "Hel", "Hell", "Hello"] {
            machine.set(\.title, to: prefix, coalescing: true)
        }

        #expect(machine.current.title == "Hello")
        #expect(machine.undo()?.title.isEmpty == true)
        #expect(!machine.canUndo)
        #expect(machine.redo()?.title == "Hello")
    }

    @Test("another key path, a plain apply or an undo ends the coalescing run")
    func coalescingRunEnds() {
        let machine = RestorableStateMachine(initial: Note.empty)
        machine.set(\.title, to: "A", coalescing: true)
        machine.set(\.tags, to: ["t"], coalescing: true) // other key: new step
        machine.set(\.title, to: "AB", coalescing: true) // new run: new step

        #expect(machine.undo()?.title == "A")
        #expect(machine.undo()?.tags == [])
        #expect(machine.undo() == .empty)

        machine.redo()
        machine.set(\.title, to: "X", coalescing: true) // after redo: new step
        #expect(machine.undo()?.title == "A")
    }

    @Test("endCoalescing() starts a new step for the same key path")
    func endCoalescingSplitsRuns() {
        let machine = RestorableStateMachine(initial: Note.empty)
        machine.set(\.title, to: "Hel", coalescing: true)
        machine.set(\.title, to: "Hello", coalescing: true)
        machine.endCoalescing()
        machine.set(\.title, to: "Hello W", coalescing: true)

        #expect(machine.undo()?.title == "Hello")
        #expect(machine.undo()?.title.isEmpty == true)
    }

    @Test("restore(from:) ends the coalescing run")
    func restoreEndsCoalescing() {
        let machine = RestorableStateMachine(initial: Note.empty)
        machine.set(\.title, to: "A", coalescing: true)
        machine.restore(from: machine.persistedHistory())
        machine.set(\.title, to: "AB", coalescing: true) // after restore: new step

        #expect(machine.undo()?.title == "A")
        #expect(machine.undo() == .empty)
    }

    @Test("a coalesced change clears the redo stack like any change")
    func coalescingClearsRedo() {
        let machine = RestorableStateMachine(initial: Note.empty)
        machine.set(\.title, to: "A", coalescing: true)
        machine.set(\.title, to: "AB", coalescing: true)
        machine.undo()
        machine.set(\.title, to: "Z", coalescing: true)

        #expect(!machine.canRedo)
        #expect(machine.undo() == .empty)
    }

    @Test("dynamic member lookup reads the current state")
    func dynamicMemberReadsCurrent() {
        let machine = RestorableStateMachine(initial: Note(title: "T", tags: ["a"]))
        #expect(machine.title == "T")
        #expect(machine.tags == ["a"])
        machine.set(\.title, to: "U")
        #expect(machine.title == "U")
    }
}
