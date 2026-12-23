// Test-only fixture. RestoreKit knows nothing about documents — it only
// needs `Codable & Sendable` state. This type stands in for a typical
// Memento snapshot of a page editor (source file path plus a start/end page
// index per block, in display order), so the tests exercise RestoreKit
// against a realistic, non-trivial state shape.

struct PageArrangement: Codable, Sendable, Equatable {
    struct Block: Codable, Sendable, Equatable {
        var sourceFilePath: String
        var startPageIndex: Int
        var endPageIndex: Int
    }

    var blocks: [Block]

    static let empty = Self(blocks: [])

    static func fixture(_ label: String, pages: Int = 3) -> Self {
        Self(blocks: [
            Block(sourceFilePath: "/Documents/\(label).document", startPageIndex: 0, endPageIndex: pages - 1)
        ])
    }
}
