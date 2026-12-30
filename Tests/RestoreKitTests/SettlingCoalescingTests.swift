import Foundation
import Testing

@testable import RestoreKit

/// A clock that only moves when `advance(by:)` is called.
private final class ManualClock: Clock {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Self { Self(offset: offset + duration) }
        func duration(to other: Self) -> Duration { other.offset - offset }
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.offset < rhs.offset }
    }

    private struct State {
        var now = Instant(offset: .zero)
        var sleepers: [UUID: (deadline: Instant, continuation: CheckedContinuation<Void, any Error>)] = [:]
    }

    private let state = Mutex(State())

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .zero }
    var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.withLock { state in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if deadline <= state.now {
                        continuation.resume()
                    } else {
                        state.sleepers[id] = (deadline, continuation)
                    }
                }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?
                .continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.map(\.continuation)
        }
        for continuation in due { continuation.resume() }
    }
}

/// `NSLock` around a value: `Synchronization.Mutex` needs newer systems than the package supports.
private final class Mutex<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private struct Knob: Codable, Sendable, Equatable {
    var value = 0
}

/// A mouse button or finger that a test presses and lets go.
@MainActor
private final class Hand {
    var isDown = true
}

@MainActor
@Suite("Coalescing that ends when changes settle")
struct SettlingCoalescingTests {
    private let clock = ManualClock()
    private let machine = RestorableStateMachine(initial: Knob())
    private let delay = Duration.milliseconds(600)

    init() {
        machine.settlingClock = clock
    }

    private func turn(to value: Int, isHeld: (@MainActor () -> Bool)? = nil) {
        machine.set(\.value, to: value, coalescing: true, settlingAfter: delay, isHeld: isHeld)
    }

    /// Lets the run's task reach its sleep or act on its wake-up.
    private func drain() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private func pass(_ duration: Duration) async {
        await drain()
        clock.advance(by: duration)
        await drain()
    }

    @Test("changes within the delay are one step, a pause starts the next")
    func pauseEndsRun() async {
        turn(to: 1)
        await pass(.milliseconds(500))
        turn(to: 2)
        await pass(.milliseconds(500)) // 1 s after the first, 0.5 s after the last
        turn(to: 3)
        await pass(delay)
        turn(to: 4)
        #expect(machine.undo() == Knob(value: 3))
        #expect(machine.undo() == Knob(value: 0))
    }

    @Test("a held run stays open and ends once it is let go")
    func heldRunStaysOpen() async {
        let hand = Hand()
        turn(to: 1) { hand.isDown }
        await pass(delay)
        await pass(delay)
        turn(to: 2) { hand.isDown }
        hand.isDown = false
        await pass(delay)
        turn(to: 3)
        #expect(machine.undo() == Knob(value: 2))
        #expect(machine.undo() == Knob(value: 0))
    }

    @Test("endCoalescing, undo and a plain coalesced apply stop the timer")
    func otherEndsStopTimer() async {
        turn(to: 1)
        await drain()
        machine.endCoalescing()
        await drain()
        #expect(clock.sleeperCount == 0)

        turn(to: 2)
        await drain()
        machine.undo()
        await drain()
        #expect(clock.sleeperCount == 0)

        turn(to: 3)
        await drain()
        machine.set(\.value, to: 4, coalescing: true) // same run, no time limit
        await pass(delay)
        machine.set(\.value, to: 5, coalescing: true)
        #expect(machine.undo() == Knob(value: 1))
    }

    @Test("an unchanged value does not restart the time")
    func unchangedValue() async {
        turn(to: 1)
        await pass(.milliseconds(500))
        turn(to: 1)
        await pass(.milliseconds(100))
        turn(to: 2)
        #expect(machine.undo() == Knob(value: 1))
    }

    @Test("a waiting run does not keep the machine alive")
    func machineIsReleased() async {
        weak var released: RestorableStateMachine<Knob>?
        do {
            let other = RestorableStateMachine(initial: Knob())
            other.settlingClock = clock
            other.set(\.value, to: 1, coalescing: true, settlingAfter: delay)
            released = other
            await drain()
        }
        await drain()
        #expect(released == nil)
        #expect(clock.sleeperCount == 0)
    }
}
