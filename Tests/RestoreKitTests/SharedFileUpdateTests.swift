import Foundation
import Testing

@testable import RestoreKit

/// Each store stands for one process: it shares nothing with the others but the file.
@Suite("Updating a file that several processes write")
struct SharedFileUpdateTests {
    private typealias Store = AtomicJSONFileStore<Set<String>>

    private let url = FileManager.default.temporaryDirectory
        .appending(path: "RestoreKit-\(UUID().uuidString)/list.json")

    @Test("changes made at the same time are all kept, removed entries stay removed")
    func concurrentUpdates() async throws {
        let seeds = Set((0..<8).map { "seed-\($0)" })
        try await Store(fileURL: url).save(seeds)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for writer in 0..<8 {
                group.addTask(name: "Writer", priority: .userInitiated) { [url] in
                    let store = Store(fileURL: url)
                    try await store.update(ifMissing: [], waitingAtMost: .seconds(30)) { $0.remove("seed-\(writer)") }
                    for index in 0..<20 {
                        try await store.update(ifMissing: [], waitingAtMost: .seconds(30)) {
                            $0.insert("\(writer)-\(index)")
                        }
                    }
                }
            }
            try await group.waitForAll()
        }

        let saved = try await Store(fileURL: url).update(ifMissing: []) { _ in }
        #expect(saved.count == 160)
        #expect(saved.isDisjoint(with: seeds))
    }

    @Test("without a file the change starts from the initial value")
    func startsFromInitial() async throws {
        let saved = try await Store(fileURL: url).update(ifMissing: ["a"]) { $0.insert("b") }
        #expect(saved == ["a", "b"])
    }

    @Test("a change that throws writes nothing")
    func throwingChange() async throws {
        let store = Store(fileURL: url)
        try await store.save(["a"])
        await #expect(throws: CancellationError.self) {
            try await store.update(ifMissing: []) { state in
                state.insert("b")
                throw CancellationError()
            }
        }
        #expect(try await store.update(ifMissing: []) { _ in } == ["a"])
    }

    @Test("a file that does not decode is set aside and the error thrown")
    func undecodableFile() async throws {
        let store = Store(fileURL: url)
        try await store.save([])
        try Data("{".utf8).write(to: url)
        await #expect(throws: DecodingError.self) {
            try await store.update(ifMissing: []) { $0.insert("b") }
        }
        #expect(try Data(contentsOf: store.undecodableCopyURL) == Data("{".utf8))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("a file held too long by another writer throws FileBusyError")
    func busyFile() async throws {
        let held = url.appendingPathExtension("held")
        let holder = Task.detached(name: "Holder", priority: .userInitiated) { [url] in
            try await Store(fileURL: url).update(ifMissing: []) { state in
                try Data().write(to: held)
                Thread.sleep(forTimeInterval: 1)
                state.insert("holder")
            }
        }
        while !FileManager.default.fileExists(atPath: held.path) {
            try await Task.sleep(for: .milliseconds(5))
        }

        await #expect(throws: FileBusyError.self) {
            try await Store(fileURL: url).update(ifMissing: [], waitingAtMost: .milliseconds(100)) {
                $0.insert("late")
            }
        }
        #expect(try await holder.value == ["holder"])
    }
}
