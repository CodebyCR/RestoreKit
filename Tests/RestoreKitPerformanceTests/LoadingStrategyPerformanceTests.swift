#if canImport(Darwin)
import Foundation
import RestoreKit
import XCTest

/// What a launch costs with many checkpoints: decoding the saved file and
/// restoring it, with `LoadingStrategy.eager` against `.onDemand`. Compare the
/// two; the difference is the checkpoints `onDemand` leaves encoded.
///
/// ```bash
/// swift test -c release --filter LoadingStrategyPerformanceTests
/// ```
final class LoadingStrategyPerformanceTests: XCTestCase {
    private let metrics: [any XCTMetric] = [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()]

    /// A full history of 20 steps and 50 checkpoints, encoded as the store
    /// writes it.
    @MainActor
    private func savedFile(loading: LoadingStrategy) throws -> Data {
        let states = BenchmarkState.pool(71)
        let machine = RestorableStateMachine(initial: states[0], capacity: 20, checkpointLimit: 50, loading: loading)
        for (index, state) in states.dropFirst().enumerated() {
            machine.apply(state)
            if index < 50 {
                try machine.makeCheckpoint(named: "Checkpoint \(index)")
            }
        }
        return try AtomicJSONFileStore<PersistedHistory<BenchmarkState>>.defaultEncoder()
            .encode(machine.persistedHistory())
    }

    @MainActor
    private func measureLaunch(loading: LoadingStrategy) throws {
        let data = try savedFile(loading: loading)
        let decoder = AtomicJSONFileStore<PersistedHistory<BenchmarkState>>.defaultDecoder()
        let target = RestorableStateMachine(initial: BenchmarkState.make(0), capacity: 20, checkpointLimit: 50)

        measure(metrics: metrics) {
            for _ in 0..<100 {
                do {
                    target.restore(from: try decoder.decode(PersistedHistory<BenchmarkState>.self, from: data))
                } catch {
                    XCTFail("decoding failed: \(error)")
                }
            }
            XCTAssertTrue(target.canUndo)
        }
    }

    @MainActor
    func testLaunchEager() throws {
        try measureLaunch(loading: .eager)
    }

    @MainActor
    func testLaunchOnDemand() throws {
        try measureLaunch(loading: .onDemand)
    }
}

#endif
