import Foundation

/// The file or files behind a `PersistenceCore`: the file at the controller's
/// URL, and with `SyncMode.iCloud` its twin in the iCloud container. Off the
/// main actor, so stamping, merging and encoding don't hold up the UI.
///
/// Every save stamps each slot's `changedAt` (see `ChangeStamps`) and merges
/// with what the file holds, slot by slot, so a save never overwrites a slot
/// another process or device changed later.
actor PersistenceFiles<Saved: PersistedValue> {
    /// The file at the controller's URL; with iCloud, the copy on the device.
    private let local: AtomicJSONFileStore<Saved>
    /// Whether to look for an iCloud container.
    private let sync: SyncMode
    /// The file in the iCloud container, once looked up.
    private var cloud: AtomicJSONFileStore<Saved>?
    /// Whether the iCloud container was looked up already.
    private var lookedUpCloud: Bool
    /// What a save compares with to tell which slots changed.
    private var stamps = ChangeStamps<Saved.State>()
    /// The file name, for the iCloud container.
    private let fileName: String

    init(fileURL: URL, sync: SyncMode) {
        local = AtomicJSONFileStore(fileURL: fileURL)
        self.sync = sync
        fileName = fileURL.lastPathComponent
        lookedUpCloud = false
    }

    /// For tests: `cloudURL` stands in for the file in the iCloud container.
    init(fileURL: URL, cloudURL: URL) {
        local = AtomicJSONFileStore(fileURL: fileURL)
        sync = .iCloud()
        fileName = fileURL.lastPathComponent
        cloud = AtomicJSONFileStore(ubiquitousFileURL: cloudURL)
        lookedUpCloud = true
    }

    // MARK: - Load

    /// Loads the file; with iCloud, the iCloud file and the copy on the device,
    /// merged slot by slot. A file that cannot be read wins over one that can:
    /// that keeps saving suspended, so the unreadable one is not overwritten.
    func load() async -> AtomicJSONFileStore<Saved>.LoadResult {
        let localResult = await local.load(merging: Self.merge)
        guard let cloud = cloudStore() else { return localResult }
        let cloudResult = await cloud.load(merging: Self.merge)
        switch (cloudResult, localResult) {
        case (.unreadable, _): return cloudResult
        case (_, .unreadable): return localResult
        case (.loaded(let inCloud), .loaded(let onDevice)): return .loaded(Self.merge(inCloud, onDevice))
        case (.loaded, _): return cloudResult
        case (_, .loaded): return localResult
        case (.undecodable, _): return cloudResult
        case (.missing, _): return localResult
        }
    }

    /// Sets what the next save compares with: what was restored, or the
    /// target's state when nothing was.
    func adoptBaseline(_ value: Saved) {
        stamps.adopt(value)
    }

    // MARK: - Save

    /// Stamps the slots that changed, then writes merged with the file(s).
    /// With iCloud both files are written; the first error is thrown.
    func save(_ value: Saved, now: Date) async throws {
        let stamped = stamps.stamp(value, now: now)
        var written = stamped
        var firstError: (any Error)?
        if let cloud = cloudStore() {
            do {
                written = try await cloud.save(stamped, merging: Self.merge)
            } catch {
                firstError = error
            }
        }
        do {
            _ = try await local.save(written, merging: Self.merge)
        } catch {
            firstError = firstError ?? error
        }
        if let firstError { throw firstError }
        // Compare with what this process wrote, not with the merge: a slot
        // another process changed later must not count as changed here.
        stamps.adopt(stamped)
    }

    /// `(mine, theirs)` slot by slot, the later change winning; `mine` for a
    /// value that is neither a history nor slots.
    private static func merge(_ mine: Saved, _ theirs: Saved) -> Saved {
        guard let mySlots = mine.asSlots, let theirSlots = theirs.asSlots else { return mine }
        let merged = mySlots.merged(with: theirSlots)
        do {
            return try Saved(slots: merged) ?? mine
        } catch {
            RestoreKitLog.controller.error(
                "Merged state does not convert back; keeping this process's: \(error.restoreKitCode, privacy: .public)"
            )
            return mine
        }
    }

    // MARK: - iCloud

    /// The store for the iCloud file, looked up once; `nil` for
    /// `.deviceOnly` and while iCloud is not available.
    private func cloudStore() -> AtomicJSONFileStore<Saved>? {
        guard case .iCloud(let containerIdentifier) = sync, !lookedUpCloud else { return cloud }
        lookedUpCloud = true
        #if canImport(Darwin)
        // Can take a moment (it may create the container): that's why this
        // runs here, off the main actor.
        if let container = FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier) {
            cloud = AtomicJSONFileStore(ubiquitousFileURL: container.appending(path: fileName))
            RestoreKitLog.controller.info("Saving to iCloud and on this device")
        } else {
            RestoreKitLog.controller.notice("iCloud is not available; saving on this device only")
        }
        #else
        RestoreKitLog.controller.notice("No iCloud on this platform; saving on this device only")
        #endif
        return cloud
    }
}

// MARK: - Seen as slots

extension PersistedValue {
    /// Slots or a history as slots (a history is one slot); `nil` for any
    /// other value, which is then written as it is, without stamps or merging.
    var asSlots: PersistedSlots<State>? {
        switch self {
        case let slots as PersistedSlots<State>:
            slots
        case let history as PersistedHistory<State>:
            PersistedSlots(entries: [.decoded(history)], activeIndex: 0, loading: history.loading)
        default:
            nil
        }
    }

    /// Back from `asSlots`: the slots, or for a history its active slot.
    init?(slots: PersistedSlots<State>) throws {
        if let value = slots as? Self {
            self = value
        } else if let value = try slots.history(at: slots.activeIndex) as? Self {
            self = value
        } else {
            return nil
        }
    }
}
