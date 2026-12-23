import RestoreKit

/// Test-only stand-in for an app's grid view model: it forwards `Restorable` straight into a `RestorableStateMachine`,
/// which is the shape a real adopter is expected to take.
@MainActor
final class FixtureGridViewModel: Restorable {
    let stateMachine: RestorableStateMachine<PageArrangement>

    init(initial: PageArrangement = .empty, capacity: Int = 10) {
        stateMachine = RestorableStateMachine(initial: initial, capacity: capacity)
    }

    func snapshotForPersistence() -> PersistedHistory<PageArrangement> {
        stateMachine.persistedHistory()
    }

    func restore(from history: PersistedHistory<PageArrangement>) {
        stateMachine.restore(from: history)
    }
}
