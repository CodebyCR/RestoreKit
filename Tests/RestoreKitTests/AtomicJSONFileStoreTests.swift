import Foundation
import Testing

@testable import RestoreKit

@Suite("AtomicJSONFileStore")
struct AtomicJSONFileStoreTests {
    private func temporaryFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    @Test("load on a missing file reports .missing, not an error")
    func missingFileIsNotAnError() async {
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: temporaryFileURL())
        switch await store.load() {
        case .missing:
            break // expected
        case .loaded, .unreadable, .undecodable:
            Issue.record("expected .missing for a file that was never written")
        }
    }

    @Test("save then load round-trips the value")
    func saveThenLoadRoundTrips() async throws {
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: temporaryFileURL())
        let value = PDFPageArrangement.fixture("scan", pages: 4)

        try await store.save(value)

        switch await store.load() {
        case .loaded(let loaded):
            #expect(loaded == value)
        case .missing, .unreadable, .undecodable:
            Issue.record("expected .loaded after a successful save")
        }
    }

    @Test("a second save overwrites the first")
    func secondSaveOverwritesFirst() async throws {
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: temporaryFileURL())
        try await store.save(.fixture("first"))
        try await store.save(.fixture("second"))

        switch await store.load() {
        case .loaded(let loaded):
            #expect(loaded == .fixture("second"))
        case .missing, .unreadable, .undecodable:
            Issue.record("expected .loaded after two saves")
        }
    }

    @Test("a file that does not decode is reported as .undecodable, not thrown as a crash")
    func undecodableFileIsReportedNotThrown() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not valid json { ]".utf8).write(to: fileURL)

        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: fileURL)
        switch await store.load() {
        case .undecodable:
            break // expected
        case .loaded, .missing, .unreadable:
            Issue.record("expected .undecodable for unparsable content")
        }
    }

    @Test("delete removes a saved file and is a no-op when there is none")
    func deleteRemovesFile() async throws {
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: temporaryFileURL())
        try await store.save(.fixture("to-delete"))
        try await store.delete()

        switch await store.load() {
        case .missing:
            break // expected
        case .loaded, .unreadable, .undecodable:
            Issue.record("expected .missing after delete")
        }

        // Deleting again must not throw.
        try await store.delete()
    }

    @Test("saving leaves only the state file behind, however often it runs")
    func saveLeavesNoTemporaryFiles() async throws {
        let fileURL = temporaryFileURL()
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: fileURL)
        for pages in 1...3 {
            try await store.save(.fixture("scan", pages: pages))
        }

        let contents = try FileManager.default.contentsOfDirectory(atPath: fileURL.deletingLastPathComponent().path)
        #expect(contents == [fileURL.lastPathComponent])
    }

    @Test("a path that cannot be read as a file is .corrupted, not .missing")
    func unreadablePathIsCorrupted() async throws {
        // Only "no such file" may mean `.missing` (#138): `.missing` leads the app to start empty
        // and overwrite the path on the next change.
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: fileURL)

        switch await store.load() {
        case .unreadable:
            break // expected
        case .loaded, .missing, .undecodable:
            Issue.record("expected .unreadable for a directory at the state file's path")
        }
    }

    @Test("an undecodable file is set aside in one slot before a save can overwrite it")
    func undecodableFileIsSetAside() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: fileURL)

        try Data("broken 1".utf8).write(to: fileURL)
        guard case .undecodable = await store.load() else {
            Issue.record("expected .undecodable")
            return
        }
        #expect(try Data(contentsOf: store.undecodableCopyURL) == Data("broken 1".utf8))
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        // A later broken file replaces the copy: never more than one.
        try Data("broken 2".utf8).write(to: fileURL)
        _ = await store.load()
        #expect(try Data(contentsOf: store.undecodableCopyURL) == Data("broken 2".utf8))

        // Saving works as before, and leaves the copy alone.
        try await store.save(.fixture("fresh"))
        guard case .loaded(let value) = await store.load() else {
            Issue.record("expected .loaded")
            return
        }
        #expect(value == .fixture("fresh"))
        #expect(FileManager.default.fileExists(atPath: store.undecodableCopyURL.path))
    }

    @Test("without keepsUndecodableCopy an undecodable file stays where it is")
    func undecodableCopyCanBeTurnedOff() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("broken".utf8).write(to: fileURL)
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: fileURL, keepsUndecodableCopy: false)

        _ = await store.load()

        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: store.undecodableCopyURL.path))
    }
}
