public import Foundation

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

    /// Where `load()` sets aside a file that does not decode: the store's
    /// file name plus `.undecodable`. One slot — a later broken file replaces
    /// an earlier one — so it never takes more than one file's worth of space.
    nonisolated public let undecodableCopyURL: URL

    /// - Parameter keepsUndecodableCopy: when `true` (the default), a file
    ///   that does not decode is renamed to `undecodableCopyURL` before the
    ///   next save can overwrite it — for a bug report, a support case or a
    ///   later migration. A rename on the failure path only: nothing is read,
    ///   scanned or cleaned up at launch.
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
}
