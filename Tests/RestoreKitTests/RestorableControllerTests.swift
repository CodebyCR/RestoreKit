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

    @Test("an empty phasesThatTriggerRestore keeps newer in-memory state on return to .active")
    func noRestoreOnActiveWhenOptedOut() async {
        let fileURL = temporaryFileURL()
        let model = FixtureGridViewModel(initial: .fixture("a"))
        let controller = RestorableController(target: model, fileURL: fileURL, phasesThatTriggerRestore: [])

        await controller.handle(.background)
        model.stateMachine.apply(.fixture("b")) // changed after the save
        await controller.handle(.active)

        #expect(model.stateMachine.current == .fixture("b"))

        // restoreIfAvailable() still works when called explicitly (launch).
        await controller.restoreIfAvailable()
        #expect(model.stateMachine.current == .fixture("a"))
    }

    @Test("a custom strategy decides what restoreIfAvailable() does")
    func customStrategyIsUsed() async {
        let fileURL = temporaryFileURL()
        let firstModel = FixtureGridViewModel(initial: .fixture("saved"))
        await RestorableController(target: firstModel, fileURL: fileURL).save()

        let replacement = PersistedHistory(
            current: PDFPageArrangement.fixture("strategy"),
            undoStack: [],
            redoStack: []
        )
        let strategy = RestoreStrategy<PersistedHistory<PDFPageArrangement>> { result in
            guard case .loaded = result else { return .startFresh }
            return .restore(replacement)
        }
        let model = FixtureGridViewModel(initial: .empty)
        let controller = RestorableController(target: model, fileURL: fileURL, strategy: strategy)

        await controller.restoreIfAvailable()

        #expect(model.stateMachine.current == .fixture("strategy"))
    }

    @Test("waitsForRestoreBeforeSaving: no save before the launch restore overwrites the file")
    func noSaveBeforeFirstRestore() async {
        let fileURL = temporaryFileURL()
        let firstRun = FixtureGridViewModel(initial: .fixture("saved"))
        await RestorableController(target: firstRun, fileURL: fileURL).save()

        // Next launch: the app goes to the background before restoring.
        let model = FixtureGridViewModel(initial: .empty)
        let controller = RestorableController(
            target: model,
            fileURL: fileURL,
            phasesThatTriggerRestore: [],
            waitsForRestoreBeforeSaving: true
        )
        await controller.handle(.background)
        #expect(!controller.hasRestored)

        await controller.restoreIfAvailable()
        #expect(controller.hasRestored)
        #expect(model.stateMachine.current == .fixture("saved"))

        // From now on saving works as usual.
        model.stateMachine.apply(.fixture("newer"))
        await controller.handle(.background)
        let nextLaunch = FixtureGridViewModel(initial: .empty)
        await RestorableController(target: nextLaunch, fileURL: fileURL).restoreIfAvailable()
        #expect(nextLaunch.stateMachine.current == .fixture("newer"))
    }

    @Test("without waitsForRestoreBeforeSaving a controller that never restores still saves")
    func savesWithoutRestoreByDefault() async {
        let fileURL = temporaryFileURL()
        let model = FixtureGridViewModel(initial: .fixture("only-saved"))
        let controller = RestorableController(target: model, fileURL: fileURL)
        await controller.save()
        #expect(!controller.hasRestored)

        let reader = FixtureGridViewModel(initial: .empty)
        await RestorableController(target: reader, fileURL: fileURL).restoreIfAvailable()
        #expect(reader.stateMachine.current == .fixture("only-saved"))
    }

    @Test("an undecodable file starts fresh but keeps its decoding error in lastError")
    func undecodableFileReportsItsError() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not json".utf8).write(to: fileURL)

        let model = FixtureGridViewModel(initial: .fixture("fresh"))
        let controller = RestorableController(target: model, fileURL: fileURL)
        await controller.restoreIfAvailable()

        #expect(controller.hasRestored)
        #expect(controller.lastError is DecodingError)
        #expect(!controller.isSavingSuspended)
        #expect(model.stateMachine.current == .fixture("fresh"))

        // Not suspended: the next save replaces the broken file and clears the error.
        await controller.save()
        #expect(controller.lastError == nil)
        let reloaded = FixtureGridViewModel(initial: .empty)
        await RestorableController(target: reloaded, fileURL: fileURL).restoreIfAvailable()
        #expect(reloaded.stateMachine.current == .fixture("fresh"))
    }

    @Test("a first launch (no file) starts fresh without an error")
    func missingFileHasNoError() async {
        let controller = RestorableController(target: FixtureGridViewModel(), fileURL: temporaryFileURL())
        await controller.restoreIfAvailable()
        #expect(controller.hasRestored)
        #expect(controller.lastError == nil)
    }
}
