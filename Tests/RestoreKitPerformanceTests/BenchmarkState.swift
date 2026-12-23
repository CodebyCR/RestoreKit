import Foundation

/// A deliberately "ARC-heavy" state for the performance tests: three
/// reference-counted buffers (a `String` and two arrays), so every copy of a
/// `BenchmarkState` costs three retains and every drop three releases. That is
/// the shape where moving a value instead of copying it shows up in the
/// numbers — and roughly the shape a real Memento snapshot has (a title, some
/// tags, a list of blocks).
struct BenchmarkState: Codable, Sendable, Equatable {
    struct Block: Codable, Sendable, Equatable {
        var path: String
        var start: Int
        var end: Int
    }

    var title: String
    var tags: [String]
    var blocks: [Block]

    /// `index` makes every state distinct, so nothing gets deduplicated and
    /// the JSON is not trivially compressible.
    static func make(_ index: Int, blocks count: Int = 8) -> Self {
        Self(
            title: "Arrangement number \(index), long enough to live on the heap",
            tags: ["tag-\(index % 7)", "tag-\(index % 11)", "tag-\(index % 13)"],
            blocks: (0..<count).map { block in
                Block(path: "/Documents/Scans/document-\(index)-\(block).document", start: block, end: block + 3)
            }
        )
    }

    /// Prebuilt states, so the measured blocks time RestoreKit and not the
    /// string formatting above.
    static func pool(_ count: Int, blocks: Int = 8) -> [Self] {
        (0..<count).map { make($0, blocks: blocks) }
    }
}
