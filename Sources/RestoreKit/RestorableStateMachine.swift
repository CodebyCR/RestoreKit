public import Foundation

/// Drives undo/redo for a single piece of state using the Memento pattern:
/// every mutation is captured as a whole new `State` value rather than as an
/// invertible command, so there is no way to land in an inconsistent
/// in-between state.
///
/// `State` is expected to be a small, value-type snapshot — references and
/// index ranges rather than the underlying data itself — so that keeping
/// several of them on the undo/redo stacks stays cheap.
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
    @inlinable public var current: State { _current }

    // Internal rather than private so the @inlinable API below can use them;
    // not part of the public API.
    // swiftlint:disable:next identifier_name - backing storage for the public `current`
    @usableFromInline internal var _current: State
    @usableFromInline internal var undoStack: UndoRedoStack<State>
    @usableFromInline internal var redoStack: UndoRedoStack<State>
    /// The key of the last `apply(_:coalescing:)`; `nil` after anything else.
    @usableFromInline internal var lastCoalescingKey: AnyHashable?
    /// Set by `mirror(into:state:canUndo:canRedo:)`; called after every change.
    @usableFromInline internal var onChange: (() -> Void)?

    /// The start value and upper bound for `stackCapacity`.
    public let historyCapacity: HistoryCapacity

    /// Creates a state machine whose stacks start at `capacity.initial`
    /// entries and can be resized up to `capacity.maximum` with
    /// `setStackCapacity(_:)`.
    public init(initial: State, capacity: HistoryCapacity) {
        self._current = initial
        self.historyCapacity = capacity
        self.undoStack = UndoRedoStack(capacity: capacity.initial)
        self.redoStack = UndoRedoStack(capacity: capacity.initial)
    }

    /// Creates a state machine with a fixed capacity of `stackCapacity`
    /// entries per stack; same as `capacity: .fixed(stackCapacity)`.
    public convenience init(initial: State, stackCapacity: Int = 10) {
        self.init(initial: initial, capacity: .fixed(stackCapacity))
    }

    @inlinable public var canUndo: Bool { !undoStack.isEmpty }
    @inlinable public var canRedo: Bool { !redoStack.isEmpty }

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
        (_current, canUndo, canRedo)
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
            owner[keyPath: state] = self._current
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

    @inlinable public var stackCapacity: Int { undoStack.capacity }

    /// Resizes both stacks to `capacity`, limited to
    /// `1...historyCapacity.maximum`, and returns the capacity applied.
    ///
    /// Shrinking drops the oldest entries of each stack first — the undo
    /// steps furthest back and the redo steps furthest ahead. An app uses it
    /// to size the history from what its `State` actually costs, e.g. a
    /// memory budget divided by the measured snapshot size.
    @discardableResult
    public func setStackCapacity(_ capacity: Int) -> Int {
        let applied = historyCapacity.clamped(capacity)
        undoStack.setCapacity(applied)
        redoStack.setCapacity(applied)
        return applied
    }

    /// Applies a new state resulting from a user action.
    ///
    /// Pushes the current state onto the undo stack (dropping the oldest
    /// entry once `stackCapacity` is exceeded) and clears the redo stack,
    /// since it is no longer reachable from the new state.
    ///
    /// Ownership: `newState` is `consuming`, and `swap` moves it into
    /// `current` while moving the old `current` out — onto the undo stack.
    /// No state is copied and none is destroyed on the way; `undo()` and
    /// `redo()` move states between the stacks the same way.
    @inlinable
    public func apply(_ newState: consuming State) {
        swap(&_current, &newState)
        undoStack.push(newState)
        redoStack.removeAll()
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
        // The state before the run stays on the undo stack; only `current` moves on.
        _current = newState
        redoStack.removeAll()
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
        var next = _current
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
        var next = _current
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
        _current[keyPath: keyPath]
    }

    @inlinable
    @discardableResult
    public func undo() -> State? {
        guard var state = undoStack.pop() else { return nil }
        swap(&_current, &state)
        redoStack.push(state)
        lastCoalescingKey = nil
        didChange()
        return _current
    }

    @inlinable
    @discardableResult
    public func redo() -> State? {
        guard var state = redoStack.pop() else { return nil }
        swap(&_current, &state)
        undoStack.push(state)
        lastCoalescingKey = nil
        didChange()
        return _current
    }

    /// Replaces the current state without touching the undo/redo history.
    /// Mainly useful in tests or migrations; prefer `restore(from:)` when
    /// bringing back a persisted history.
    @inlinable
    public func setCurrentWithoutHistory(_ state: consuming State) {
        _current = state
        didChange()
    }

    /// Packages the current state and both stacks for persistence.
    @inlinable
    public func persistedHistory(savedAt: Date = Date()) -> PersistedHistory<State> {
        PersistedHistory(
            current: _current,
            undoStack: undoStack.elements,
            redoStack: redoStack.elements,
            savedAt: savedAt
        )
    }

    /// Replaces state and both stacks with a previously persisted history,
    /// e.g. right after the app returns to the foreground. The stacks are
    /// trimmed to this machine's `stackCapacity` if the persisted history
    /// somehow holds more entries than that.
    ///
    /// `history` is `consuming`, and its parts are moved out rather than
    /// copied: pass a history you no longer need (as `Restorable.restore(from:)`
    /// usually does) and nothing is copied at all.
    @inlinable
    public func restore(from history: consuming PersistedHistory<State>) {
        swap(&_current, &history.current)
        undoStack = UndoRedoStack(capacity: undoStack.capacity, elements: Self.take(&history.undoStack))
        redoStack = UndoRedoStack(capacity: redoStack.capacity, elements: Self.take(&history.redoStack))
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
        var next = _current
        try mutate(&next)
        guard next != _current else { return false }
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
        guard _current[keyPath: keyPath] != value else { return false }
        var next = _current
        next[keyPath: keyPath] = value
        if coalescing {
            apply(next, coalescing: keyPath)
        } else {
            apply(next)
        }
        return true
    }
}
