/// A coalescing run that waits to end by itself; erases the clock type of
/// `CoalescingSettling`.
@MainActor
internal protocol SettlingRun: AnyObject {
    /// Restarts the time after a change of the run.
    func restart(after delay: Duration, isHeld: (@MainActor () -> Bool)?)
    /// Stops waiting; the run has ended some other way.
    func cancel()
}

/// Ends a coalescing run once `delay` has passed since its last change and
/// `isHeld` is not `true`. One task for the whole run: a change only moves the
/// deadline.
@MainActor
internal final class CoalescingSettling<C: Clock>: SettlingRun where C.Duration == Duration {
    /// Measures the time since the last change.
    private let clock: C
    /// Ends the run.
    private let onSettle: @MainActor () -> Void
    /// The time without a change after which the run ends.
    private var delay: Duration = .zero
    /// When the run ends, unless another change or `isHeld` moves it.
    private var deadline: C.Instant
    /// Asked at the deadline; `true` keeps the run open for another `delay`.
    private var isHeld: (@MainActor () -> Bool)?
    /// Sleeps until the deadline; `nil` before the first `restart`.
    private var task: Task<Void, Never>?

    /// A run that does not wait until `restart(after:isHeld:)`.
    init(clock: C, onSettle: @escaping @MainActor () -> Void) {
        self.clock = clock
        self.onSettle = onSettle
        deadline = clock.now
    }

    deinit {
        task?.cancel()
    }

    func restart(after delay: Duration, isHeld: (@MainActor () -> Bool)?) {
        self.delay = delay
        self.isHeld = isHeld
        deadline = clock.now.advanced(by: delay)
        guard task == nil else { return }
        #if compiler(>=6.2)
        task = Task(name: "Settle coalescing run", priority: .userInitiated) { [weak self] in
            await Self.wait { self }
        }
        #else
        task = Task(priority: .userInitiated) { [weak self] in
            await Self.wait { self }
        }
        #endif
    }

    func cancel() {
        task?.cancel()
        task = nil
        isHeld = nil
    }

    /// Sleeps to the deadline, again if it has moved meanwhile. Holds `run`
    /// only between two sleeps, so a dropped machine is not kept alive.
    private static func wait(for current: () -> CoalescingSettling?) async {
        while let (clock, deadline) = current().map({ ($0.clock, $0.deadline) }) {
            do {
                try await clock.sleep(until: deadline, tolerance: nil)
            } catch {
                return // only cancellation: the run has ended
            }
            guard !Task.isCancelled, let run = current() else { return }
            if clock.now < run.deadline { continue }
            if run.isHeld?() == true {
                run.deadline = clock.now.advanced(by: run.delay)
                continue
            }
            run.onSettle()
            return
        }
    }
}
