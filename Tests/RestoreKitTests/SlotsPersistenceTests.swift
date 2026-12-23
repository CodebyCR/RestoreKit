import Foundation
import Testing

@testable import RestoreKit

private struct Board: Codable, Sendable, Equatable {
    var moves: [Int] = []
}

/// An app's own target around `StateSlots`, the shape a game takes: folds
/// the running game into its slot before saving, reopens the active slot
/// after restoring.
@MainActor
private final class GameRestoration: Restorable {
    let games = StateSlots(initial: Board(), count: 4, capacity: .fixed(1))
    var running: (slot: Int, board: Board)?
    var reopened: Int?

    func snapshotForPersistence() -> PersistedSlots<Board> {
        if let running {
            games.machine(at: running.slot).apply(running.board)
            games.activate(running.slot)
        }
        return games.persistedSlots()
    }

    func restore(from saved: consuming PersistedSlots<Board>) {
        games.restore(from: saved)
        reopened = games.activeIndex
    }
}

/// `RestorableController` with slots: the same controller, the same rules.
@MainActor
@Suite("Slots through RestorableController")
struct SlotsPersistenceTests {
    private func temporaryFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("slots.json")
    }

    @Test("background saves every slot, the next launch restores them with their histories")
    func roundTrip() async {
        let fileURL = temporaryFileURL()
        let slots = StateSlots(initial: Board(), capacity: .fixed(10))
        slots.active.apply(Board(moves: [1]))
        slots.toggle()
        slots.active.apply(Board(moves: [2]))
        await RestorableController(target: slots, fileURL: fileURL).handle(.background)

        let next = StateSlots(initial: Board(), capacity: .fixed(10))
        let controller = RestorableController(target: next, fileURL: fileURL)
        await controller.handle(.active)

        #expect(controller.lastError == nil)
        #expect(next.activeIndex == 1)
        #expect(next.active.current == Board(moves: [2]))
        #expect(next.machine(at: 0).current == Board(moves: [1]))
        #expect(next.active.undo() == Board())
    }

    @Test("a file from a single RestorableStateMachine restores as slot 0, with undo/redo")
    func singleHistoryFileBecomesSlotZero() async {
        let fileURL = temporaryFileURL()
        let model = FixtureGridViewModel(initial: .fixture("a"))
        model.stateMachine.apply(.fixture("b"))
        await RestorableController(target: model, fileURL: fileURL).save()

        let slots = StateSlots(initial: PDFPageArrangement.empty, capacity: .fixed(10))
        await RestorableController(target: slots, fileURL: fileURL).restoreIfAvailable()

        #expect(slots.activeIndex == 0)
        #expect(slots.active.current == .fixture("b"))
        #expect(slots.active.undo() == .fixture("a"))
        #expect(slots.active.redo() == .fixture("b"))
        #expect(slots.machine(at: 1).current == .empty)
    }

    @Test("a slots file restores into a single history as its active slot")
    func slotsFileIntoSingleHistory() async {
        let fileURL = temporaryFileURL()
        let slots = StateSlots(initial: PDFPageArrangement.empty, capacity: .fixed(10))
        slots.active.apply(.fixture("a"))
        slots.toggle()
        slots.active.apply(.fixture("b"))
        await RestorableController(target: slots, fileURL: fileURL).save()

        let model = FixtureGridViewModel(initial: .empty)
        await RestorableController(target: model, fileURL: fileURL).restoreIfAvailable()

        #expect(model.stateMachine.current == .fixture("b"))
        #expect(model.stateMachine.undo() == .empty)
    }

    @Test("waitsForRestoreBeforeSaving: empty slots are not written before the launch restore")
    func noSaveBeforeFirstRestore() async {
        let fileURL = temporaryFileURL()
        let first = StateSlots(initial: Board(), capacity: .fixed(1))
        first.active.apply(Board(moves: [7]))
        await RestorableController(target: first, fileURL: fileURL).save()

        let slots = StateSlots(initial: Board(), capacity: .fixed(1))
        let controller = RestorableController(
            target: slots,
            fileURL: fileURL,
            phasesThatTriggerRestore: [],
            waitsForRestoreBeforeSaving: true
        )
        await controller.handle(.background)
        #expect(!controller.hasRestored)

        await controller.restoreIfAvailable()
        #expect(controller.hasRestored)
        #expect(slots.active.current == Board(moves: [7]))
    }

    @Test("an unreadable file is never overwritten: saving stays suspended")
    func unreadableFileSuspendsSaving() async throws {
        let fileURL = temporaryFileURL()
        // A directory where the file should be: there, but not readable as a file.
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)

        let slots = StateSlots(initial: Board(), capacity: .fixed(1))
        let controller = RestorableController(target: slots, fileURL: fileURL)
        await controller.restoreIfAvailable()
        #expect(controller.isSavingSuspended)
        #expect(controller.lastError != nil)

        slots.active.apply(Board(moves: [1]))
        await controller.save()
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test("an undecodable file starts fresh, reports its error, and the next save replaces it")
    func undecodableFileStartsFresh() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not json".utf8).write(to: fileURL)

        let slots = StateSlots(initial: Board(), capacity: .fixed(1))
        slots.active.apply(Board(moves: [3]))
        let controller = RestorableController(target: slots, fileURL: fileURL)
        await controller.restoreIfAvailable()
        #expect(controller.lastError is DecodingError)
        #expect(!controller.isSavingSuspended)
        #expect(slots.active.current == Board(moves: [3]))

        await controller.save()
        #expect(controller.lastError == nil)
        let reader = StateSlots(initial: Board(), capacity: .fixed(1))
        await RestorableController(target: reader, fileURL: fileURL).restoreIfAvailable()
        #expect(reader.active.current == Board(moves: [3]))
    }

    @Test("a custom strategy decides what restoreIfAvailable() does")
    func customStrategyIsUsed() async {
        let fileURL = temporaryFileURL()
        await RestorableController(target: StateSlots(initial: Board(), capacity: .fixed(1)), fileURL: fileURL).save()

        let replacement = PersistedSlots(
            slots: [PersistedHistory(current: Board(moves: [9]), undoStack: [], redoStack: [])],
            activeIndex: 0
        )
        let strategy = RestoreStrategy<PersistedSlots<Board>> { result in
            guard case .loaded = result else { return .startFresh }
            return .restore(replacement)
        }
        let slots = StateSlots(initial: Board(), capacity: .fixed(1))
        await RestorableController(target: slots, fileURL: fileURL, strategy: strategy).restoreIfAvailable()

        #expect(slots.active.current == Board(moves: [9]))
    }

    @Test("save games: an app's target folds the running game in and reopens it")
    func saveGames() async {
        let fileURL = temporaryFileURL()
        let first = GameRestoration()
        first.games.machine(at: 0).apply(Board(moves: [1]))
        first.running = (slot: 2, board: Board(moves: [2, 3]))
        await RestorableController(target: first, fileURL: fileURL).handle(.background)

        let next = GameRestoration()
        await RestorableController(target: next, fileURL: fileURL, phasesThatTriggerRestore: [])
            .restoreIfAvailable()

        #expect(next.reopened == 2)
        #expect(next.games.active.current == Board(moves: [2, 3]))
        #expect(!next.games.isLive(0))
        #expect(next.games.machine(at: 0).current == Board(moves: [1]))
        #expect(next.games.machine(at: 1).current == Board())
    }
}
