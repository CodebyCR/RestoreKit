import Foundation

/// Gives every slot the time it last changed (`PersistedHistory.changedAt`),
/// for merging slot by slot.
///
/// A save hands over every slot, changed or not, so the time of the save says
/// nothing about a single slot. Instead each slot is compared with what was
/// last saved or restored: its `changedAt` moves to now only if its content
/// differs. An `Equatable` state is compared as values; any other as JSON
/// without `savedAt` and `changedAt`, with sorted keys. A slot still encoded
/// from the file is compared by its bytes, without decoding it.
///
/// A state whose JSON is not stable — a `Set`, whose order can differ between
/// two equal values — may count as changed although it is not. It then only
/// gets a newer date than it deserves; nothing is lost in this process.
struct ChangeStamps<State: Codable & Sendable> {
    /// What the next save compares with, slot by slot.
    private var baseline: [Slot] = []
    /// Whether a baseline was set; before that, every slot counts as changed.
    private var hasBaseline = false

    /// One slot of the baseline.
    private struct Slot {
        /// The slot as it was saved or restored.
        var entry: PersistedSlots<State>.Entry
        /// Its content as compared, worked out on first need.
        var fingerprint: Data?
    }

    /// Takes `value` as what the next save compares with.
    mutating func adopt<Value: PersistedValue>(_ value: Value) where Value.State == State {
        guard let slots = value.asSlots else { return }
        hasBaseline = true
        baseline = slots.entries.map { Slot(entry: $0) }
    }

    /// `value` with each slot's `changedAt` set: kept where the slot is as in
    /// the baseline, now where it differs. Without a baseline — a controller
    /// that saves without restoring first — every slot is stamped now: this
    /// process's state is the one to keep, as before merging existed.
    mutating func stamp<Value: PersistedValue>(_ value: Value, now: Date) -> Value where Value.State == State {
        guard var slots = value.asSlots else { return value }
        for index in 0..<slots.count {
            let date = changedAt(of: slots.entries[index], at: index, now: ChangeTime.rounded(now))
            slots = slots.settingChangedAt(date, at: index)
        }
        do {
            return try Value(slots: slots) ?? value
        } catch {
            RestoreKitLog.controller.error(
                "Stamped state does not convert back; saving it unstamped: \(error.restoreKitCode, privacy: .public)"
            )
            return value
        }
    }

    /// The `changedAt` slot `index` gets in this save.
    private mutating func changedAt(of entry: PersistedSlots<State>.Entry, at index: Int, now: Date) -> Date? {
        guard hasBaseline else { return now }
        // A slot the baseline doesn't have: never saved, so not known to differ.
        guard index < baseline.count else { return entry.changedAt }
        let before = baseline[index].entry
        if case .encoded(let new, _) = entry, case .encoded(let old, _) = before, new == old {
            return before.changedAt
        }
        if case .decoded(let new) = entry, case .decoded(let old) = before {
            switch Self.compareValues(new, old) {
            case .same: return before.changedAt
            case .different: return now
            case .unknown: break
            }
        }
        guard let fingerprint = Self.fingerprint(of: entry) else {
            // Not decodable: passed on as it was, so not changed here.
            return entry.changedAt
        }
        if baseline[index].fingerprint == nil {
            baseline[index].fingerprint = Self.fingerprint(of: before)
        }
        return fingerprint == baseline[index].fingerprint ? before.changedAt : now
    }

    /// Whether two histories hold the same states, compared as values: only
    /// for an `Equatable` state and without kept states on either side; else
    /// `.unknown`, and the JSON decides. Far cheaper than encoding both.
    private static func compareValues(_ new: PersistedHistory<State>, _ old: PersistedHistory<State>) -> Comparison {
        guard State.self is any Equatable.Type,
            case .decoded(let newKept) = new.keptStorage, newKept.isEmpty,
            case .decoded(let oldKept) = old.keptStorage, oldKept.isEmpty
        else { return .unknown }
        let same =
            isEqual(new.current, old.current) && isEqual(new.undoStack, old.undoStack)
            && isEqual(new.redoStack, old.redoStack)
        return same ? .same : .different
    }

    /// The outcome of `compareValues`.
    private enum Comparison {
        case same, different, unknown
    }

    /// `==` for an `Equatable` value; `false` for any other.
    private static func isEqual(_ value: Any, _ other: Any) -> Bool {
        guard let value = value as? any Equatable else { return false }
        return isEqual(value, to: other)
    }

    /// `==` with the type opened.
    private static func isEqual<Value: Equatable>(_ value: Value, to other: Any) -> Bool {
        value == other as? Value
    }

    /// A slot's content as compared: its history as JSON without the dates,
    /// with kept states plain and keys sorted. `nil` if it does not decode or
    /// encode, which is logged.
    private static func fingerprint(of entry: PersistedSlots<State>.Entry) -> Data? {
        do {
            var history: PersistedHistory<State>
            switch entry {
            case .decoded(let decoded):
                history = decoded
            case .encoded(let data, _):
                history = try DeferredCoding.decode(PersistedHistory<State>.self, from: data)
            }
            history.savedAt = Date(timeIntervalSinceReferenceDate: 0)
            history.changedAt = nil
            history.loading = .eager
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(history)
        } catch {
            RestoreKitLog.controller.error(
                "A slot does not compare; its change time stays as it was: \(error.restoreKitCode, privacy: .public)"
            )
            return nil
        }
    }
}

/// How `changedAt` is written: an ISO 8601 string with milliseconds, whatever
/// date strategy the coder uses. Merging compares these dates, and the
/// default ISO 8601 strategy drops the fraction — a slot changed later in the
/// same second would then look older than one written before it.
enum ChangeTime {
    /// The format on disk.
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// `date` cut to what the file keeps (milliseconds), so a date in memory
    /// equals the same date read back.
    static func rounded(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000)
    }

    /// Writes `date`, if there is one.
    static func encode<Key: CodingKey>(
        _ date: Date?,
        forKey key: Key,
        in container: inout KeyedEncodingContainer<Key>
    ) throws {
        guard let date else { return }
        try container.encode(format.format(date), forKey: key)
    }

    /// Reads a date written by `encode`, `nil` if there is none.
    static func decode<Key: CodingKey>(forKey key: Key, in container: KeyedDecodingContainer<Key>) throws -> Date? {
        guard let text = try container.decodeIfPresent(String.self, forKey: key) else { return nil }
        do {
            return try format.parse(text)
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: container,
                debugDescription: "changedAt is not an ISO 8601 date: \(text)"
            )
        }
    }
}
