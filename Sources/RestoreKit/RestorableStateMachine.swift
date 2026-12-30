public import Foundation

/// Drives undo/redo for a single piece of state using the Memento pattern:
/// every mutation is captured as a whole new `State` value rather than as an
/// invertible command, so there is no way to land in an inconsistent
/// in-between state.
///
/// `State` is expected to be a small, value-type snapshot — references and
/// index ranges rather than the underlying data itself — so that keeping
/// several of them in the history stays cheap.
///
/// The hot paths are `@inlinable`, so a client module specializes them for
/// its own `State` instead of calling a generic implementation across the
/// module boundary (see README, "Performance").
///
/// Fields of the current state read straight through the machine
/// (`editor.title` for `editor.current.title`); members of the machine itself
/// (`current`, `canUndo`, …) win over a field of the same name.
///
/// ## Memory
///
/// Every entry holds a whole `State`. At most, a machine holds
/// `slotCount` (`capacity + 1`) states in its history, plus `checkpointLimit`
/// checkpoints and `snapshotStrategy.limit` snapshots — more checkpoints only
/// if a restored file brought more. Multiply by the measured size of a
/// `State` for the budget; `StateSlots` multiplies it again by its slot count.
/// With `LoadingStrategy.onDemand`, checkpoints and snapshots restored from
/// disk take no memory until they are first used.
@MainActor
@dynamicMemberLookup
public final class RestorableStateMachine<State: Codable & Sendable> {
    /// The state as it is now.
    @inlinable public var current: State { timeline.current }

    // Internal rather than private so the @inlinable API below can use them;
    // not part of the public API.
    /// Undo steps, the current state and redo steps, in one ring buffer.
    @usableFromInline internal var timeline: HistoryRing<State>
    /// The key of the last `apply(_:coalescing:)`; `nil` after anything else.
    @usableFromInline internal var lastCoalescingKey: AnyHashable?
    /// Whether `settling` is set; read on every `apply`.
    @usableFromInline internal var hasSettlingRun = false
    /// The timer of a run applied with `settlingAfter:`; `nil` otherwise.
    internal var settling: (any SettlingRun)?
    /// Times `settling`; replaced in tests.
    internal var settlingClock: any Clock<Duration> = ContinuousClock()
    /// Set by `mirror(into:state:canUndo:canRedo:)`; called after every change.
    @usableFromInline internal var onChange: (() -> Void)?
    /// Checkpoints and snapshots; still encoded after a restore with
    /// `LoadingStrategy.onDemand` until something needs them.
    @usableFromInline internal var keptStorage: DeferredKeptStates<State> = .empty
    /// `snapshotStrategy.takesAutomaticSnapshots`, read on every `apply`.
    @usableFromInline internal var takesAutomaticSnapshots: Bool
    /// `snapshotStrategy.persistsSnapshots` and `.limit`, read on every save
    /// and restore — cached so those paths do not call into an existential.
    @usableFromInline internal var persistsSnapshots: Bool
    @usableFromInline internal var snapshotLimit: Int
    /// New undo steps since the last snapshot.
    @usableFromInline internal var stepsSinceSnapshot = 0
    /// `SnapshotContext.periodStart`.
    @usableFromInline internal var snapshotPeriodStart = Date()

    /// The start value and upper bound for `capacity`.
    public let historyCapacity: HistoryCapacity

    /// The most checkpoints `makeCheckpoint(named:at:)` makes; 1 unless the
    /// app sets another. Never enforced by dropping one: at the limit,
    /// `makeCheckpoint` throws. Lowering it, or restoring a file with more,
    /// keeps the checkpoints there are.
    ///
    /// - Precondition: `checkpointLimit >= 0`.
    public var checkpointLimit: Int {
        didSet { precondition(checkpointLimit >= 0, "checkpointLimit must not be negative") }
    }

    /// When snapshots are taken on their own, and how many are kept;
    /// `.never` unless the app sets another. A strategy with a lower `limit`
    /// drops the oldest snapshots.
    public var snapshotStrategy: any SnapshotStrategy {
        didSet {
            takesAutomaticSnapshots = snapshotStrategy.takesAutomaticSnapshots
            persistsSnapshots = snapshotStrategy.persistsSnapshots
            snapshotLimit = snapshotStrategy.limit
            snapshotPeriodStart = Date()
            if case .decoded = keptStorage {
                withKeptStates { trimSnapshots(&$0) }
            }
        }
    }

    /// How `persistedHistory(savedAt:)` writes checkpoints and snapshots, and
    /// so what the next launch decodes right away. `.onDemand` unless the app
    /// sets another.
    public var loading: LoadingStrategy

    /// Set when checkpoints and snapshots kept encoded at launch did not
    /// decode when they were first needed; they start empty then, and the
    /// next save replaces them. Cleared by `restore(from:)`.
    public internal(set) var keptStatesError: DeferredDecodingError? {
        get { keptStatesErrorStorage }
        set { keptStatesErrorStorage = newValue }
    }
    /// Backing storage of `keptStatesError`.
    @usableFromInline internal var keptStatesErrorStorage: DeferredDecodingError?

    /// Creates a state machine whose history starts at `capacity.initial`
    /// steps and can be resized up to `capacity.maximum` with
    /// `setCapacity(_:)`.
    ///
    /// - Parameters:
    ///   - initial: the current state to start from, with an empty history.
    ///   - capacity: start value and upper bound of the undo history.
    ///   - checkpointLimit: see `checkpointLimit`.
    ///   - snapshotStrategy: see `snapshotStrategy`.
    ///   - loading: see `loading`.
    @inlinable
    public init(
        initial: State,
        capacity: HistoryCapacity,
        checkpointLimit: Int = 1,
        snapshotStrategy: any SnapshotStrategy = .never,
        loading: LoadingStrategy = .onDemand
    ) {
        precondition(checkpointLimit >= 0, "checkpointLimit must not be negative")
        self.historyCapacity = capacity
        self.timeline = HistoryRing(current: initial, capacity: capacity.initial)
        self.checkpointLimit = checkpointLimit
        self.snapshotStrategy = snapshotStrategy
        self.takesAutomaticSnapshots = snapshotStrategy.takesAutomaticSnapshots
        self.persistsSnapshots = snapshotStrategy.persistsSnapshots
        self.snapshotLimit = snapshotStrategy.limit
        self.loading = loading
    }

    /// Creates a state machine with a fixed capacity of `capacity` undo/redo
    /// steps; same as `capacity: .fixed(capacity)`.
    public convenience init(
        initial: State,
        capacity: Int = 10,
        checkpointLimit: Int = 1,
        snapshotStrategy: any SnapshotStrategy = .never,
        loading: LoadingStrategy = .onDemand
    ) {
        self.init(
            initial: initial,
            capacity: .fixed(capacity),
            checkpointLimit: checkpointLimit,
            snapshotStrategy: snapshotStrategy,
            loading: loading
        )
    }

    /// Deprecated: use `init(initial:capacity:)`.
    @available(*, deprecated, renamed: "init(initial:capacity:)")
    public convenience init(initial: State, stackCapacity: Int) {
        self.init(initial: initial, capacity: .fixed(stackCapacity))
    }

    /// Whether `redo()` would change the state.
    /// Whether `undo()` would change the state.
    @inlinable public var canUndo: Bool { timeline.canUndo }
    @inlinable public var canRedo: Bool { timeline.canRedo }

    /// The current state and whether undo/redo are possible, in one read —
    /// made to be taken apart into an owner's properties:
    ///
    /// ```swift
    /// (note, canUndo, canRedo) = stateMachine.status
    /// ```
    ///
    /// For the state alone, read `current`.
    @inlinable
    // swiftlint:disable:next large_tuple - made to be destructured; see the example above
    public var status: (state: State, canUndo: Bool, canRedo: Bool) {
        (timeline.current, canUndo, canRedo)
    }

    /// Keeps properties of `owner` in step with this machine: writes them now
    /// and again after every change — `apply`, `update`, `set`, `undo`,
    /// `redo`, `restore(from:)`, `setCurrentWithoutHistory(_:)`. Pass only
    /// `state` when the owner shows no undo/redo controls.
    ///
    /// ```swift
    /// @Observable final class NoteEditor: StateMachineRestorable {
    ///     let stateMachine = RestorableStateMachine(initial: NoteState())
    ///     private(set) var note = NoteState()
    ///     private(set) var canUndo = false
    ///     private(set) var canRedo = false
    ///
    ///     init() {
    ///         stateMachine.mirror(into: self, state: \.note, canUndo: \.canUndo, canRedo: \.canRedo)
    ///     }
    /// }
    /// ```
    ///
    /// `owner` is held weakly, so an owner that holds the machine makes no
    /// retain cycle. A machine mirrors into one owner: a second call replaces
    /// the first. `canUndo`/`canRedo` are written only when they change, so
    /// an `@Observable` owner does not redraw views that read only them.
    public func mirror<Owner: AnyObject>(
        into owner: Owner,
        state: ReferenceWritableKeyPath<Owner, State>,
        canUndo: ReferenceWritableKeyPath<Owner, Bool>? = nil,
        canRedo: ReferenceWritableKeyPath<Owner, Bool>? = nil
    ) {
        onChange = { [weak self, weak owner] in
            guard let self, let owner else { return }
            owner[keyPath: state] = self.timeline.current
            if let canUndo, owner[keyPath: canUndo] != self.canUndo {
                owner[keyPath: canUndo] = self.canUndo
            }
            if let canRedo, owner[keyPath: canRedo] != self.canRedo {
                owner[keyPath: canRedo] = self.canRedo
            }
        }
        didChange()
    }

    /// Stops `mirror(into:state:canUndo:canRedo:)`; the owner keeps the
    /// values it was last given.
    public func stopMirroring() {
        onChange = nil
    }

    /// Tells a mirror (`mirror(into:…)`) that the state or undo/redo availability changed.
    @usableFromInline
    internal func didChange() {
        onChange?()
    }

    /// How many undo/redo steps the history keeps. Undo and redo steps
    /// together never exceed it: an undo turns an undo step into a redo step.
    @inlinable public var capacity: Int { timeline.capacity }

    /// `capacity + 1`, the steps plus the current state: the most states held
    /// in memory at once. Times the measured size of a `State`, the upper
    /// bound of what the history costs.
    @inlinable public var slotCount: Int { timeline.slotCount }

    /// Deprecated: use `capacity`.
    @available(*, deprecated, renamed: "capacity")
    public var stackCapacity: Int { capacity }

    /// Resizes the history to `capacity` steps, limited to
    /// `1...historyCapacity.maximum`, and returns the capacity applied.
    ///
    /// Shrinking drops the redo steps furthest ahead first, then the oldest
    /// undo steps. An app uses it to size the history from what its `State`
    /// actually costs, e.g. a memory budget divided by the measured snapshot
    /// size.
    @discardableResult
    public func setCapacity(_ capacity: Int) -> Int {
        let applied = historyCapacity.clamped(capacity)
        timeline.setCapacity(applied)
        didChange() // shrinking can change canUndo/canRedo
        return applied
    }

    /// Deprecated: use `setCapacity(_:)`.
    @available(*, deprecated, renamed: "setCapacity(_:)")
    @discardableResult
    public func setStackCapacity(_ capacity: Int) -> Int {
        setCapacity(capacity)
    }

    /// Applies a new state resulting from a user action.
    ///
    /// The current state becomes the newest undo step (the oldest is dropped
    /// once `capacity` is reached) and the redo steps are cleared, since they
    /// are no longer reachable from the new state.
    ///
    /// O(1) at any capacity: the history is a ring buffer, so a full history
    /// overwrites its oldest slot instead of shifting entries. `newState` is
    /// `consuming` and moved into that slot; `undo()` and `redo()` only move
    /// the cursor and copy no state.
    @inlinable
    public func apply(_ newState: consuming State) {
        timeline.apply(newState)
        endCoalescing()
        if takesAutomaticSnapshots {
            countStepForSnapshots()
        }
        didChange()
    }

    /// Applies `newState`, merging it into the previous step when that step
    /// was applied with the same `key` — so typing "Hello" one character at a
    /// time is one undo step, not five, the way `UndoManager` groups by event.
    ///
    /// Any other `apply`, `undo`, `redo` or `restore` ends the run: the next
    /// change with the same key starts a new step. A run also ends by itself
    /// with `apply(_:coalescing:settlingAfter:isHeld:)`; this method waits for
    /// no time, and stops the one an earlier change of the run started.
    @inlinable
    public func apply(_ newState: consuming State, coalescing key: some Hashable) {
        coalesce(newState, key: AnyHashable(key))
        if hasSettlingRun {
            cancelSettling()
        }
    }

    /// `apply(_:coalescing:)` whose run also ends by itself, once `delay` has
    /// passed without another change of it — for knobs, sliders and other
    /// input that does not say when it is done.
    ///
    /// ```swift
    /// editor.stateMachine.apply(
    ///     next, coalescing: "cutoff", settlingAfter: .milliseconds(600),
    ///     isHeld: { NSEvent.pressedMouseButtons != 0 })
    /// ```
    ///
    /// Every change of the run restarts the time, with the `delay` and
    /// `isHeld` of that change. The state follows every change at once; only
    /// the end of the step waits. Everything that ends a run without a time
    /// still does so at once, so call `endCoalescing()` when the app does
    /// learn that the input is done.
    ///
    /// - Parameters:
    ///   - newState: the state to apply.
    ///   - key: changes with the same key belong to one run.
    ///   - delay: the time without a change after which the run ends.
    ///   - isHeld: asked when the time is over; while it returns `true` (a
    ///     mouse button or finger is down), the run stays open and is asked
    ///     again after `delay`. Ask the input itself where possible: a flag
    ///     of your own that stays `true` keeps the run open. The closure is
    ///     kept until the run ends.
    /// - Since: 1.8.0
    public func apply(
        _ newState: consuming State,
        coalescing key: some Hashable,
        settlingAfter delay: Duration,
        isHeld: (@MainActor () -> Bool)? = nil
    ) {
        coalesce(newState, key: AnyHashable(key))
        let run = settling ?? makeSettlingRun(clock: settlingClock)
        settling = run
        hasSettlingRun = true
        run.restart(after: delay, isHeld: isHeld)
    }

    /// Merges `newState` into the run of `key`, or starts that run with a new
    /// step. Leaves the timer of a run that goes on to the caller.
    @inlinable
    internal func coalesce(_ newState: consuming State, key: AnyHashable) {
        guard lastCoalescingKey == key, canUndo else {
            apply(newState)
            lastCoalescingKey = key
            return
        }
        // The state before the run stays an undo step; only `current` moves on.
        timeline.current = newState
        timeline.removeRedo()
        didChange()
    }

    /// Ends the current coalescing run: the next `apply(_:coalescing:)` starts
    /// a new undo step even with the same key. Call it when an editing session
    /// ends — the text field loses focus, the drag ends.
    @inlinable
    public func endCoalescing() {
        lastCoalescingKey = nil
        if hasSettlingRun {
            cancelSettling()
        }
    }

    /// A timer that ends the run of this machine, held weakly.
    private func makeSettlingRun(clock: some Clock<Duration>) -> any SettlingRun {
        CoalescingSettling(clock: clock) { [weak self] in self?.endCoalescing() }
    }

    /// Stops and drops the timer of the run.
    @usableFromInline
    internal func cancelSettling() {
        settling?.cancel()
        settling = nil
        hasSettlingRun = false
    }

    /// Applies a copy of the current state changed by `mutate`, as one step.
    ///
    /// ```swift
    /// editor.stateMachine.update { $0.paragraphs.append(paragraph) }
    /// ```
    ///
    /// Returns whether a step was recorded: always `true` here; the overload
    /// for `Equatable` states skips a mutation that changed nothing.
    @inlinable
    @discardableResult
    public func update(_ mutate: (inout State) throws -> Void) rethrows -> Bool {
        var next = timeline.current
        try mutate(&next)
        apply(next)
        return true
    }

    /// Sets one field of the current state, as one step.
    ///
    /// ```swift
    /// editor.stateMachine.set(\.title, to: "Draft")
    /// editor.stateMachine.set(\.title, to: text, coalescing: true)  // one step per typing run
    /// ```
    ///
    /// With `coalescing`, consecutive sets of the same key path merge into one
    /// undo step (see `apply(_:coalescing:)`), the key path being the key.
    @inlinable
    @discardableResult
    public func set<Value>(
        _ keyPath: WritableKeyPath<State, Value>,
        to value: Value,
        coalescing: Bool = false
    ) -> Bool {
        var next = timeline.current
        next[keyPath: keyPath] = value
        if coalescing {
            apply(next, coalescing: keyPath)
        } else {
            apply(next)
        }
        return true
    }

    /// `set(_:to:coalescing:)` whose run also ends by itself; see
    /// `apply(_:coalescing:settlingAfter:isHeld:)`.
    ///
    /// ```swift
    /// editor.stateMachine.set(\.cutoff, to: value, coalescing: true, settlingAfter: .milliseconds(600))
    /// ```
    ///
    /// Without `coalescing`, the change is a step of its own and nothing waits.
    ///
    /// - Since: 1.8.0
    @discardableResult
    public func set<Value>(
        _ keyPath: WritableKeyPath<State, Value>,
        to value: Value,
        coalescing: Bool,
        settlingAfter delay: Duration,
        isHeld: (@MainActor () -> Bool)? = nil
    ) -> Bool {
        var next = timeline.current
        next[keyPath: keyPath] = value
        if coalescing {
            apply(next, coalescing: keyPath, settlingAfter: delay, isHeld: isHeld)
        } else {
            apply(next)
        }
        return true
    }

    /// Reads a field of the current state: `machine.title` is
    /// `machine.current.title`. Read-only — changes go through `apply`,
    /// `update` or `set`, so every one of them is an undo step.
    @inlinable
    public subscript<Value>(dynamicMember keyPath: KeyPath<State, Value>) -> Value {
        timeline.current[keyPath: keyPath]
    }

    /// Steps back to the state before the current one and returns it; `nil` when there is nothing to undo. Ends a
    /// coalescing run.
    @inlinable
    @discardableResult
    public func undo() -> State? {
        guard timeline.undo() else { return nil }
        endCoalescing()
        didChange()
        return timeline.current
    }

    /// Steps forward to the state undone last and returns it; `nil` when there is nothing to redo. Ends a
    /// coalescing run.
    @inlinable
    @discardableResult
    public func redo() -> State? {
        guard timeline.redo() else { return nil }
        endCoalescing()
        didChange()
        return timeline.current
    }

    /// Replaces the current state without touching the undo/redo history.
    /// Mainly useful in tests or migrations; prefer `restore(from:)` when
    /// bringing back a persisted history.
    @inlinable
    public func setCurrentWithoutHistory(_ state: consuming State) {
        timeline.current = state
        didChange()
    }

    /// Packages the current state, the undo/redo steps and the kept states
    /// for persistence, written as `loading` says. Kept states not used since
    /// a restore are passed on as the bytes that were read, not decoded.
    @inlinable
    public func persistedHistory(savedAt: Date = Date()) -> PersistedHistory<State> {
        PersistedHistory(
            current: timeline.current,
            undoStack: timeline.undoElements,
            redoStack: timeline.redoElements,
            savedAt: savedAt,
            keptStorage: keptStorageForPersistence(),
            loading: loading
        )
    }

    /// Replaces state and history with a previously persisted history, e.g.
    /// right after the app returns to the foreground. A history with more
    /// steps than this machine's `capacity` is trimmed as `setCapacity(_:)`
    /// trims: redo steps furthest ahead first, then the oldest undo steps.
    ///
    /// `history` is `consuming`, and its parts are moved out rather than
    /// copied: pass a history you no longer need (as `Restorable.restore(from:)`
    /// usually does) and nothing is copied at all. Kept states the file held
    /// encoded stay encoded until they are first used.
    @inlinable
    public func restore(from history: consuming PersistedHistory<State>) {
        timeline = HistoryRing(
            current: history.current,
            undo: Self.take(&history.undoStack),
            redo: Self.take(&history.redoStack),
            capacity: timeline.capacity
        )
        swap(&keptStorage, &history.keptStorage)
        endCoalescing()
        didRestoreKeptStates()
        didChange()
    }

    /// Moves an array out of `array`, leaving it empty — so the caller's
    /// buffer is handed on uniquely referenced instead of shared.
    @inlinable
    internal static func take(_ array: inout [State]) -> [State] {
        var taken: [State] = []
        swap(&taken, &array)
        return taken
    }
}

/// Changes that record no step when nothing changed.
extension RestorableStateMachine where State: Equatable {
    /// `update(_:)` that records no step when `mutate` left the state as it was.
    @inlinable
    @discardableResult
    public func update(_ mutate: (inout State) throws -> Void) rethrows -> Bool {
        var next = timeline.current
        try mutate(&next)
        guard next != timeline.current else { return false }
        apply(next)
        return true
    }
}

/// Key-path changes that record no step when the field already holds the value.
extension RestorableStateMachine {
    /// `set(_:to:coalescing:)` that records no step when the field already
    /// holds `value`.
    @inlinable
    @discardableResult
    public func set<Value: Equatable>(
        _ keyPath: WritableKeyPath<State, Value>,
        to value: Value,
        coalescing: Bool = false
    ) -> Bool {
        guard timeline.current[keyPath: keyPath] != value else { return false }
        var next = timeline.current
        next[keyPath: keyPath] = value
        if coalescing {
            apply(next, coalescing: keyPath)
        } else {
            apply(next)
        }
        return true
    }

    /// `set(_:to:coalescing:settlingAfter:isHeld:)` that records no step, and
    /// does not restart the time, when the field already holds `value`.
    ///
    /// - Since: 1.8.0
    @discardableResult
    public func set<Value: Equatable>(
        _ keyPath: WritableKeyPath<State, Value>,
        to value: Value,
        coalescing: Bool,
        settlingAfter delay: Duration,
        isHeld: (@MainActor () -> Bool)? = nil
    ) -> Bool {
        guard timeline.current[keyPath: keyPath] != value else { return false }
        var next = timeline.current
        next[keyPath: keyPath] = value
        if coalescing {
            apply(next, coalescing: keyPath, settlingAfter: delay, isHeld: isHeld)
        } else {
            apply(next)
        }
        return true
    }
}
