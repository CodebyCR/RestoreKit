/// The whole undo/redo history in one ring buffer: undo steps, the current
/// state and redo steps, in logical order, with `cursor` on the current state.
///
/// ```
/// logical:   0 … cursor-1 | cursor  | cursor+1 … count-1
///            undo steps   | current | redo steps (next redo first)
/// ```
///
/// Every operation is O(1): `undo`/`redo` move the cursor, `apply` overwrites
/// the slot after it, and a full ring drops its oldest entry by moving `head`
/// instead of shifting elements. It holds at most `capacity + 1` entries —
/// `capacity` undo/redo steps plus the current state — the same bound the two
/// stacks of `RestorableStateMachine` keep between them.
///
/// Slots past `count` (a redo branch cut off by `apply`) keep their old values
/// until overwritten; they stay within the `capacity + 1` bound. Storage grows
/// with use up to `slotCount` and is not reserved up front, so a large
/// capacity costs nothing until the history fills it.
@usableFromInline
internal struct HistoryRing<Element> {
    /// Grows by appending up to `slotCount`, then wraps around.
    @usableFromInline internal var storage: [Element]
    /// Physical index of the oldest entry.
    @usableFromInline internal var head: Int
    /// Entries in use: undo steps + current + redo steps.
    @usableFromInline internal var count: Int
    /// Logical index of the current state.
    @usableFromInline internal var cursor: Int
    /// `capacity + 1`: the undo/redo steps plus the current state — the most
    /// states held in memory at once.
    @usableFromInline internal let slotCount: Int

    /// A history holding only `current`.
    @inlinable
    internal init(current: Element, capacity: Int) {
        precondition(capacity > 0, "capacity must be greater than zero")
        storage = [current]
        head = 0
        count = 1
        cursor = 0
        slotCount = capacity + 1
    }

    /// A history from stacks as `PersistedHistory` stores them: `undo` oldest
    /// first, `redo` with the next redo last. Over `capacity`, the redo steps
    /// furthest ahead go first, then the oldest undo steps: after a relaunch
    /// or a smaller memory budget, undo is what users reach for.
    ///
    /// The arrays are `consuming`: the undo array's buffer becomes the ring's
    /// storage when the caller hands it over uniquely referenced.
    @inlinable
    internal init(current: consuming Element, undo: consuming [Element], redo: consuming [Element], capacity: Int) {
        precondition(capacity > 0, "capacity must be greater than zero")
        var excess = undo.count + redo.count - capacity
        if excess > 0 {
            let fromRedo = min(excess, redo.count)
            redo.removeFirst(fromRedo) // furthest ahead = first in stack order
            excess -= fromRedo
            undo.removeFirst(excess)
        }
        cursor = undo.count
        undo.append(current)
        undo.append(contentsOf: redo.reversed())
        storage = undo
        head = 0
        count = storage.count
        slotCount = capacity + 1
    }

    /// Whether there is a state after the cursor.
    /// Whether there is a state before the cursor.
    /// The undo/redo steps the ring keeps beside the current state.
    @inlinable internal var capacity: Int { slotCount - 1 }
    @inlinable internal var canUndo: Bool { cursor > 0 }
    @inlinable internal var canRedo: Bool { cursor < count - 1 }

    /// The storage index of logical position `logical`, counted from the oldest entry (`head`).
    @inlinable
    internal func physical(_ logical: Int) -> Int {
        (head + logical) % storage.count
    }

    /// The state at the cursor.
    @inlinable
    internal var current: Element {
        get { storage[physical(cursor)] }
        // Replaces the current state without a new step (coalescing,
        // `setCurrentWithoutHistory`). Redo steps are left alone.
        set { storage[physical(cursor)] = newValue }
    }

    /// Makes `element` the current state, one step after the old one. Cuts off
    /// the redo branch; a full ring drops its oldest entry.
    @inlinable
    internal mutating func apply(_ element: consuming Element) {
        count = cursor + 1
        if count == slotCount {
            // Full: the slot of the oldest entry becomes the newest.
            storage[head] = element
            head = (head + 1) % slotCount
            return // cursor stays on the last slot
        }
        if storage.count < slotCount, count == storage.count {
            storage.append(element)
        } else {
            storage[physical(count)] = element
        }
        count += 1
        cursor += 1
    }

    /// Drops the redo steps; the current state and undo steps stay.
    @inlinable
    internal mutating func removeRedo() {
        count = cursor + 1
    }

    /// Moves the cursor one step back; `false` when there is nothing to undo.
    @inlinable
    @discardableResult
    internal mutating func undo() -> Bool {
        guard canUndo else { return false }
        cursor -= 1
        return true
    }

    /// Moves the cursor one step forward; `false` when there is nothing to redo.
    @inlinable
    @discardableResult
    internal mutating func redo() -> Bool {
        guard canRedo else { return false }
        cursor += 1
        return true
    }

    /// Undo steps, oldest first — `PersistedHistory.undoStack`.
    @inlinable
    internal var undoElements: [Element] {
        (0..<cursor).map { storage[physical($0)] }
    }

    /// Redo steps, next redo last — `PersistedHistory.redoStack`.
    @inlinable
    internal var redoElements: [Element] {
        (cursor + 1..<count).reversed().map { storage[physical($0)] }
    }

    /// Changes the capacity, trimming as `init(current:undo:redo:capacity:)`
    /// does. O(n), but rare.
    @inlinable
    internal mutating func setCapacity(_ capacity: Int) {
        guard capacity != self.capacity else { return }
        self = Self(current: current, undo: undoElements, redo: redoElements, capacity: capacity)
    }
}
