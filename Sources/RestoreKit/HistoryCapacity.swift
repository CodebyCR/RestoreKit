/// How many entries each undo/redo stack holds: a start value and an upper
/// bound.
///
/// The stack starts at `initial` entries. The app can change the capacity
/// at runtime — for example from the measured memory size of its `State` —
/// but never beyond `maximum`, so a single anomalous measurement cannot
/// make the history grow without limit:
///
/// ```swift
/// let machine = RestorableStateMachine(
///     initial: state,
///     capacity: HistoryCapacity(initial: 20, maximum: 200)
/// )
///
/// // Later, e.g. after measuring the snapshot size:
/// let budget = 50 * 1_024 * 1_024                    // 50 MB for the history
/// machine.setStackCapacity(budget / max(snapshotBytes, 1))  // clamped to 1...200
/// ```
///
/// Shrinking drops the oldest entries first, the same way a full stack does
/// on `push`. The capacity itself is not persisted: the app decides it at
/// every launch, and a restored history is trimmed to it.
public struct HistoryCapacity: Sendable, Hashable {
    /// The capacity each stack starts with.
    public let initial: Int
    /// The largest capacity the stacks can ever be set to.
    public let maximum: Int

    /// - Precondition: `0 < initial <= maximum`.
    public init(initial: Int, maximum: Int) {
        precondition(initial > 0, "initial capacity must be greater than zero")
        precondition(maximum >= initial, "maximum capacity must not be smaller than initial")
        self.initial = initial
        self.maximum = maximum
    }

    /// A capacity that cannot change at runtime: start value and upper bound
    /// are both `capacity`.
    public static func fixed(_ capacity: Int) -> Self {
        Self(initial: capacity, maximum: capacity)
    }

    /// `capacity` limited to `1...maximum`.
    @inlinable
    public func clamped(_ capacity: Int) -> Int {
        min(max(capacity, 1), maximum)
    }
}
