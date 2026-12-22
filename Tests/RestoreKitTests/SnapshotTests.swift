import Foundation
import Testing

@testable import RestoreKit

/// A clock the tests move by hand. Main actor, where the machine asks its
/// strategy, so the strategy's `now` reads it with `assumeIsolated`.
@MainActor
private final class TestClock {
    private var seconds: TimeInterval = 0
    var now: Date { Date(timeIntervalSince1970: seconds) }
    func advance(_ interval: TimeInterval) { seconds += interval }
}

/// An app's own strategy: a snapshot every second step, three kept.
private struct EveryOtherStep: SnapshotStrategy {
    var limit: Int { 3 }
    func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool { context.stepsSinceLastSnapshot == 2 }
}

@MainActor
@Suite("Snapshots")
struct SnapshotTests {
    @Test("no snapshots by default, not even on request")
    func neverByDefault() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10)
        for value in 1...50 { machine.apply(value) }

        #expect(machine.snapshots.isEmpty)
        #expect(machine.takeSnapshot() == nil)
        #expect(machine.snapshots.isEmpty)
    }

    @Test("every n steps, keeping the newest `limit`")
    func everySteps() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: .every(steps: 3, keep: 2))
        for value in 1...7 { machine.apply(value) }
        #expect(machine.snapshots.map(\.state) == [3, 6])

        for value in 8...9 { machine.apply(value) }
        #expect(machine.snapshots.map(\.state) == [6, 9]) // 3 dropped: nobody named it
    }

    @Test("undo, redo and merged coalescing steps are not counted")
    func onlyNewStepsCount() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: .every(steps: 2, keep: 5))
        machine.apply(1)
        machine.undo()
        machine.redo()
        machine.apply(2, coalescing: "typing") // a new step: the second
        machine.apply(3, coalescing: "typing") // merged into it
        #expect(machine.snapshots.map(\.state) == [2])
    }

    @Test("by time: at the first step after the interval, without a timer")
    func everyInterval() {
        let clock = TestClock()
        let strategy = IntervalSnapshots(every: 60, keep: 5, now: { MainActor.assumeIsolated { clock.now } })
        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: strategy)
        machine.takeSnapshot(at: clock.now) // starts the period at 0

        clock.advance(30)
        machine.apply(1)
        clock.advance(100) // idle: nothing happens until the next step
        #expect(machine.snapshots.map(\.state) == [0])

        machine.apply(2)
        #expect(machine.snapshots.map(\.state) == [0, 2])
    }

    @Test("manual: only takeSnapshot records, within the limit")
    func manual() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: .manual(keep: 2))
        for value in 1...10 { machine.apply(value) }
        #expect(machine.snapshots.isEmpty)

        machine.takeSnapshot()
        machine.apply(11)
        machine.takeSnapshot()
        machine.apply(12)
        machine.takeSnapshot()
        #expect(machine.snapshots.map(\.state) == [11, 12])
    }

    @Test("an app's own strategy plugs in")
    func customStrategy() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: EveryOtherStep())
        for value in 1...10 { machine.apply(value) }
        #expect(machine.snapshots.map(\.state) == [6, 8, 10])
    }

    @Test("returning to a snapshot is an undoable step")
    func returnToSnapshot() throws {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: .manual(keep: 1))
        let snapshot = try #require(machine.takeSnapshot())
        machine.apply(1)

        #expect(machine.returnTo(snapshot: snapshot.id))
        #expect(machine.current == 0)
        machine.undo()
        #expect(machine.current == 1)

        #expect(machine.removeSnapshot(snapshot.id) == snapshot)
        #expect(!machine.returnTo(snapshot: snapshot.id))
    }

    @Test("a strategy with a lower limit drops the oldest snapshots")
    func lowerLimitTrims() {
        let machine = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: .every(steps: 1, keep: 5))
        for value in 1...5 { machine.apply(value) }
        machine.snapshotStrategy = .manual(keep: 2)
        #expect(machine.snapshots.map(\.state) == [4, 5])
    }

    @Test("snapshots are persisted, unless the strategy says not to")
    func persistence() throws {
        let kept = RestorableStateMachine(initial: 0, capacity: 10, snapshotStrategy: .every(steps: 1, keep: 2))
        kept.apply(1)
        let sessionOnly = RestorableStateMachine(
            initial: 0,
            capacity: 10,
            snapshotStrategy: .every(steps: 1, keep: 2, persisted: false)
        )
        sessionOnly.apply(1)

        #expect(try CheckpointTests.roundTrip(kept.persistedHistory()).keptStates().snapshots.map(\.state) == [1])
        #expect(try CheckpointTests.roundTrip(sessionOnly.persistedHistory()).keptStates().snapshots.isEmpty)
        #expect(sessionOnly.snapshots.count == 1) // still there for the session
    }
}
