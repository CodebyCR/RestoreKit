import Foundation

/// What a launch does with what the store found — restore, start fresh, or start fresh and
/// leave the file alone. See `RestoreStrategy`.
public enum RestoreDecision<State: Sendable>: Sendable {
    /// A saved state to bring back. Saving goes on as usual.
    case restore(State)
    /// Nothing usable was saved — no file yet, or one that does not decode. Start from
    /// scratch, and let the next save write the file.
    case startFresh
    /// A file is there but could not be read. It is most likely intact and only inaccessible
    /// right now — a file the OS does not hand over while the device is locked, say — so start
    /// from scratch for this launch and do **not** save: the next save would write over it,
    /// and the state it holds would be gone for good. The error says why the read failed.
    case startFreshWithoutSaving(any Error)
}

/// Turns the store's `LoadResult` into a `RestoreDecision`.
///
/// The stance is **set and forget**: an app wires persistence up once, at launch, and then never
/// thinks about the file again — not about a first launch, not about a file that a crash or an
/// older version left undecodable, not about one the OS would not hand over this time. Every one
/// of those is decided here, in one place, instead of in each app's restore code where it is
/// easy to get one case wrong: treating "could not read" like "nothing there" is what makes the
/// next save overwrite a perfectly good file.
///
/// `setAndForget` is that strategy. A strategy is a value, so an app that needs a different
/// answer for one case — a prompt before starting fresh, say — makes its own and keeps the
/// rest.
public struct RestoreStrategy<State: Codable & Sendable>: Sendable {
    /// Turns what the store found into what to do.
    public let decide: @Sendable (AtomicJSONFileStore<State>.LoadResult) -> RestoreDecision<State>

    /// A strategy that decides with `decide`. Start from `setAndForget.decide` and change only the case you need.
    public init(decide: @escaping @Sendable (AtomicJSONFileStore<State>.LoadResult) -> RestoreDecision<State>) {
        self.decide = decide
    }

    /// Restore what loaded; start fresh when nothing is saved or the file does not decode;
    /// start fresh **without saving** when the file is there but could not be read.
    public static var setAndForget: Self {
        Self { result in
            switch result {
            case .loaded(let state):
                .restore(state)
            case .missing, .undecodable:
                .startFresh
            case .unreadable(let error):
                .startFreshWithoutSaving(error)
            }
        }
    }
}

/// Loading through a strategy.
extension AtomicJSONFileStore {
    /// `load()`, decided by `strategy` — the usual call at launch.
    public func load(using strategy: RestoreStrategy<State>) -> RestoreDecision<State> {
        strategy.decide(load())
    }
}
