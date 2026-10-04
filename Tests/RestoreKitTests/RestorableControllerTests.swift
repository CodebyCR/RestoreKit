import Foundation
import Testing

@testable import RestoreKit

@MainActor
@Suite("RestorableController")
struct RestorableControllerTests {
    private func temporaryFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    @Test("background triggers a save, foreground restores it into a fresh instance")
    func saveOnBackgroundRestoreOnActive() async {
        let fileURL = temporaryFileURL()

        let firstRunModel = FixtureGridViewModel(initial: .fixture("a"))
        let firstRunController = RestorableController(target: firstRunModel, fileURL: fileURL)
        firstRunModel.stateMachine.apply(.fixture("b"))

        await firstRunController.handle(.background)
        #expect(firstRunController.lastError == nil)

        // Simulate a fresh app launch: a new view model, a new controller,
        // same file.
        let secondRunModel = FixtureGridViewModel(initial: .empty)
        let secondRunController = RestorableController(target: secondRunModel, fileURL: fileURL)

        await secondRunController.handle(.active)

        #expect(secondRunModel.stateMachine.current == .fixture("b"))
        #expect(secondRunModel.stateMachine.canUndo)
        #expect(secondRunModel.stateMachine.undo() == .fixture("a"))
    }

    @Test("a first launch with nothing saved yet leaves the initial state untouched")
    func firstLaunchWithNoSavedFile() async {
        let model = FixtureGridViewModel(initial: .fixture("initial"))
        let controller = RestorableController(target: model, fileURL: temporaryFileURL())

        await controller.restoreIfAvailable()

        #expect(model.stateMachine.current == .fixture("initial"))
        #expect(controller.lastError == nil)
    }
}
