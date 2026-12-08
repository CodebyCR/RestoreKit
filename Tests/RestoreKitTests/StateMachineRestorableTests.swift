import Foundation
import Testing

@testable import RestoreKit

@MainActor
private final class DefaultEditor: StateMachineRestorable {
    let stateMachine = RestorableStateMachine(
        initial: PDFPageArrangement.empty,
        capacity: HistoryCapacity(initial: 5, maximum: 10)
    )
}

@MainActor
private final class CustomEditor: StateMachineRestorable {
    let stateMachine = RestorableStateMachine(initial: 0, stackCapacity: 5)
    private(set) var restoreCount = 0

    func restore(from history: PersistedHistory<Int>) {
        restoreCount += 1
        stateMachine.restore(from: history)
    }
}

@MainActor
@Suite("StateMachineRestorable")
struct StateMachineRestorableTests {
    @Test("the default snapshot is the state machine's persisted history")
    func defaultSnapshot() {
        let editor = DefaultEditor()
        editor.stateMachine.apply(.fixture("a"))
        editor.stateMachine.apply(.fixture("b"))

        let history = editor.snapshotForPersistence()
        #expect(history.current == .fixture("b"))
        #expect(history.undoStack == [.empty, .fixture("a")])
        #expect(history.redoStack.isEmpty)
    }

    @Test("the default restore brings back current state and both stacks")
    func defaultRestore() {
        let source = DefaultEditor()
        source.stateMachine.apply(.fixture("a"))
        source.stateMachine.apply(.fixture("b"))
        source.stateMachine.undo()

        let target = DefaultEditor()
        target.restore(from: source.snapshotForPersistence())

        #expect(target.stateMachine.current == .fixture("a"))
        #expect(target.stateMachine.canUndo)
        #expect(target.stateMachine.redo() == .fixture("b"))
    }

    @Test("a type's own implementation wins over the default")
    func ownImplementationWins() {
        let editor = CustomEditor()
        editor.stateMachine.apply(1)
        editor.restore(from: editor.snapshotForPersistence())
        #expect(editor.restoreCount == 1)
    }

    @Test("the controller saves and restores through the defaults")
    func worksWithController() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitTests-\(UUID().uuidString)", isDirectory: true)
        let url = directory.appendingPathComponent("history.json")

        let source = DefaultEditor()
        source.stateMachine.apply(.fixture("saved"))
        let saving = RestorableController(target: source, fileURL: url)
        await saving.save()
        #expect(saving.lastError == nil)

        let target = DefaultEditor()
        let restoring = RestorableController(target: target, fileURL: url)
        await restoring.restoreIfAvailable()
        #expect(restoring.lastError == nil)
        #expect(target.stateMachine.current == .fixture("saved"))

        try FileManager.default.removeItem(at: directory)
    }
}
