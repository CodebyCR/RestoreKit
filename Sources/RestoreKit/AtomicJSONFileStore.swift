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
    public func save(_ state: State) throws {
        let data = try encoder.encode(state)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: tempURL, options: .atomic)

        if FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: fileURL)
        }
    }

    /// Loads the previously saved state, if any.
    public func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .missing
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let state = try decoder.decode(State.self, from: data)
            return .loaded(state)
        } catch {
            return .corrupted(error)
        }
    }

    /// Removes the saved file, if any. Not an error if there is nothing to
    /// remove.
    public func delete() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}
