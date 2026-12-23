import Foundation
import Testing

@testable import RestoreKit

private struct Level: Codable, Sendable, Equatable {
    var score = 0
}

/// Not `Equatable`: slots are compared as JSON.
private struct Note: Codable, Sendable {
    var text = ""
}

/// Merging slot by slot: two processes or devices writing one file keep each
/// other's slots, the later change of a slot winning.
@MainActor
@Suite("Merging slots")
struct SlotMergeTests {
    private func temporaryFileURL(_ name: String = "slots.json") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
    }

    private func history(_ score: Int, changedAt: Date?) -> PersistedHistory<Level> {
        PersistedHistory(current: Level(score: score), undoStack: [], redoStack: [], changedAt: changedAt)
    }

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    /// A process: its own slots and controller on the shared file, restored at launch.
    private func launch(
        _ fileURL: URL,
        count: Int = 3
    ) async -> (StateSlots<Level>, RestorableController<StateSlots<Level>>) {
        let slots = StateSlots(initial: Level(), count: count, capacity: .fixed(5))
        let controller = RestorableController(target: slots, fileURL: fileURL, waitsForRestoreBeforeSaving: true)
        await controller.restoreIfAvailable()
        return (slots, controller)
    }

    // MARK: - merged(with:)

    @Test("per slot the later change wins; a tie or no dates keeps self; extra slots stay")
    func mergedPicksTheLaterSlot() throws {
        let mine = PersistedSlots(
            slots: [history(1, changedAt: at(10)), history(2, changedAt: at(30)), history(3, changedAt: nil)],
            activeIndex: 1
        )
        let theirs = PersistedSlots(
            slots: [
                history(10, changedAt: at(20)), history(20, changedAt: at(30)), history(30, changedAt: nil),
                history(40, changedAt: nil)
            ],
            activeIndex: 3
        )
        let merged = mine.merged(with: theirs)

        #expect(merged.count == 4)
        #expect(merged.activeIndex == 1)
        #expect(try merged.history(at: 0).current.score == 10)
        #expect(try merged.history(at: 1).current.score == 2)
        #expect(try merged.history(at: 2).current.score == 3)
        #expect(try merged.history(at: 3).current.score == 40)
        #expect(merged.changedAt(at: 0) == at(20))
    }

    @Test("a single history: the later one wins, one without a date is the older")
    func mergedHistory() {
        #expect(history(1, changedAt: at(1)).merged(with: history(2, changedAt: at(2))).current.score == 2)
        #expect(history(1, changedAt: at(2)).merged(with: history(2, changedAt: at(2))).current.score == 1)
        #expect(history(1, changedAt: nil).merged(with: history(2, changedAt: at(0))).current.score == 2)
    }

    // MARK: - File format

    @Test("changedAt keeps milliseconds, whatever the date strategy")
    func changedAtKeepsMilliseconds() throws {
        let date = Date(timeIntervalSince1970: 1_000.123)
        let data = try AtomicJSONFileStore<PersistedHistory<Level>>.defaultEncoder()
            .encode(history(1, changedAt: date))
        #expect(String(bytes: data, encoding: .utf8)?.contains(".123Z") == true)
        let decoded = try AtomicJSONFileStore<PersistedHistory<Level>>.defaultDecoder()
            .decode(PersistedHistory<Level>.self, from: data)
        #expect(decoded.changedAt == ChangeTime.rounded(date))
    }

    @Test("changedAt round-trips, beside the bytes of an encoded slot too")
    func changedAtRoundTrips() throws {
        let slots = PersistedSlots(
            slots: [history(1, changedAt: at(100)), history(2, changedAt: at(200))],
            activeIndex: 0,
            loading: .onDemand
        )
        let encoder = AtomicJSONFileStore<PersistedSlots<Level>>.defaultEncoder()
        let decoder = AtomicJSONFileStore<PersistedSlots<Level>>.defaultDecoder()
        let data = try encoder.encode(slots)
        let decoded = try decoder.decode(PersistedSlots<Level>.self, from: data)

        guard case .encoded = decoded.entries[1] else {
            Issue.record("slot 1 should stay encoded")
            return
        }
        #expect(decoded.changedAt(at: 0) == at(100))
        #expect(decoded.changedAt(at: 1) == at(200))
        #expect(try decoded.history(at: 1).changedAt == at(200))
    }

    @Test("files from 1.6 and earlier, without changedAt, still decode")
    func oldShapeDecodes() throws {
        let json = """
            {"current":{"score":1},"undoStack":[],"redoStack":[],"savedAt":"2026-01-01T00:00:00Z",
             "activeIndex":0,"otherSlots":[{"encodedSlot":"\(Data(#"{"current":{"score":2},"undoStack":[],"redoStack":[],"savedAt":788918400}"#.utf8).base64EncodedString())"}]}
            """
        let decoded = try AtomicJSONFileStore<PersistedSlots<Level>>.defaultDecoder()
            .decode(PersistedSlots<Level>.self, from: Data(json.utf8))
        #expect(decoded.changedAt(at: 0) == nil)
        #expect(decoded.changedAt(at: 1) == nil)
        #expect(try decoded.history(at: 1).current.score == 2)

        let history = try AtomicJSONFileStore<PersistedHistory<Level>>.defaultDecoder()
            .decode(PersistedHistory<Level>.self, from: Data(json.utf8))
        #expect(history.changedAt == nil)
    }

    // MARK: - Two processes, one file

    @Test("two processes playing different slots keep both")
    func twoProcessesDifferentSlots() async throws {
        let fileURL = temporaryFileURL()
        let (first, firstController) = await launch(fileURL)
        let (second, secondController) = await launch(fileURL)

        first.machine(at: 0).apply(Level(score: 5))
        await firstController.save()
        second.machine(at: 2).apply(Level(score: 7))
        await secondController.save() // used to drop slot 0 of the first process

        let (next, _) = await launch(fileURL)
        #expect(next.machine(at: 0).current.score == 5)
        #expect(next.machine(at: 2).current.score == 7)
        #expect(firstController.lastError == nil)
        #expect(secondController.lastError == nil)
    }

    @Test("an unchanged slot keeps its change time, so an older copy can't win with it")
    func unchangedSlotKeepsItsTime() async throws {
        let fileURL = temporaryFileURL()
        let (first, firstController) = await launch(fileURL)
        let (second, secondController) = await launch(fileURL)

        first.machine(at: 1).apply(Level(score: 1))
        await firstController.save()
        try await Task.sleep(for: .milliseconds(5))
        second.machine(at: 1).apply(Level(score: 2)) // the same slot, later
        await secondController.save()
        first.machine(at: 0).apply(Level(score: 9)) // slot 1 still the old one here
        await firstController.save()

        let (next, _) = await launch(fileURL)
        #expect(next.machine(at: 1).current.score == 2)
        #expect(next.machine(at: 0).current.score == 9)
    }

    @Test("a state that isn't Equatable is compared as JSON, with the same result")
    func nonEquatableStateComparesAsJSON() async throws {
        let fileURL = temporaryFileURL()
        func launch() async -> (StateSlots<Note>, RestorableController<StateSlots<Note>>) {
            let slots = StateSlots(initial: Note(), count: 2, capacity: .fixed(5))
            let controller = RestorableController(target: slots, fileURL: fileURL, waitsForRestoreBeforeSaving: true)
            await controller.restoreIfAvailable()
            return (slots, controller)
        }
        let (first, firstController) = await launch()
        let (second, secondController) = await launch()

        first.machine(at: 1).apply(Note(text: "old"))
        await firstController.save()
        try await Task.sleep(for: .milliseconds(5))
        second.machine(at: 1).apply(Note(text: "new"))
        await secondController.save()
        first.machine(at: 0).apply(Note(text: "other slot"))
        await firstController.save()

        let (next, _) = await launch()
        #expect(next.machine(at: 1).current.text == "new")
        #expect(next.machine(at: 0).current.text == "other slot")
    }

    @Test("a controller that saves without restoring still writes its state")
    func saveWithoutRestoreWins() async throws {
        let fileURL = temporaryFileURL()
        let (old, oldController) = await launch(fileURL)
        old.machine(at: 0).apply(Level(score: 1))
        await oldController.save()

        let writer = StateSlots(initial: Level(), count: 3, capacity: .fixed(5))
        writer.machine(at: 0).apply(Level(score: 2))
        await RestorableController(target: writer, fileURL: fileURL).save()

        let (next, _) = await launch(fileURL)
        #expect(next.machine(at: 0).current.score == 2)
    }

    @Test("a single history from two processes: the later change wins")
    func singleHistoryLaterWins() async throws {
        let fileURL = temporaryFileURL()
        let first = FixtureGridViewModel(initial: .fixture("a"))
        let firstController = RestorableController(target: first, fileURL: fileURL)
        await firstController.restoreIfAvailable()
        let second = FixtureGridViewModel(initial: .fixture("a"))
        let secondController = RestorableController(target: second, fileURL: fileURL)
        await secondController.restoreIfAvailable()

        try await Task.sleep(for: .milliseconds(5))
        second.stateMachine.apply(.fixture("b"))
        await secondController.save()
        await firstController.save() // unchanged here: must not undo b

        let next = FixtureGridViewModel(initial: .empty)
        await RestorableController(target: next, fileURL: fileURL).restoreIfAvailable()
        #expect(next.stateMachine.current == .fixture("b"))
    }

    @Test("a file that cannot be read when saving is not overwritten")
    func unreadableFileIsNotOverwritten() async throws {
        let fileURL = temporaryFileURL()
        let (slots, controller) = await launch(fileURL)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)

        slots.machine(at: 0).apply(Level(score: 3))
        await controller.save()

        #expect(controller.lastError != nil)
        var isDirectory: ObjCBool = false
        let stillThere = FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory)
        #expect(stillThere && isDirectory.boolValue)
    }

    // MARK: - iCloud

    @Test("with iCloud both files are written, and a launch merges them slot by slot")
    func cloudAndDeviceCopiesMerge() async throws {
        let localURL = temporaryFileURL()
        let cloudURL = temporaryFileURL("cloud.json")
        let files = PersistenceFiles<PersistedSlots<Level>>(fileURL: localURL, cloudURL: cloudURL)
        await files.adoptBaseline(
            PersistedSlots(slots: [history(0, changedAt: nil), history(0, changedAt: nil)], activeIndex: 0)
        )
        try await files.save(
            PersistedSlots(slots: [history(1, changedAt: nil), history(0, changedAt: nil)], activeIndex: 0),
            now: at(100)
        )
        #expect(FileManager.default.fileExists(atPath: localURL.path))
        #expect(FileManager.default.fileExists(atPath: cloudURL.path))

        // Another device changed slot 1 in iCloud later; this device's copy doesn't know.
        let otherDevice = AtomicJSONFileStore<PersistedSlots<Level>>(fileURL: cloudURL)
        try await otherDevice.save(
            PersistedSlots(slots: [history(1, changedAt: at(100)), history(8, changedAt: at(200))], activeIndex: 1)
        )

        let relaunched = PersistenceFiles<PersistedSlots<Level>>(fileURL: localURL, cloudURL: cloudURL)
        guard case .loaded(let merged) = await relaunched.load() else {
            Issue.record("expected the merged slots")
            return
        }
        #expect(try merged.history(at: 0).current.score == 1)
        #expect(try merged.history(at: 1).current.score == 8)
    }

    @Test("deviceOnly is the default and iCloud falls back to it without a container")
    func syncModeFallsBack() async {
        let fileURL = temporaryFileURL()
        let slots = StateSlots(initial: Level(), count: 2, capacity: .fixed(5))
        let controller = RestorableController(
            target: slots,
            fileURL: fileURL,
            sync: .iCloud(containerIdentifier: "iCloud.invalid.restorekit.tests")
        )
        await controller.restoreIfAvailable()
        slots.active.apply(Level(score: 4))
        await controller.save()

        #expect(controller.lastError == nil)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }
}
