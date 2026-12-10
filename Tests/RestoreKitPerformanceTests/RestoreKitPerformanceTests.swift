// XCTMetric, measure(metrics:) and Task(name:) exist only in Apple's XCTest
// and newer toolchains; the numbers only mean something on Apple hardware.
#if canImport(Darwin)
import Foundation
import RestoreKit
import XCTest

/// Performance tests for the hot paths of RestoreKit.
///
/// They use XCTest's `measure` (Swift Testing has no performance API yet) and
/// only the package's public API — no `@testable import` — so they also build
/// and run optimized, which is the only build whose numbers mean anything:
///
/// ```bash
/// swift test -c release --filter RestoreKitPerformanceTests
/// ```
///
/// Each test does a fixed amount of work per iteration and checks its result,
/// so the optimizer cannot drop the work. To track regressions, record
/// baselines in Xcode (open `Package.swift`, run a test, set a baseline from
/// the gutter diamond).
final class RestoreKitPerformanceTests: XCTestCase {
    private let metrics: [any XCTMetric] = [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()]

    // MARK: - UndoRedoStack

    /// The common case: a small stack that is full almost all the time, so
    /// every push also drops the oldest entry.
    func testStackPushBeyondCapacity() {
        let states = BenchmarkState.pool(1_000)
        measure(metrics: metrics) {
            var stack = UndoRedoStack<BenchmarkState>(capacity: 10)
            for round in 0..<200 {
                for state in states {
                    stack.push(state)
                }
                XCTAssertEqual(stack.count, 10, "round \(round)")
            }
        }
    }

    /// A long history: dropping the oldest entry of a large, full stack.
    func testStackPushBeyondLargeCapacity() {
        let states = BenchmarkState.pool(1_000)
        measure(metrics: metrics) {
            var stack = UndoRedoStack<BenchmarkState>(capacity: 1_000)
            for _ in 0..<20 {
                for state in states {
                    stack.push(state)
                }
            }
            XCTAssertEqual(stack.count, 1_000)
        }
    }

    /// Rebuilding a stack from persisted elements that already fit — what
    /// every `restore(from:)` does twice.
    func testStackInitFromElementsWithinCapacity() {
        let elements = BenchmarkState.pool(100)
        measure(metrics: metrics) {
            var total = 0
            for _ in 0..<100_000 {
                total &+= UndoRedoStack(capacity: 100, elements: elements).count
            }
            XCTAssertEqual(total, 10_000_000)
        }
    }

    // MARK: - RestorableStateMachine

    /// The everyday loop of an editor: many edits, then walking the history
    /// all the way back and forward again.
    @MainActor
    func testApplyUndoRedo() {
        let states = BenchmarkState.pool(1_000)
        measure(metrics: metrics) {
            let machine = RestorableStateMachine(initial: states[0], stackCapacity: 50)
            for _ in 0..<50 {
                for state in states {
                    machine.apply(state)
                }
                while machine.undo() != nil {}
                while machine.redo() != nil {}
            }
            XCTAssertFalse(machine.canRedo)
            XCTAssertEqual(machine.current, states[states.count - 1])
        }
    }

    /// Snapshot and restore of a machine with full stacks — what the
    /// controller does on every save and every restore.
    @MainActor
    func testPersistedHistoryRoundTrip() {
        let states = BenchmarkState.pool(201)
        let source = RestorableStateMachine(initial: states[0], stackCapacity: 100)
        for state in states.dropFirst() {
            source.apply(state)
        }
        for _ in 0..<50 {
            source.undo()
        }
        let target = RestorableStateMachine(initial: states[0], stackCapacity: 100)

        measure(metrics: metrics) {
            for _ in 0..<20_000 {
                target.restore(from: source.persistedHistory())
            }
            XCTAssertTrue(target.canUndo)
            XCTAssertTrue(target.canRedo)
        }
    }

    // MARK: - AtomicJSONFileStore

    /// Encoding plus the atomic write, then reading and decoding it back, for
    /// a full history (100 states on each stack, 20 blocks per state).
    func testStoreSaveAndLoad() throws {
        let states = BenchmarkState.pool(201, blocks: 20)
        let history = PersistedHistory(
            current: states[100],
            undoStack: Array(states[0..<100]),
            redoStack: Array(states[101...])
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RestoreKitPerformance-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let store = AtomicJSONFileStore<PersistedHistory<BenchmarkState>>(
            fileURL: directory.appendingPathComponent("history.json")
        )

        measure(metrics: metrics) {
            let done = expectation(description: "save and load")
            // `.userInitiated`, so the work is not scheduled like background work
            // (efficiency cores, throttling), which would skew the numbers.
            Task.detached(name: "Store save and load", priority: .userInitiated) {
                defer { done.fulfill() }
                do {
                    for _ in 0..<10 {
                        try await store.save(history)
                        guard case .loaded(let loaded) = await store.load() else {
                            XCTFail("expected the saved history back")
                            return
                        }
                        XCTAssertEqual(loaded.undoStack.count, 100)
                    }
                } catch {
                    XCTFail("save failed: \(error)")
                }
            }
            wait(for: [done], timeout: 60)
        }
    }
}

#endif
