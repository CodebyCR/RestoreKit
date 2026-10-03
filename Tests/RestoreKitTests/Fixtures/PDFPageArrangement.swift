// Test-only fixture. RestoreKit itself knows nothing about PDFs — it only
// needs `Codable & Sendable` state. This type stands in for the PDF page
// editor's real Memento snapshot (source file path plus a start/end page
// index per block, in grid order) purely so the tests below exercise
// RestoreKit against a realistic, non-trivial state shape.

struct PDFPageArrangement: Codable, Sendable, Equatable {
    struct Block: Codable, Sendable, Equatable {
        var sourceFilePath: String
        var startPageIndex: Int
        var endPageIndex: Int
    }

    var blocks: [Block]

    static let empty = Self(blocks: [])

    static func fixture(_ label: String, pages: Int = 3) -> Self {
        Self(blocks: [
            Block(sourceFilePath: "/Users/christoph/Documents/\(label).pdf", startPageIndex: 0, endPageIndex: pages - 1)
        ])
    }
}
