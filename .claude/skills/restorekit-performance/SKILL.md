---
name: restorekit-performance
description: Measure and improve RestoreKit's performance — run the XCTest performance suite in release, compare against a baseline, and apply the package's ownership rules (consuming/borrowing, swap-moves) when changing hot paths. Use when touching UndoRedoStack, RestorableStateMachine, PersistedHistory or AtomicJSONFileStore, when adding a performance test, or when asked whether a change made RestoreKit faster or slower.
---

# RestoreKit performance

## Run the suite

Only optimized numbers mean anything, and the suite uses the public API only (no `@testable`), so
it builds in release:

```bash
swift test -c release --filter RestoreKitPerformanceTests
```

Each test reports clock time, CPU time/cycles, **instructions retired** and memory over 5
iterations. Compare **instructions retired** first: it is far more stable than wall time (≈0.1 %
vs. several % deviation) and the right signal for copy/ARC changes. Wall time matters for the store
test, which is dominated by JSON and the file system.

A plain `swift test` also runs the suite (in debug) — that checks it still passes, not how fast.

## Compare before/after

1. On the base commit, run the suite and keep the averages (or set baselines in Xcode: open
   `Package.swift`, run a test, click the gutter diamond → Set Baseline).
2. Apply the change, run again, compare per test. Treat < 2 % instruction changes as noise.
3. Put the table in the PR description.

Reference (Apple Silicon, Swift 6.4, release), after the 1.2.0 ownership work:

| Test | Time | Instructions |
|---|---|---|
| `testApplyUndoRedo` | ≈12 ms | ≈347 M |
| `testPersistedHistoryRoundTrip` | ≈2.6 ms | ≈73 M (was ≈183 M) |
| `testStackPushBeyondCapacity` | ≈3.2 ms | ≈79 M |
| `testStackPushBeyondLargeCapacity` | ≈4.7 ms | ≈123 M |
| `testStackInitFromElementsWithinCapacity` | ≈0.3 ms | ≈9 M |
| `testStoreSaveAndLoad` | ≈70 ms | ≈1.77 G |

## Adding a performance test

- Put it in `Tests/RestoreKitPerformanceTests/`, use only public API.
- Build inputs **outside** `measure { }` (`BenchmarkState.pool(_:)`), so the block times RestoreKit.
- Do a fixed amount of work and assert on the result, so the optimizer can't drop it.
- `@MainActor` on tests that touch `RestorableStateMachine`; async store calls go through a named
  `Task.detached(name:priority: .userInitiated)` + `expectation` + `wait(for:)` inside the block —
  a lower priority can land on efficiency cores and skew the numbers.
- No `try?`: clean up with `addTeardownBlock { try … }`, so a failed cleanup is reported.
- `BenchmarkState` is deliberately ARC-heavy (a `String` and two arrays); keep that, it is what
  makes copy regressions visible.

## Ownership rules for hot paths

The package is generic and, across module boundaries, **not specialized** for the client's
`State`: every copy of a `State` is a runtime value-witness call plus retains. So:

- **Parameters that are stored go `consuming`** (`push(_:)`, `apply(_:)`, `restore(from:)`,
  `setCurrentWithoutHistory(_:)`, `UndoRedoStack.init(capacity:elements:)`). The caller's last use
  moves in for free; a caller that keeps using its value pays exactly the one copy it needs.
  Initializer parameters are already consuming by default.
- **Parameters that are only read stay borrowed** (the default for functions; write `borrowing`
  only where it documents intent).
- **Move out of stored properties with `swap`**, never "copy, then overwrite":
  `swap(&current, &newState); undoStack.push(newState)` moves the old state onto the stack with
  zero copies. `consume` doesn't work on stored properties; `swap` does.
- **Move arrays out of a consumed struct** with a take-helper (`swap` with an empty array), so the
  buffer stays uniquely referenced and can be trimmed in place (see
  `RestorableStateMachine.take(_:)`).
- A full `UndoRedoStack` drops the oldest entry **before** appending, so the buffer never grows past
  `capacity` and never reallocates.
- Changing a parameter to `consuming` is source-compatible for callers; it is still an API detail
  — mention it in the release notes.

Value semantics must survive every move: a caller's copy must be untouched after a consuming call
(`restoreLeavesCallersHistoryIntact` tests exactly that). Run `swift test` after any change.

## Known next step

`push` on a full stack is O(capacity) (`removeFirst`). For long histories, a ring buffer would make
it O(1); `testStackPushBeyondLargeCapacity` is the test that would show it.
