// XCTMetric, measure(metrics:) and Task(name:) exist only in Apple's XCTest
// and newer toolchains; the numbers only mean something on Apple hardware.
#if canImport(Darwin)
import Foundation
import RestoreKit
import XCTest

/// What both editors share, so the setup below is written once.
@MainActor
private protocol BenchmarkEditor: Restorable where State == BenchmarkState {
    init(initial: BenchmarkState)
    var stateMachine: RestorableStateMachine<BenchmarkState> { get }
}

/// Written out by hand the way most adopters do: the parameter is borrowed,
/// so passing it on to the state machine's `consuming` `restore(from:)` copies
/// the history.
@MainActor
private final class HandWrittenEditor: BenchmarkEditor {
    let stateMachine: RestorableStateMachine<BenchmarkState>

    init(initial: BenchmarkState) {
        stateMachine = RestorableStateMachine(initial: initial, stackCapacity: 100)
    }

    func snapshotForPersistence() -> PersistedHistory<BenchmarkState> {
        stateMachine.persistedHistory()
    }

    func restore(from history: PersistedHistory<BenchmarkState>) {
        stateMachine.restore(from: history)
    }
}

/// Written out by hand with a `consuming` parameter: the history is moved
/// through to the state machine, as the default does.
@MainActor
private final class HandWrittenConsumingEditor: BenchmarkEditor {
    let stateMachine: RestorableStateMachine<BenchmarkState>

    init(initial: BenchmarkState) {
        stateMachine = RestorableStateMachine(initial: initial, stackCapacity: 100)
    }

    func snapshotForPersistence() -> PersistedHistory<BenchmarkState> {
        stateMachine.persistedHistory()
    }

    func restore(from history: consuming PersistedHistory<BenchmarkState>) {
        stateMachine.restore(from: history)
    }
}

/// The same editor through `StateMachineRestorable`'s default implementation.
@MainActor
private final class DefaultEditor: StateMachineRestorable, BenchmarkEditor {
    let stateMachine: RestorableStateMachine<BenchmarkState>

    init(initial: BenchmarkState) {
        stateMachine = RestorableStateMachine(initial: initial, stackCapacity: 100)
    }
}

/// Compares `StateMachineRestorable`'s default `snapshotForPersistence()` /
/// `restore(from:)` against hand-written `Restorable`s, on the same workload as
/// `testPersistedHistoryRoundTrip` (save + restore of full stacks).
///
/// `Restorable.restore(from:)` takes its history `consuming`, and the default
/// passes it on as its last use, so it is moved into the state machine. The
/// default and the hand-written `consuming` editor should match
/// `testPersistedHistoryRoundTrip` within noise (< 2 % instructions retired);
/// a hand-written editor with a borrowed parameter copies the history and runs
/// about 40 % more instructions (Apple Silicon, Swift 6.4: ≈17.7 M vs. ≈25 M).
/// If the default lands near the borrowed one, the move was lost.
///
/// The default and the borrowed editor are also measured through a generic
/// function over `Restorable`, the way `RestorableController` reaches its
/// target.
final class StateMachineRestorablePerformanceTests: XCTestCase {
    private let metrics: [any XCTMetric] = [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()]
    private let rounds = 20_000

    // MARK: - Concrete calls

    @MainActor
    func testHandWrittenRoundTrip() {
        let (source, target) = Self.editors(HandWrittenEditor.self)
        measure(metrics: metrics) {
            for _ in 0..<rounds {
                target.restore(from: source.snapshotForPersistence())
            }
            Self.assertRestored(target.stateMachine)
        }
    }

    @MainActor
    func testHandWrittenConsumingRoundTrip() {
        let (source, target) = Self.editors(HandWrittenConsumingEditor.self)
        measure(metrics: metrics) {
            for _ in 0..<rounds {
                target.restore(from: source.snapshotForPersistence())
            }
            Self.assertRestored(target.stateMachine)
        }
    }

    @MainActor
    func testDefaultRoundTrip() {
        let (source, target) = Self.editors(DefaultEditor.self)
        measure(metrics: metrics) {
            for _ in 0..<rounds {
                target.restore(from: source.snapshotForPersistence())
            }
            Self.assertRestored(target.stateMachine)
        }
    }

    // MARK: - Through a generic `Restorable`

    @MainActor
    func testHandWrittenRoundTripThroughGeneric() {
        let (source, target) = Self.editors(HandWrittenEditor.self)
        measure(metrics: metrics) {
            Self.roundTrip(from: source, to: target, rounds: rounds)
            Self.assertRestored(target.stateMachine)
        }
    }

    @MainActor
    func testDefaultRoundTripThroughGeneric() {
        let (source, target) = Self.editors(DefaultEditor.self)
        measure(metrics: metrics) {
            Self.roundTrip(from: source, to: target, rounds: rounds)
            Self.assertRestored(target.stateMachine)
        }
    }

    // MARK: - Helpers

    /// Same shape as `testPersistedHistoryRoundTrip`: 200 edits on stacks of
    /// 100, then 50 undos, so both stacks hold entries.
    @MainActor
    private static func editors<Editor: BenchmarkEditor>(_: Editor.Type) -> (source: Editor, target: Editor) {
        let states = BenchmarkState.pool(201)
        let source = Editor(initial: states[0])
        for state in states.dropFirst() {
            source.stateMachine.apply(state)
        }
        for _ in 0..<50 {
            source.stateMachine.undo()
        }
        return (source, Editor(initial: states[0]))
    }

    @MainActor
    private static func roundTrip<Editor: Restorable>(from source: Editor, to target: Editor, rounds: Int) {
        for _ in 0..<rounds {
            target.restore(from: source.snapshotForPersistence())
        }
    }

    @MainActor
    private static func assertRestored(_ machine: RestorableStateMachine<BenchmarkState>) {
        XCTAssertTrue(machine.canUndo)
        XCTAssertTrue(machine.canRedo)
    }
}

#endif
