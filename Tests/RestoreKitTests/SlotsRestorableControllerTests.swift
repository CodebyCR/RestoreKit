import Foundation
import Testing

@testable import RestoreKit

private struct Board: Codable, Sendable, Equatable {
    var moves: [Int] = []
}

private enum Level: String, Codable, Sendable, Hashable {
    case easy, hard
}

/// An app's own target around `SaveSlots`, the shape Pixel Sudoku takes:
/// folds the running game in before saving, reopens the active one after
/// restoring, keeps slots filled since launch.
@MainActor
private final class GameRestoration: SlotsRestorable {
    let games = SaveSlots<Level, Board>()
    var running: (Level, Board)?
    var reopened: Level?

    func persistedSlots() -> PersistedSaveSlots<Level, Board> {
        if let (level, board) = running {
            games[level] = board
            games.active = level
        }
        return games.persistedSlots()
    }

    func restore(from saved: consuming PersistedSaveSlots<Level, Board>) {
        for (level, board) in saved.states where games[level] == nil {
            games[level] = board
        }
        games.active = saved.active
        reopened = saved.active
    }
}

@MainActor
@Suite("SlotsRestorableController")
struct SlotsRestorableControllerTests {
    private func temporaryFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("slots.json")
    }

    // MARK: - StateSlots

    @Test("StateSlots: background saves every slot, the next launch restores them with their histories")
    func stateSlotsRoundTrip() async {
        let fileURL = temporaryFileURL()
        let slots = StateSlots(initial: Board(), capacity: .fixed(10))
        slots.active.apply(Board(moves: [1]))
        slots.toggle()
        slots.active.apply(Board(moves: [2]))
        await SlotsRestorableController(target: slots, fileURL: fileURL).handle(.background)

        let next = StateSlots(initial: Board(), capacity: .fixed(10))
        let controller = SlotsRestorableController(target: next, fileURL: fileURL)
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
        await SlotsRestorableController(target: slots, fileURL: fileURL).restoreIfAvailable()

        #expect(slots.activeIndex == 0)
        #expect(slots.active.current == .fixture("b"))
        #expect(slots.active.undo() == .fixture("a"))
        #expect(slots.active.redo() == .fixture("b"))
        #expect(slots.machine(at: 1).current == .empty)
    }

    // MARK: - The controller's rules, for slots

    @Test("waitsForRestoreBeforeSaving: empty slots are not written before the launch restore")
    func noSaveBeforeFirstRestore() async {
        let fileURL = temporaryFileURL()
        await SlotsRestorableController(target: SaveSlots([Level.hard: Board(moves: [7])]), fileURL: fileURL).save()

        let games = SaveSlots<Level, Board>()
        let controller = SlotsRestorableController(
            target: games,
            fileURL: fileURL,
            phasesThatTriggerRestore: [],
            waitsForRestoreBeforeSaving: true
        )
        await controller.handle(.background)
        #expect(!controller.hasRestored)

        await controller.restoreIfAvailable()
        #expect(controller.hasRestored)
        #expect(games[.hard] == Board(moves: [7]))
    }

    @Test("an unreadable file is never overwritten: saving stays suspended")
    func unreadableFileSuspendsSaving() async throws {
        let fileURL = temporaryFileURL()
        // A directory where the file should be: there, but not readable as a file.
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)

        let games = SaveSlots<Level, Board>()
        let controller = SlotsRestorableController(target: games, fileURL: fileURL)
        await controller.restoreIfAvailable()
        #expect(controller.isSavingSuspended)
        #expect(controller.lastError != nil)

        games[.easy] = Board(moves: [1])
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

        let games = SaveSlots([Level.easy: Board(moves: [3])])
        let controller = SlotsRestorableController(target: games, fileURL: fileURL)
        await controller.restoreIfAvailable()
        #expect(controller.lastError is DecodingError)
        #expect(!controller.isSavingSuspended)
        #expect(games[.easy] == Board(moves: [3]))

        await controller.save()
        #expect(controller.lastError == nil)
        let reader = SaveSlots<Level, Board>()
        await SlotsRestorableController(target: reader, fileURL: fileURL).restoreIfAvailable()
        #expect(reader[.easy] == Board(moves: [3]))
    }

    @Test("a first launch (no file) starts fresh without an error")
    func missingFileHasNoError() async {
        let games = SaveSlots<Level, Board>()
        let controller = SlotsRestorableController(target: games, fileURL: temporaryFileURL())
        await controller.restoreIfAvailable()
        #expect(controller.hasRestored)
        #expect(controller.lastError == nil)
        #expect(games.isEmpty)
    }

    @Test("a custom strategy decides what restoreIfAvailable() does")
    func customStrategyIsUsed() async {
        let fileURL = temporaryFileURL()
        await SlotsRestorableController(target: SaveSlots([Level.easy: Board()]), fileURL: fileURL).save()

        let strategy = RestoreStrategy<PersistedSaveSlots<Level, Board>> { result in
            guard case .loaded = result else { return .startFresh }
            return .restore(PersistedSaveSlots(states: [.hard: Board(moves: [9])]))
        }
        let games = SaveSlots<Level, Board>()
        await SlotsRestorableController(target: games, fileURL: fileURL, strategy: strategy).restoreIfAvailable()

        #expect(games.states == [.hard: Board(moves: [9])])
    }

    // MARK: - An app's own target

    @Test("an app's target folds the running game in, and merges slots filled since launch")
    func appTargetAroundSaveSlots() async {
        let fileURL = temporaryFileURL()
        let first = GameRestoration()
        first.games[.easy] = Board(moves: [1])
        first.running = (.hard, Board(moves: [2, 3]))
        await SlotsRestorableController(target: first, fileURL: fileURL).handle(.background)

        let next = GameRestoration()
        next.games[.easy] = Board(moves: [4]) // newer than the file
        await SlotsRestorableController(target: next, fileURL: fileURL, phasesThatTriggerRestore: [])
            .restoreIfAvailable()

        #expect(next.games[.easy] == Board(moves: [4]))
        #expect(next.games[.hard] == Board(moves: [2, 3]))
        #expect(next.reopened == .hard)
    }
}
