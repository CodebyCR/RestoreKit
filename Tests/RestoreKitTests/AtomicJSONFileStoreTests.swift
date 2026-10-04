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
        case .loaded, .corrupted:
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
        case .missing, .corrupted:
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
        case .missing, .corrupted:
            Issue.record("expected .loaded after two saves")
        }
    }

    @Test("a corrupted file is reported as .corrupted, not thrown as a crash")
    func corruptedFileIsReportedNotThrown() async throws {
        let fileURL = temporaryFileURL()
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not valid json { ]".utf8).write(to: fileURL)

        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: fileURL)
        switch await store.load() {
        case .corrupted:
            break // expected
        case .loaded, .missing:
            Issue.record("expected .corrupted for unparsable content")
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
        case .loaded, .corrupted:
            Issue.record("expected .missing after delete")
        }

        // Deleting again must not throw.
        try await store.delete()
    }
}
