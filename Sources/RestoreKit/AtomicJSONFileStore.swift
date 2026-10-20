import Foundation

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
        /// A file exists but could not be decoded. Callers typically treat
        /// this the same as `.missing` (start fresh) rather than crashing.
        case corrupted(any Error)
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
    public func save(_ state: State) throws {
        let data = try encoder.encode(state)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }

    /// Loads the previously saved state, if any.
    ///
    /// Reads first and lets the read say the file is missing, rather than
    /// asking `fileExists` (see `save(_:)`): a wrong "absent" here meant no
    /// restore at launch and the saved workspace overwritten by the next
    /// change (#138).
    public func load() -> LoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch  where Self.isMissingFile(error) {
            return .missing
        } catch {
            return .corrupted(error)
        }
        do {
            return .loaded(try decoder.decode(State.self, from: data))
        } catch {
            return .corrupted(error)
        }
    }

    /// Removes the saved file, if any. Not an error if there is nothing to
    /// remove.
    public func delete() throws {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch  where Self.isMissingFile(error) {
            return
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
