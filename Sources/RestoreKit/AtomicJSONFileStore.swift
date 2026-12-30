public import Foundation

// `flock`, where there is no `NSFileCoordinator`.
#if canImport(Darwin)
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#endif

/// Thrown by `AtomicJSONFileStore.update(ifMissing:waitingAtMost:_:)` when
/// another writer held the file for longer than the time limit. Nothing was
/// read or written; try again later.
///
/// - Since: 1.9.0
public struct FileBusyError: Error, Sendable {}

/// Reads and writes a single `Codable` value to a JSON file, always writing
/// atomically: the new content goes to a temporary file first, which is
/// then moved into place. If the process is killed mid-write (e.g. the OS
/// terminates the app in the background), the destination file is either
/// the old content or the new content in full — never a truncated,
/// unparseable in-between state.
public actor AtomicJSONFileStore<State: Codable & Sendable> {
    /// Outcome of a `load()` call.
    public enum LoadResult: Sendable {
        /// A previously saved value was found and decoded successfully.
        case loaded(State)
        /// Nothing has been saved yet (e.g. first launch). Not an error.
        case missing
        /// A file is there but reading it failed with something other than
        /// "no such file". It is most likely intact and only inaccessible
        /// right now, which is why this is not `.undecodable`: a save over it
        /// would lose what it holds. `RestoreStrategy.setAndForget` answers
        /// it with `.startFreshWithoutSaving`.
        case unreadable(any Error)
        /// A file was read but could not be decoded. Nothing left to lose:
        /// start fresh, and let the next save overwrite it.
        case undecodable(any Error)

        /// The error behind `.unreadable` / `.undecodable`, `nil` otherwise.
        var failure: (any Error)? {
            switch self {
            case .loaded, .missing: nil
            case .unreadable(let error), .undecodable(let error): error
            }
        }
    }

    /// The file this store reads and writes.
    private let fileURL: URL
    /// Encodes the state for `save(_:)`.
    private let encoder: JSONEncoder
    /// Decodes the file for `load()`.
    private let decoder: JSONDecoder
    /// Whether `load()` sets a file that does not decode aside before the next save replaces it.
    private let keepsUndecodableCopy: Bool
    /// Set for a file in an iCloud container: reads and writes also take in
    /// iCloud's conflict versions of it (Apple platforms).
    private let isUbiquitous: Bool
    /// What was last read from or written to the file, with the file's
    /// modification date then: `save(_:merging:)` merges with it instead of
    /// reading the file again while nobody else wrote it.
    private var lastKnown: (state: State, modified: Date)?

    /// Where `load()` sets aside a file that does not decode: the store's
    /// file name plus `.undecodable`. One slot — a later broken file replaces
    /// an earlier one — so it never takes more than one file's worth of space.
    nonisolated public let undecodableCopyURL: URL

    /// - Parameters:
    ///   - fileURL: the file to read and write; its directory is created on
    ///     the first save.
    ///   - encoder: encodes for `save(_:)`; `defaultEncoder()` writes dates as ISO 8601.
    ///   - decoder: decodes for `load()`; it must read what `encoder` writes.
    ///   - keepsUndecodableCopy: when `true` (the default), a file
    ///     that does not decode is renamed to `undecodableCopyURL` before the
    ///     next save can overwrite it — for a bug report, a support case or a
    ///     later migration. A rename on the failure path only: nothing is read,
    ///     scanned or cleaned up at launch.
    public init(
        fileURL: URL,
        encoder: JSONEncoder = AtomicJSONFileStore.defaultEncoder(),
        decoder: JSONDecoder = AtomicJSONFileStore.defaultDecoder(),
        keepsUndecodableCopy: Bool = true
    ) {
        self.fileURL = fileURL
        self.encoder = encoder
        self.decoder = decoder
        self.keepsUndecodableCopy = keepsUndecodableCopy
        self.undecodableCopyURL = fileURL.appendingPathExtension("undecodable")
        self.isUbiquitous = false
    }

    /// A store for a file in an iCloud container (`isUbiquitous`), with the default coder.
    internal init(ubiquitousFileURL fileURL: URL) {
        self.fileURL = fileURL
        self.encoder = Self.defaultEncoder()
        self.decoder = Self.defaultDecoder()
        self.keepsUndecodableCopy = true
        self.undecodableCopyURL = fileURL.appendingPathExtension("undecodable")
        self.isUbiquitous = true
    }

    /// The encoder a store uses unless it is given one: dates as ISO 8601, so a file stays readable by people and
    /// by other platforms.
    public static func defaultEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// The decoder a store uses unless it is given one: dates as ISO 8601, matching `defaultEncoder()`.
    public static func defaultDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Writes `state` to disk atomically, creating the containing directory
    /// if needed.
    ///
    /// `.atomic` already writes a temporary file beside the destination and
    /// renames it into place, so there is no hand-made temporary file and no
    /// "does it exist yet?" branch: `FileManager.fileExists` is not trusted in
    /// an app-group container, where it has reported a present file absent —
    /// which made `moveItem` throw "file exists" and lost the save (#138).
    ///
    /// A failure is logged (category `Store`) and rethrown.
    public func save(_ state: State) throws {
        do {
            let data = try encoder.encode(state)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            RestoreKitLog.store.error(
                "Saving \(self.fileURL.lastPathComponent, privacy: .private) failed: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
            )
            throw error
        }
    }

    /// Loads the previously saved state, if any. Most callers want
    /// `load(using:)` with `RestoreStrategy.setAndForget`, which turns the
    /// result into what to do.
    ///
    /// Reads first and lets the read say the file is missing, rather than
    /// asking `fileExists` (see `save(_:)`): a wrong "absent" here meant no
    /// restore at launch and the saved workspace overwritten by the next
    /// change (#138). A read that fails for any other reason is
    /// `.unreadable`, kept apart from `.undecodable` for the same reason.
    ///
    /// Both failures are logged (category `Store`) with the underlying error,
    /// which the result also carries.
    public func load() -> LoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch  where Self.isMissingFile(error) {
            RestoreKitLog.store.debug("No saved file yet at \(self.fileURL.lastPathComponent, privacy: .private)")
            return .missing
        } catch {
            RestoreKitLog.store.error(
                "Reading \(self.fileURL.lastPathComponent, privacy: .private) failed: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
            )
            return .unreadable(error)
        }
        do {
            return .loaded(try decoder.decode(State.self, from: data))
        } catch {
            RestoreKitLog.store.error(
                "Decoding \(self.fileURL.lastPathComponent, privacy: .private) (\(data.count, privacy: .public) bytes) failed: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
            )
            if keepsUndecodableCopy {
                setAsideUndecodableFile()
            }
            return .undecodable(error)
        }
    }

    /// Removes the saved file, if any. Not an error if there is nothing to
    /// remove. Any other failure is logged (category `Store`) and rethrown.
    public func delete() throws {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch  where Self.isMissingFile(error) {
            RestoreKitLog.store.debug("Nothing to delete at \(self.fileURL.lastPathComponent, privacy: .private)")
        } catch {
            RestoreKitLog.store.error(
                "Deleting \(self.fileURL.lastPathComponent, privacy: .private) failed: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
            )
            throw error
        }
    }

    /// Renames the file to `undecodableCopyURL`, replacing an earlier copy.
    /// A failure is logged and otherwise ignored: the load result stays
    /// `.undecodable` either way, and the behaviour is then what it was
    /// without a copy.
    private func setAsideUndecodableFile() {
        let fileManager = FileManager.default
        do {
            do {
                try fileManager.removeItem(at: undecodableCopyURL)
            } catch  where Self.isMissingFile(error) {
                // No earlier copy.
            }
            try fileManager.moveItem(at: fileURL, to: undecodableCopyURL)
            RestoreKitLog.store.notice(
                "Set the undecodable file aside as \(self.undecodableCopyURL.lastPathComponent, privacy: .private)"
            )
        } catch {
            RestoreKitLog.store.error(
                "Setting the undecodable file aside failed: \(error.restoreKitCode, privacy: .public)"
            )
        }
    }

    /// Whether `error` means "there is no file" — the first launch — rather than a file that is there but could
    /// not be read.
    private static func isMissingFile(_ error: any Error) -> Bool {
        switch error {
        case let error as CocoaError:
            [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code)
        case let error as POSIXError:
            error.code == .ENOENT
        default:
            false
        }
    }

    // MARK: - Merging saves

    /// Writes `state` merged with what the file holds now, and returns what
    /// was written. For files another process or device may write too: their
    /// changes are kept where `merge` says so instead of being overwritten.
    ///
    /// Read, merge and write happen inside one coordinated write
    /// (`NSFileCoordinator`, Apple platforms), so two processes saving at the
    /// same moment do not both write over what the other just wrote. While the
    /// file is unchanged since this store last read or wrote it, nothing is
    /// read again: `state` is merged with that last value.
    ///
    /// A file that is there but cannot be read is not overwritten: the error
    /// is thrown and nothing is written. One that does not decode is set
    /// aside (`keepsUndecodableCopy`) and replaced by `state`. For a file in
    /// iCloud, unresolved conflict versions are merged in too and marked
    /// resolved once the result is written.
    ///
    /// - Parameter merge: `(mine, theirs)` → what to write.
    internal func save(
        _ state: State,
        merging merge: @Sendable (_ mine: State, _ theirs: State) -> State
    ) throws -> State {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return try coordinated(writing: true) { url in
                var result = state
                if let theirs = try self.currentState(at: url) {
                    result = merge(result, theirs)
                }
                let conflicts = self.conflictVersions(at: url)
                for conflict in conflicts.states {
                    result = merge(result, conflict)
                }
                try self.encoder.encode(result).write(to: url, options: .atomic)
                self.remember(result, at: url)
                self.resolve(conflicts, at: url)
                return result
            }
        } catch {
            RestoreKitLog.store.error(
                "Saving \(self.fileURL.lastPathComponent, privacy: .private) failed: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
            )
            throw error
        }
    }

    /// `load()` inside a coordinated read (which also waits for an iCloud
    /// file to download), with iCloud's conflict versions merged in by `merge`.
    /// Remembers what it read for `save(_:merging:)`.
    internal func load(merging merge: @Sendable (_ mine: State, _ theirs: State) -> State) -> LoadResult {
        let result: LoadResult
        do {
            result = try coordinated(writing: false) { url in
                var result = self.load()
                if case .loaded(var state) = result {
                    for conflict in self.conflictVersions(at: url).states {
                        state = merge(state, conflict)
                    }
                    self.remember(state, at: url)
                    result = .loaded(state)
                }
                return result
            }
        } catch {
            RestoreKitLog.store.error(
                "Coordinating the read of \(self.fileURL.lastPathComponent, privacy: .private) failed: \(error.restoreKitCode, privacy: .public)"
            )
            return .unreadable(error)
        }
        return result
    }

    /// What the file holds before a merging save: the remembered value while
    /// the file is unchanged, else the file read again. `nil` when there is
    /// nothing to merge with (no file, or one set aside as undecodable).
    private func currentState(at url: URL) throws -> State? {
        if let lastKnown, Self.modificationDate(of: url) == lastKnown.modified {
            return lastKnown.state
        }
        switch load() {
        case .loaded(let state): return state
        case .missing, .undecodable: return nil
        case .unreadable(let error): throw error
        }
    }

    /// Keeps `state` as what the file holds now, with its modification date.
    private func remember(_ state: State, at url: URL) {
        lastKnown = Self.modificationDate(of: url).map { (state, $0) }
    }

    /// The file's modification date, `nil` if there is no file.
    private static func modificationDate(of url: URL) -> Date? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        } catch {
            // No file yet, or not readable: either way nothing to compare with.
            return nil
        }
    }

    /// Runs `body` inside a coordinated read or write of the file on Apple
    /// platforms; elsewhere directly.
    private func coordinated<T>(writing: Bool, _ body: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        var coordinationError: NSError?
        var outcome: Result<T, any Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        if writing {
            coordinator.coordinate(writingItemAt: fileURL, options: .forMerging, error: &coordinationError) { url in
                outcome = Result { try body(url) }
            }
        } else {
            coordinator.coordinate(readingItemAt: fileURL, options: [], error: &coordinationError) { url in
                outcome = Result { try body(url) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw CocoaError(.fileWriteUnknown) }
        return try outcome.get()
        #else
        return try body(fileURL)
        #endif
    }

    /// iCloud's unresolved conflict versions of the file that decode, and
    /// whether every one did (only then are they all removed after a save).
    private func conflictVersions(at url: URL) -> ConflictVersions {
        #if canImport(Darwin)
        guard isUbiquitous, let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty
        else { return ConflictVersions() }
        var result = ConflictVersions(allDecoded: true)
        for version in versions {
            do {
                result.states.append(try decoder.decode(State.self, from: Data(contentsOf: version.url)))
            } catch {
                result.allDecoded = false
                RestoreKitLog.store.error(
                    "An iCloud conflict version of \(self.fileURL.lastPathComponent, privacy: .private) does not read; left unresolved: \(error.restoreKitCode, privacy: .public)"
                )
            }
        }
        RestoreKitLog.store.notice(
            "Merging \(result.states.count, privacy: .public) iCloud conflict version(s) of \(self.fileURL.lastPathComponent, privacy: .private)"
        )
        return result
        #else
        return ConflictVersions()
        #endif
    }

    /// Marks the conflict versions merged into the file resolved and removes
    /// them — only when every one of them was read, so none is lost.
    private func resolve(_ conflicts: ConflictVersions, at url: URL) {
        #if canImport(Darwin)
        guard isUbiquitous, conflicts.allDecoded, !conflicts.states.isEmpty else { return }
        do {
            for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
                version.isResolved = true
            }
            try NSFileVersion.removeOtherVersionsOfItem(at: url)
        } catch {
            RestoreKitLog.store.error(
                "Resolving iCloud conflict versions failed; merged again next time: \(error.restoreKitCode, privacy: .public)"
            )
        }
        #endif
    }

    /// iCloud conflict versions read for a merge.
    private struct ConflictVersions {
        /// The versions that decoded.
        var states: [State] = []
        /// Whether every version decoded.
        var allDecoded = false
    }
}

// MARK: - Updating a shared file

extension AtomicJSONFileStore {
    /// Changes what the file holds now, for a file that several processes
    /// write: an app and its extension, an audio plugin in two hosts. Reads
    /// the file, applies `change` and writes the result while no other
    /// `update` can come in between, so nobody's change is lost.
    ///
    /// ```swift
    /// let favorites = try await store.update(ifMissing: []) { $0.insert(preset) }
    /// ```
    ///
    /// Describe the change (add this, remove that) instead of assigning a
    /// value you loaded earlier: `change` gets what the file holds at this
    /// moment, so an entry somebody else removed stays removed.
    ///
    /// On Apple platforms this is one coordinated write (`NSFileCoordinator`),
    /// elsewhere an exclusive `flock` on the file name plus `.lock`, which
    /// stays beside the file. Either only holds off writers that take part:
    /// `save(_:)` replaces the file without waiting.
    ///
    /// Nothing is written when this throws. A file that cannot be read is left
    /// as it is. One that does not decode is set aside (`keepsUndecodableCopy`)
    /// and the decoding error thrown; the next `update` then starts from
    /// `initial`. Failures are logged (category `Store`).
    ///
    /// - Parameters:
    ///   - initial: what `change` gets while there is no file.
    ///   - limit: how long to wait for another writer before throwing
    ///     `FileBusyError`. `change` itself is not limited.
    ///   - change: changes the state; keep it short, others wait for it.
    /// - Returns: what was written.
    /// - Since: 1.9.0
    @discardableResult
    public func update(
        ifMissing initial: State,
        waitingAtMost limit: Duration = .seconds(2),
        _ change: @Sendable (inout State) throws -> Void
    ) throws -> State {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return try exclusively(waitingAtMost: limit) { url in
                var state: State
                switch self.load() {
                case .loaded(let saved): state = saved
                case .missing: state = initial
                case .unreadable(let error), .undecodable(let error): throw error
                }
                try change(&state)
                try self.encoder.encode(state).write(to: url, options: .atomic)
                self.remember(state, at: url)
                return state
            }
        } catch {
            RestoreKitLog.store.error(
                "Updating \(self.fileURL.lastPathComponent, privacy: .private) failed: \(error.restoreKitCode, privacy: .public) – \(String(describing: error), privacy: .private)"
            )
            throw error
        }
    }

    /// Runs `body` while no other `update` of the file runs, in this process
    /// or another; throws `FileBusyError` after waiting `limit`.
    private func exclusively<T>(waitingAtMost limit: Duration, _ body: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        // Cancelling ends only the wait; a `body` already running goes on.
        // A dispatch queue, not a task: the wait below blocks this thread.
        let timeout = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit.seconds, execute: timeout)
        defer { timeout.cancel() }
        var coordinationError: NSError?
        var outcome: Result<T, any Error>?
        coordinator.coordinate(writingItemAt: fileURL, options: .forMerging, error: &coordinationError) { url in
            outcome = Result { try body(url) }
        }
        if let outcome { return try outcome.get() }
        if let coordinationError {
            throw coordinationError.code == NSUserCancelledError ? FileBusyError() : coordinationError
        }
        throw CocoaError(.fileWriteUnknown)
        #elseif canImport(Glibc) || canImport(Musl) || canImport(Android)
        let lock = open(fileURL.path + ".lock", O_CREAT | O_RDWR, 0o666)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) } // releases the lock, as the end of the process would
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit)
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard clock.now < deadline else { throw FileBusyError() }
            usleep(1_000)
        }
        return try body(fileURL)
        #else
        RestoreKitLog.store.notice("No file locking on this platform; other processes are not held off")
        return try body(fileURL)
        #endif
    }
}

extension Duration {
    /// The duration in seconds, for APIs that take a `TimeInterval`.
    fileprivate var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
