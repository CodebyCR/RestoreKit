import Foundation

#if canImport(os)
import os

/// On Apple platforms the unified log's own `Logger`.
typealias RestoreKitLogger = Logger
#endif

/// RestoreKit's log, subsystem `RestoreKit`. On Apple platforms this is the
/// unified log — filter in Console or Instruments with `subsystem:RestoreKit`.
/// Elsewhere (Linux, Android, Windows) the lines go to standard error through
/// `RestoreKitLogger`, which accepts the same call syntax, so no call site
/// needs an `#if`.
///
/// - `Store` — file operations: a save or delete that failed, a file that
///   could not be read or decoded (with the underlying error).
/// - `Controller` — what a `RestorableController` decided: restored, started
///   fresh (and why), suspended saving, skipped a save.
/// - `History` — checkpoints, snapshots and slots: a refused checkpoint, a
///   part kept encoded at launch that did not decode when it was needed.
///
/// Nothing in the package fails silently: every error is either thrown,
/// returned as a value (`LoadResult`, `RestoreDecision`), kept in
/// `RestorableController.lastError` — and logged here.
///
/// Error domain and code are logged publicly; the full description (which can
/// contain file paths with the user's name) and file names stay private.
enum RestoreKitLog {
    static let subsystem = "RestoreKit"
    static let store = RestoreKitLogger(subsystem: subsystem, category: "Store")
    static let controller = RestoreKitLogger(subsystem: subsystem, category: "Controller")
    static let history = RestoreKitLogger(subsystem: subsystem, category: "History")
}

extension Error {
    /// `"<domain> <code>"`: enough to tell errors apart without leaking
    /// anything personal, so it can be logged `.public`.
    var restoreKitCode: String {
        let error = self as NSError
        return "\(error.domain) \(error.code)"
    }
}

#if !canImport(os)

/// Stand-in for `os.Logger` where the unified log does not exist. Same
/// initializer, same level methods, same `privacy:` interpolation, so the
/// call sites compile unchanged on every platform.
///
/// Values marked `.private` (the default, as in the unified log) are written
/// as `<private>` unless the package is built in debug configuration.
///
/// Android: standard error does not reach logcat by default. Redirect it in
/// the app, or replace `write(_:_:)` with `__android_log_write`.
struct RestoreKitLogger: Sendable {
    let subsystem: String
    let category: String

    func debug(_ message: RestoreKitLogMessage) {
        #if DEBUG
        write("debug", message)
        #endif
    }

    func info(_ message: RestoreKitLogMessage) { write("info", message) }
    func notice(_ message: RestoreKitLogMessage) { write("notice", message) }
    func error(_ message: RestoreKitLogMessage) { write("error", message) }

    private func write(_ level: String, _ message: RestoreKitLogMessage) {
        let line = "[\(subsystem):\(category)] \(level): \(message.text)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}

/// The `privacy:` argument of a log interpolation, as in `OSLogPrivacy`.
enum RestoreKitLogPrivacy: Sendable {
    case `public`
    case `private`
}

/// A log line built by string interpolation, as `OSLogMessage` is.
struct RestoreKitLogMessage: ExpressibleByStringInterpolation, Sendable {
    let text: String

    init(stringLiteral value: String) {
        text = value
    }

    init(stringInterpolation: StringInterpolation) {
        text = stringInterpolation.text
    }

    struct StringInterpolation: StringInterpolationProtocol {
        var text = ""

        init(literalCapacity: Int, interpolationCount: Int) {
            text.reserveCapacity(literalCapacity + interpolationCount * 16)
        }

        mutating func appendLiteral(_ literal: String) {
            text += literal
        }

        mutating func appendInterpolation(
            _ value: some CustomStringConvertible,
            privacy: RestoreKitLogPrivacy = .private
        ) {
            #if DEBUG
            text += value.description
            #else
            text += privacy == .public ? value.description : "<private>"
            #endif
        }
    }
}

#endif
