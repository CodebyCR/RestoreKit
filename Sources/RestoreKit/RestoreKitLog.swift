import Foundation
import OSLog

/// RestoreKit's unified log, subsystem `RestoreKit`. Filter in Console or
/// Instruments with `subsystem:RestoreKit`:
///
/// - `Store` — file operations: a save or delete that failed, a file that
///   could not be read or decoded (with the underlying error).
/// - `Controller` — what a `RestorableController` decided: restored, started
///   fresh (and why), suspended saving, skipped a save.
///
/// Nothing in the package fails silently: every error is either thrown,
/// returned as a value (`LoadResult`, `RestoreDecision`), kept in
/// `RestorableController.lastError` — and logged here.
///
/// Error domain and code are logged publicly; the full description (which can
/// contain file paths with the user's name) and file names stay private.
enum RestoreKitLog {
    static let subsystem = "RestoreKit"
    static let store = Logger(subsystem: subsystem, category: "Store")
    static let controller = Logger(subsystem: subsystem, category: "Controller")
}

extension Error {
    /// `"<domain> <code>"`: enough to tell errors apart without leaking
    /// anything personal, so it can be logged `.public`.
    var restoreKitCode: String {
        let error = self as NSError
        return "\(error.domain) \(error.code)"
    }
}
