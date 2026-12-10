import RestoreKit

/// Test-only stand-in for something like the PDF page editor's grid view
/// model: it forwards `Restorable` straight into a `RestorableStateMachine`,
/// which is the shape a real adopter is expected to take.
@MainActor
final class FixtureGridViewModel: Restorable {
    let stateMachine: RestorableStateMachine<PDFPageArrangement>

    init(initial: PDFPageArrangement = .empty, capacity: Int = 10) {
        stateMachine = RestorableStateMachine(initial: initial, capacity: capacity)
    }

    func snapshotForPersistence() -> PersistedHistory<PDFPageArrangement> {
        stateMachine.persistedHistory()
    }

    func restore(from history: PersistedHistory<PDFPageArrangement>) {
        stateMachine.restore(from: history)
    }
}
