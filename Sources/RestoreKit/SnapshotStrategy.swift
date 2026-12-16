public import Foundation

/// Decides when a `RestorableStateMachine` records a `Snapshot` on its own,
/// and how many it keeps.
///
/// The package ships `.never` (the default), `.manual(keep:)`,
/// `.every(steps:keep:)` and `.every(interval:keep:)`. An app with its own
/// rule — snapshot before a destructive action, only while a document is
/// shared, a mix of steps and time — conforms its own type:
///
/// ```swift
/// struct EveryTenStepsOrFiveMinutes: SnapshotStrategy {
///     var limit: Int { 20 }
///     func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool {
///         context.stepsSinceLastSnapshot >= 10
///             || Date().timeIntervalSince(context.periodStart) >= 300
///     }
/// }
///
/// machine.snapshotStrategy = EveryTenStepsOrFiveMinutes()
/// ```
///
/// `shouldTakeSnapshot(_:)` runs on the main actor after every new undo step,
/// so keep it cheap: it sits on the `apply` path.
public protocol SnapshotStrategy: Sendable {
    /// The most snapshots kept; beyond it the oldest is dropped. `0` keeps
    /// none.
    var limit: Int { get }

    /// Whether snapshots are written to disk with the history. Default
    /// `true`; `false` keeps them for the session only, at no file size or
    /// launch cost.
    var persistsSnapshots: Bool { get }

    /// Whether `shouldTakeSnapshot(_:)` is asked after steps at all. Default
    /// `true`. A strategy that never snapshots on its own returns `false`, and
    /// `apply` then skips the call entirely.
    var takesAutomaticSnapshots: Bool { get }

    /// Called after every new undo step (`apply`, `update`, `set`, `returnTo`,
    /// the first step of a coalescing run — not merged steps, `undo` or
    /// `redo`), with the step already applied. Return `true` to snapshot the
    /// current state now.
    func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool
}

extension SnapshotStrategy {
    public var persistsSnapshots: Bool { true }
    public var takesAutomaticSnapshots: Bool { true }
}

/// What a `SnapshotStrategy` gets to decide on.
public struct SnapshotContext: Sendable {
    /// New undo steps since the last snapshot, including the one just made.
    public let stepsSinceLastSnapshot: Int
    /// When the current period began: the last snapshot, or — before the
    /// first — when the machine was created, restored or given its strategy.
    public let periodStart: Date

    public init(stepsSinceLastSnapshot: Int, periodStart: Date) {
        self.stepsSinceLastSnapshot = stepsSinceLastSnapshot
        self.periodStart = periodStart
    }
}

// MARK: - Built-in strategies

/// No snapshots at all. The default.
public struct NoSnapshots: SnapshotStrategy {
    public init() {}
    public var limit: Int { 0 }
    public var takesAutomaticSnapshots: Bool { false }
    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool { false }
}

/// Snapshots only when the app calls `takeSnapshot(at:)`.
public struct ManualSnapshots: SnapshotStrategy {
    public let limit: Int
    public let persistsSnapshots: Bool

    /// - Precondition: `limit >= 0`.
    public init(keep limit: Int, persisted: Bool = true) {
        precondition(limit >= 0, "limit must not be negative")
        self.limit = limit
        self.persistsSnapshots = persisted
    }

    public var takesAutomaticSnapshots: Bool { false }
    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool { false }
}

/// A snapshot every `steps` new undo steps.
public struct StepSnapshots: SnapshotStrategy {
    public let steps: Int
    public let limit: Int
    public let persistsSnapshots: Bool

    /// - Precondition: `steps > 0`, `limit >= 0`.
    public init(every steps: Int, keep limit: Int, persisted: Bool = true) {
        precondition(steps > 0, "steps must be greater than zero")
        precondition(limit >= 0, "limit must not be negative")
        self.steps = steps
        self.limit = limit
        self.persistsSnapshots = persisted
    }

    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool {
        context.stepsSinceLastSnapshot >= steps
    }
}

/// A snapshot at the first new undo step once `interval` seconds have passed
/// since the last one. There is no timer: an idle document takes no
/// snapshots, and nothing runs in the background.
public struct IntervalSnapshots: SnapshotStrategy {
    public let interval: TimeInterval
    public let limit: Int
    public let persistsSnapshots: Bool
    private let now: @Sendable () -> Date

    /// - Parameter now: the clock; replace it in tests.
    /// - Precondition: `interval > 0`, `limit >= 0`.
    public init(
        every interval: TimeInterval,
        keep limit: Int,
        persisted: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        precondition(interval > 0, "interval must be greater than zero")
        precondition(limit >= 0, "limit must not be negative")
        self.interval = interval
        self.limit = limit
        self.persistsSnapshots = persisted
        self.now = now
    }

    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool {
        now().timeIntervalSince(context.periodStart) >= interval
    }
}

extension SnapshotStrategy where Self == NoSnapshots {
    /// No snapshots at all. The default.
    public static var never: NoSnapshots { NoSnapshots() }
}

extension SnapshotStrategy where Self == ManualSnapshots {
    /// Snapshots only from `takeSnapshot(at:)`, at most `limit` of them.
    public static func manual(keep limit: Int, persisted: Bool = true) -> ManualSnapshots {
        ManualSnapshots(keep: limit, persisted: persisted)
    }
}

extension SnapshotStrategy where Self == StepSnapshots {
    /// A snapshot every `steps` new undo steps, at most `limit` of them.
    public static func every(steps: Int, keep limit: Int, persisted: Bool = true) -> StepSnapshots {
        StepSnapshots(every: steps, keep: limit, persisted: persisted)
    }
}

extension SnapshotStrategy where Self == IntervalSnapshots {
    /// A snapshot at the first step after `interval` seconds, at most `limit`
    /// of them.
    public static func every(interval: TimeInterval, keep limit: Int, persisted: Bool = true) -> IntervalSnapshots {
        IntervalSnapshots(every: interval, keep: limit, persisted: persisted)
    }
}
