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
    /// Set by `mirror(into:state:canUndo:canRedo:)`; called after every change.
    @usableFromInline internal var onChange: (() -> Void)?
    @usableFromInline internal var checkpointStorage: [Checkpoint<State>] = []

    /// The start value and upper bound for `capacity`.
    public let historyCapacity: HistoryCapacity

    /// Creates a state machine whose history starts at `capacity.initial`
    /// steps and can be resized up to `capacity.maximum` with
    /// `setCapacity(_:)`.
    public init(initial: State, capacity: HistoryCapacity) {
        self.historyCapacity = capacity
        self.timeline = HistoryRing(current: initial, capacity: capacity.initial)
    }

    /// Creates a state machine with a fixed capacity of `capacity` undo/redo
    /// steps; same as `capacity: .fixed(capacity)`.
    public convenience init(initial: State, capacity: Int = 10) {
        self.init(initial: initial, capacity: .fixed(capacity))
    }

    @available(*, deprecated, renamed: "init(initial:capacity:)")
    public convenience init(initial: State, stackCapacity: Int) {
        self.init(initial: initial, capacity: .fixed(stackCapacity))
    }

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
        lastCoalescingKey = nil
        didChange()
    }

    /// Applies `newState`, merging it into the previous step when that step
    /// was applied with the same `key` — so typing "Hello" one character at a
    /// time is one undo step, not five, the way `UndoManager` groups by event.
    ///
    /// Any other `apply`, `undo`, `redo` or `restore` ends the run: the next
    /// change with the same key starts a new step.
    @inlinable
    public func apply(_ newState: consuming State, coalescing key: some Hashable) {
        let key = AnyHashable(key)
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
    /// ends — the text field loses focus, the user pauses.
    @inlinable
    public func endCoalescing() {
        lastCoalescingKey = nil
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

    /// Reads a field of the current state: `machine.title` is
    /// `machine.current.title`. Read-only — changes go through `apply`,
    /// `update` or `set`, so every one of them is an undo step.
    @inlinable
    public subscript<Value>(dynamicMember keyPath: KeyPath<State, Value>) -> Value {
        timeline.current[keyPath: keyPath]
    }

    @inlinable
    @discardableResult
    public func undo() -> State? {
        guard timeline.undo() else { return nil }
        lastCoalescingKey = nil
        didChange()
        return timeline.current
    }

    @inlinable
    @discardableResult
    public func redo() -> State? {
        guard timeline.redo() else { return nil }
        lastCoalescingKey = nil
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

    /// Packages the current state and the undo/redo steps for persistence.
    @inlinable
    public func persistedHistory(savedAt: Date = Date()) -> PersistedHistory<State> {
        PersistedHistory(
            current: timeline.current,
            undoStack: timeline.undoElements,
            redoStack: timeline.redoElements,
            savedAt: savedAt,
            checkpoints: checkpointStorage
        )
    }

    /// Replaces state and history with a previously persisted history, e.g.
    /// right after the app returns to the foreground. A history with more
    /// steps than this machine's `capacity` is trimmed as `setCapacity(_:)`
    /// trims: redo steps furthest ahead first, then the oldest undo steps.
    ///
    /// `history` is `consuming`, and its parts are moved out rather than
    /// copied: pass a history you no longer need (as `Restorable.restore(from:)`
    /// usually does) and nothing is copied at all.
    @inlinable
    public func restore(from history: consuming PersistedHistory<State>) {
        timeline = HistoryRing(
            current: history.current,
            undo: Self.take(&history.undoStack),
            redo: Self.take(&history.redoStack),
            capacity: timeline.capacity
        )
        swap(&checkpointStorage, &history.checkpoints)
        lastCoalescingKey = nil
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
}

// MARK: - Checkpoints

extension RestorableStateMachine {
    /// The checkpoints, oldest first.
    public var checkpoints: [Checkpoint<State>] { checkpointStorage }

    /// Marks the current state to come back to later — "Original", "Before
    /// import", "Version for the client". A checkpoint lives outside the
    /// undo/redo timeline: the history dropping its oldest steps does not
    /// touch it, and it is persisted with the history.
    ///
    /// Every checkpoint holds a whole `State`, and there is no limit: an app
    /// that lets users create them freely should cap them itself.
    ///
    /// Changes no state, so a `mirror(into:…)` owner is not written.
    @discardableResult
    public func makeCheckpoint(named name: String, at date: Date = Date()) -> Checkpoint<State> {
        let checkpoint = Checkpoint(name: name, createdAt: date, state: timeline.current)
        checkpointStorage.append(checkpoint)
        return checkpoint
    }

    /// Makes the checkpoint's state current **as a new step**: undo goes back
    /// to where the user was, redo is cleared as after any change, and the
    /// history before stays. Returns `false` for an unknown id.
    @discardableResult
    public func returnTo(_ id: Checkpoint<State>.ID) -> Bool {
        guard let checkpoint = checkpointStorage.first(where: { $0.id == id }) else { return false }
        apply(checkpoint.state)
        return true
    }

    /// Removes a checkpoint and returns it; `nil` for an unknown id.
    @discardableResult
    public func removeCheckpoint(_ id: Checkpoint<State>.ID) -> Checkpoint<State>? {
        guard let index = checkpointStorage.firstIndex(where: { $0.id == id }) else { return nil }
        return checkpointStorage.remove(at: index)
    }

    /// Renames a checkpoint; `false` for an unknown id.
    @discardableResult
    public func renameCheckpoint(_ id: Checkpoint<State>.ID, to name: String) -> Bool {
        guard let index = checkpointStorage.firstIndex(where: { $0.id == id }) else { return false }
        checkpointStorage[index].name = name
        return true
    }
}
