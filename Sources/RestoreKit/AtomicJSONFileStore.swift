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

    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        fileURL: URL,
        encoder: JSONEncoder = AtomicJSONFileStore.defaultEncoder(),
        decoder: JSONDecoder = AtomicJSONFileStore.defaultDecoder()
    ) {
        self.fileURL = fileURL
        self.encoder = encoder
        self.decoder = decoder
    }

    public static func defaultEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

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
