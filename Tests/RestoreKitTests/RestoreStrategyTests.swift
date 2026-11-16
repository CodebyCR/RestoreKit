import Foundation
import Testing

@testable import RestoreKit

/// `RestoreStrategy.setAndForget`: the one answer per `LoadResult`, so an app never decides a
/// launch's edge cases itself.
@Suite("RestoreStrategy")
struct RestoreStrategyTests {
    private let strategy = RestoreStrategy<PDFPageArrangement>.setAndForget
    private struct ReadFailure: Error {}

    @Test("what loaded is restored")
    func loadedIsRestored() {
        let saved = PDFPageArrangement.fixture("scan", pages: 3)
        guard case .restore(let state) = strategy.decide(.loaded(saved)) else {
            Issue.record("expected .restore")
            return
        }
        #expect(state == saved)
    }

    @Test("nothing saved, or a file that does not decode, starts fresh and saves")
    func missingAndUndecodableStartFresh() {
        guard case .startFresh = strategy.decide(.missing) else {
            Issue.record("expected .startFresh for .missing")
            return
        }
        guard case .startFresh = strategy.decide(.undecodable(ReadFailure())) else {
            Issue.record("expected .startFresh for .undecodable")
            return
        }
    }

    @Test("a file that could not be read starts fresh without saving over it")
    func unreadableStartsFreshWithoutSaving() {
        guard case .startFreshWithoutSaving(let error) = strategy.decide(.unreadable(ReadFailure())) else {
            Issue.record("expected .startFreshWithoutSaving for .unreadable")
            return
        }
        #expect(error is ReadFailure)
    }

    @Test("the store decides through the strategy, and a directory in the file's place is unreadable")
    func storeLoadsUsingTheStrategy() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("state.json")
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
        let store = AtomicJSONFileStore<PDFPageArrangement>(fileURL: fileURL)

        guard case .startFreshWithoutSaving = await store.load(using: .setAndForget) else {
            Issue.record("expected .startFreshWithoutSaving")
            return
        }
    }
}
