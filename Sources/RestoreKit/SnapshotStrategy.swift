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

/// Defaults for the optional parts of a strategy.
extension SnapshotStrategy {
    /// Snapshots are saved with the history unless a strategy says otherwise.
    public var persistsSnapshots: Bool { true }
    /// A strategy takes snapshots on its own unless it says otherwise.
    public var takesAutomaticSnapshots: Bool { true }
}

/// What a `SnapshotStrategy` gets to decide on.
public struct SnapshotContext: Sendable {
    /// New undo steps since the last snapshot, including the one just made.
    public let stepsSinceLastSnapshot: Int
    /// When the current period began: the last snapshot, or — before the
    /// first — when the machine was created, restored or given its strategy.
    public let periodStart: Date

    /// A context; made by the state machine, by hand in tests of a strategy.
    public init(stepsSinceLastSnapshot: Int, periodStart: Date) {
        self.stepsSinceLastSnapshot = stepsSinceLastSnapshot
        self.periodStart = periodStart
    }
}

// MARK: - Built-in strategies

/// No snapshots at all. The default.
public struct NoSnapshots: SnapshotStrategy {
    /// No snapshots.
    public init() {}
    /// Keeps none.
    public var limit: Int { 0 }
    /// Never snapshots on its own.
    public var takesAutomaticSnapshots: Bool { false }
    /// Never.
    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool { false }
}

/// Snapshots only when the app calls `takeSnapshot(at:)`.
public struct ManualSnapshots: SnapshotStrategy {
    /// How many snapshots are kept; the oldest is dropped beyond it.
    public let limit: Int
    /// Whether snapshots are saved with the history.
    public let persistsSnapshots: Bool

    /// - Precondition: `limit >= 0`.
    public init(keep limit: Int, persisted: Bool = true) {
        precondition(limit >= 0, "limit must not be negative")
        self.limit = limit
        self.persistsSnapshots = persisted
    }

    /// Only `takeSnapshot(at:)` snapshots.
    public var takesAutomaticSnapshots: Bool { false }
    /// Never on its own.
    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool { false }
}

/// A snapshot every `steps` new undo steps.
public struct StepSnapshots: SnapshotStrategy {
    /// New undo steps between two snapshots.
    public let steps: Int
    /// How many snapshots are kept; the oldest is dropped beyond it.
    public let limit: Int
    /// Whether snapshots are saved with the history.
    public let persistsSnapshots: Bool

    /// - Precondition: `steps > 0`, `limit >= 0`.
    public init(every steps: Int, keep limit: Int, persisted: Bool = true) {
        precondition(steps > 0, "steps must be greater than zero")
        precondition(limit >= 0, "limit must not be negative")
        self.steps = steps
        self.limit = limit
        self.persistsSnapshots = persisted
    }

    /// Once `steps` new undo steps have been made since the last snapshot.
    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool {
        context.stepsSinceLastSnapshot >= steps
    }
}

/// A snapshot at the first new undo step once `interval` seconds have passed
/// since the last one. There is no timer: an idle document takes no
/// snapshots, and nothing runs in the background.
public struct IntervalSnapshots: SnapshotStrategy {
    /// Seconds between two snapshots, at the least.
    public let interval: TimeInterval
    /// How many snapshots are kept; the oldest is dropped beyond it.
    public let limit: Int
    /// Whether snapshots are saved with the history.
    public let persistsSnapshots: Bool
    /// The clock.
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - interval: seconds between two snapshots, at the least.
    ///   - limit: how many snapshots are kept; the oldest is dropped beyond it.
    ///   - persisted: whether snapshots are saved with the history.
    ///   - now: the clock; replace it in tests.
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

    /// At the first new step once `interval` seconds have passed since the period began.
    public func shouldTakeSnapshot(_ context: SnapshotContext) -> Bool {
        now().timeIntervalSince(context.periodStart) >= interval
    }
}

/// `.never`.
extension SnapshotStrategy where Self == NoSnapshots {
    /// No snapshots at all. The default.
    public static var never: NoSnapshots { NoSnapshots() }
}

/// `.manual(keep:persisted:)`.
extension SnapshotStrategy where Self == ManualSnapshots {
    /// Snapshots only from `takeSnapshot(at:)`, at most `limit` of them.
    public static func manual(keep limit: Int, persisted: Bool = true) -> ManualSnapshots {
        ManualSnapshots(keep: limit, persisted: persisted)
    }
}

/// `.every(steps:keep:persisted:)`.
extension SnapshotStrategy where Self == StepSnapshots {
    /// A snapshot every `steps` new undo steps, at most `limit` of them.
    public static func every(steps: Int, keep limit: Int, persisted: Bool = true) -> StepSnapshots {
        StepSnapshots(every: steps, keep: limit, persisted: persisted)
    }
}

/// `.every(interval:keep:persisted:)`.
extension SnapshotStrategy where Self == IntervalSnapshots {
    /// A snapshot at the first step after `interval` seconds, at most `limit`
    /// of them.
    public static func every(interval: TimeInterval, keep limit: Int, persisted: Bool = true) -> IntervalSnapshots {
        IntervalSnapshots(every: interval, keep: limit, persisted: persisted)
    }
}
