import Foundation

/// Conform to `Restorable` to let a `RestorableController` drive your
/// undo/redo state machine through the app's scene lifecycle.
///
/// You decide what counts as "the state to persist" — usually
/// `stateMachine.persistedHistory()` — and what happens when a previously
/// saved state comes back, usually `stateMachine.restore(from:)`. A typical
/// adopter is a thin forward:
///
/// ```swift
/// @MainActor
/// final class PDFGridViewModel: Restorable {
///     let stateMachine: RestorableStateMachine<PDFPageArrangement>
///
///     init(initial: PDFPageArrangement) {
///         stateMachine = RestorableStateMachine(initial: initial, stackCapacity: 10)
///     }
///
///     func snapshotForPersistence() -> PersistedHistory<PDFPageArrangement> {
///         stateMachine.persistedHistory()
///     }
///
///     func restore(from history: PersistedHistory<PDFPageArrangement>) {
///         stateMachine.restore(from: history)
///     }
/// }
/// ```
@MainActor
public protocol Restorable: AnyObject {
    associatedtype State: Codable & Sendable

    /// Called right before the state gets written to disk, e.g. when the
    /// scene is about to leave `.active`. Return what should be persisted.
    func snapshotForPersistence() -> PersistedHistory<State>

    /// Called after a previously persisted state was loaded from disk, e.g.
    /// when the scene becomes `.active` again.
    func restore(from history: PersistedHistory<State>)
}
