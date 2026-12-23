public import Foundation

// MARK: - Kept states (internal)

/// Internal handling of checkpoints and snapshots, decoded or still encoded.
extension RestorableStateMachine {
    /// Runs `body` on the decoded kept states, decoding them first if they
    /// are still the bytes from the file. If they do not decode, the error is
    /// logged and kept in `keptStatesError`, and `body` gets empty ones — what
    /// `AtomicJSONFileStore` does with a whole file that does not decode.
    @usableFromInline
    internal func withKeptStates<Result>(_ body: (inout KeptStates<State>) -> Result) -> Result {
        var kept: KeptStates<State>
        switch keptStorage {
        case .decoded(let decoded):
            kept = decoded
        case .encoded(let data):
            do {
                kept = try DeferredCoding.decode(KeptStates<State>.self, from: data)
            } catch {
                RestoreKitLog.history.error(
                    "Checkpoints and snapshots (\(data.count, privacy: .public) bytes) do not decode; starting without them: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
                )
                keptStatesError = DeferredDecodingError(underlying: error, data: data)
                kept = KeptStates()
            }
            trimSnapshots(&kept)
        }
        keptStorage = .empty // the only reference, so `body` mutates without a copy
        defer { keptStorage = .decoded(kept) }
        return body(&kept)
    }

    /// Drops the oldest snapshots beyond `snapshotLimit`.
    internal func trimSnapshots(_ kept: inout KeptStates<State>) {
        let excess = kept.snapshots.count - snapshotLimit
        if excess > 0 {
            kept.snapshots.removeFirst(excess)
        }
    }

    /// What a save writes: the kept states, without snapshots when the strategy does not persist them.
    @inlinable
    internal func keptStorageForPersistence() -> DeferredKeptStates<State> {
        persistsSnapshots ? keptStorage : keptStorageWithoutSnapshots()
    }

    /// The kept states with the snapshots left out; still-encoded ones stay as they are.
    @usableFromInline
    internal func keptStorageWithoutSnapshots() -> DeferredKeptStates<State> {
        guard case .decoded(var kept) = keptStorage, !kept.snapshots.isEmpty else { return keptStorage }
        kept.snapshots = []
        return .decoded(kept)
    }

    /// Cheap when there is nothing to do, as on most restores: no clock read
    /// without automatic snapshots, no write of an error that is not there,
    /// no copy unless snapshots must be trimmed.
    @inlinable
    internal func didRestoreKeptStates() {
        stepsSinceSnapshot = 0
        if case .some = keptStatesErrorStorage {
            keptStatesErrorStorage = nil
        }
        if takesAutomaticSnapshots {
            snapshotPeriodStart = Date()
        }
        if keptStorage.decodedSnapshotCount > snapshotLimit {
            trimRestoredSnapshots()
        }
    }

    /// Trims restored snapshots to the current limit, decoding them first.
    @usableFromInline
    internal func trimRestoredSnapshots() {
        withKeptStates { trimSnapshots(&$0) }
    }

    /// After a new undo step, when the strategy takes automatic snapshots.
    @usableFromInline
    internal func countStepForSnapshots() {
        stepsSinceSnapshot += 1
        let context = SnapshotContext(stepsSinceLastSnapshot: stepsSinceSnapshot, periodStart: snapshotPeriodStart)
        if snapshotStrategy.shouldTakeSnapshot(context) {
            takeSnapshot()
        }
    }

    /// The checkpoint or snapshot with `id`, in the list at `keyPath`.
    internal func find<Element: Identifiable>(
        _ id: Element.ID,
        in keyPath: KeyPath<KeptStates<State>, [Element]>
    ) -> Element? {
        withKeptStates { kept in kept[keyPath: keyPath].first { $0.id == id } }
    }
}

// MARK: - Checkpoints

/// Named states the user keeps, outside the undo timeline.
extension RestorableStateMachine {
    /// The checkpoints, oldest first. Decodes them on first use after a
    /// restore with `LoadingStrategy.onDemand`.
    public var checkpoints: [Checkpoint<State>] { withKeptStates { $0.checkpoints } }

    /// Marks the current state to come back to later — "Original", "Before
    /// import", "Version for the client". A checkpoint lives outside the
    /// undo/redo timeline: the history dropping its oldest steps does not
    /// touch it, and it is persisted with the history.
    ///
    /// Throws `CheckpointError.limitReached` when there are already
    /// `checkpointLimit` checkpoints; none is dropped to make room.
    ///
    /// Changes no state, so a `mirror(into:…)` owner is not written.
    @discardableResult
    public func makeCheckpoint(named name: String, at date: Date = Date()) throws(CheckpointError) -> Checkpoint<State>
    {
        let limit = checkpointLimit
        let made: Checkpoint<State>? = withKeptStates { kept in
            guard kept.checkpoints.count < limit else { return nil }
            let checkpoint = Checkpoint(name: name, createdAt: date, state: timeline.current)
            kept.checkpoints.append(checkpoint)
            return checkpoint
        }
        guard let made else {
            RestoreKitLog.history.notice("Checkpoint refused: the limit of \(limit, privacy: .public) is reached")
            throw .limitReached(limit: limit)
        }
        return made
    }

    /// Makes the checkpoint's state current **as a new step**: undo goes back
    /// to where the user was, redo is cleared as after any change, and the
    /// history before stays. Returns `false` for an unknown id.
    @discardableResult
    public func returnTo(checkpoint id: Checkpoint<State>.ID) -> Bool {
        guard let checkpoint = find(id, in: \.checkpoints) else { return false }
        apply(checkpoint.state)
        return true
    }

    /// Removes a checkpoint and returns it; `nil` for an unknown id.
    @discardableResult
    public func removeCheckpoint(_ id: Checkpoint<State>.ID) -> Checkpoint<State>? {
        withKeptStates { kept in
            guard let index = kept.checkpoints.firstIndex(where: { $0.id == id }) else { return nil }
            return kept.checkpoints.remove(at: index)
        }
    }

    /// Renames a checkpoint; `false` for an unknown id.
    @discardableResult
    public func renameCheckpoint(_ id: Checkpoint<State>.ID, to name: String) -> Bool {
        withKeptStates { kept in
            guard let index = kept.checkpoints.firstIndex(where: { $0.id == id }) else { return false }
            kept.checkpoints[index].name = name
            return true
        }
    }
}

/// Checkpoints compared by state.
extension RestorableStateMachine where State: Equatable {
    /// The first checkpoint whose state equals `state`, e.g. `current` — to
    /// show "you are at *Original*".
    public func checkpoint(equalTo state: State) -> Checkpoint<State>? {
        withKeptStates { kept in kept.checkpoints.first { $0.state == state } }
    }

    /// `makeCheckpoint(named:at:)` that, with `reusingEqual`, returns the
    /// checkpoint already holding the current state instead of adding a
    /// second one — which then neither counts against `checkpointLimit` nor
    /// throws. That checkpoint keeps its name; compare it with `name` to tell
    /// the user "already saved as *Original*".
    @discardableResult
    public func makeCheckpoint(
        named name: String,
        at date: Date = Date(),
        reusingEqual: Bool
    ) throws(CheckpointError) -> Checkpoint<State> {
        if reusingEqual, let existing = checkpoint(equalTo: timeline.current) {
            return existing
        }
        return try makeCheckpoint(named: name, at: date)
    }
}

// MARK: - Snapshots

/// Automatic states, kept by a `SnapshotStrategy`.
extension RestorableStateMachine {
    /// The snapshots, oldest first; at most `snapshotStrategy.limit`.
    /// Decodes them on first use after a restore with
    /// `LoadingStrategy.onDemand`.
    public var snapshots: [Snapshot<State>] { withKeptStates { $0.snapshots } }

    /// Records the current state as a snapshot now, whatever the strategy's
    /// trigger — for `.manual(keep:)`, or before a risky operation. Drops the
    /// oldest snapshot beyond `snapshotStrategy.limit`; with a limit of 0
    /// (`.never`) nothing is kept, and the result is `nil`.
    @discardableResult
    public func takeSnapshot(at date: Date = Date()) -> Snapshot<State>? {
        stepsSinceSnapshot = 0
        snapshotPeriodStart = date
        guard snapshotLimit > 0 else {
            RestoreKitLog.history.debug("No snapshot taken: the snapshot strategy keeps none")
            return nil
        }
        let snapshot = Snapshot(takenAt: date, state: timeline.current)
        withKeptStates { kept in
            kept.snapshots.append(snapshot)
            trimSnapshots(&kept)
        }
        return snapshot
    }

    /// Makes the snapshot's state current as a new step, like
    /// `returnTo(checkpoint:)`. Returns `false` for an unknown id.
    @discardableResult
    public func returnTo(snapshot id: Snapshot<State>.ID) -> Bool {
        guard let snapshot = find(id, in: \.snapshots) else { return false }
        apply(snapshot.state)
        return true
    }

    /// Removes a snapshot and returns it; `nil` for an unknown id.
    @discardableResult
    public func removeSnapshot(_ id: Snapshot<State>.ID) -> Snapshot<State>? {
        withKeptStates { kept in
            guard let index = kept.snapshots.firstIndex(where: { $0.id == id }) else { return nil }
            return kept.snapshots.remove(at: index)
        }
    }
}
