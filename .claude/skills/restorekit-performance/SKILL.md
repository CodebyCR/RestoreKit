---
name: restorekit-performance
description: Measure and improve RestoreKit's performance — run the XCTest performance suite in release, compare against a baseline, and apply the package's ownership rules (consuming/borrowing, swap-moves) when changing hot paths. Use when touching HistoryRing, RestorableStateMachine, PersistedHistory or AtomicJSONFileStore, when adding a performance test, or when asked whether a change made RestoreKit faster or slower.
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

Reference (Apple Silicon, Swift 6.4, release), after the 1.2.0 ownership and `@inlinable` work:

| Test | Time | Instructions |
|---|---|---|
| `testApplyUndoRedo` | ≈1.6 ms | ≈39 M (1.1.0: ≈346 M) |
| `testPersistedHistoryRoundTrip` | ≈0.7 ms | ≈18 M (1.1.0: ≈183 M) |
| `testStackPushBeyondCapacity` | ≈3.2 ms | ≈79 M |
| `testStackPushBeyondLargeCapacity` | ≈4.7 ms | ≈123 M |
| `testStackInitFromElementsWithinCapacity` | ≈0.3 ms | ≈9 M |
| `testStoreSaveAndLoad` | ≈70 ms | ≈1.77 G |

`StateMachineRestorablePerformanceTests` (1.4.0) runs the `testPersistedHistoryRoundTrip` workload
through `Restorable`:

| Test | Instructions |
|---|---|
| `testDefaultRoundTrip` / `…ThroughGeneric` (`StateMachineRestorable`) | ≈17.7 M |
| `testHandWrittenConsumingRoundTrip` | ≈17.7 M |
| `testHandWrittenRoundTrip` / `…ThroughGeneric` (borrowed parameter) | ≈25 M |

The first two must stay at `testPersistedHistoryRoundTrip`'s level: if the default drifts to ≈25 M,
the `consuming` move through `Restorable.restore(from:)` was lost.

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

## Generic code across the module boundary

A generic function from another module is **not specialized** for the client's `State` unless its
body is visible to the client: then every copy, move and destroy of a `State` is a runtime
value-witness call through type metadata. Cross-module optimization does not cover this (checked:
only `init` and the `elements` getter were specialized before). So:

- Hot paths are `@inlinable` (`HistoryRing`, `RestorableStateMachine` except `init`,
  `PersistedHistory.init`). What they touch is `@usableFromInline internal` — `timeline` and the
  ring's `storage`, `head`, `count`, `cursor`; the public `current` is a get-only `@inlinable`
  view of `timeline.current`.
- Inlinable code may only use `public` / `@usableFromInline` declarations; keep those internals out
  of the public API and out of the README.
- Don't make the store or controller inlinable: JSON/file I/O and a few calls per session
  dominate, and inlining would pin their internals.
- Verify after changing a hot path: build release with tests, then
  `nm <test binary> | swift demangle | grep specialized`, and
  `otool -tV <test binary> | swift demangle` to confirm the test functions no longer `bl` into
  the generic `push`/`apply`/…. The test binary is
  `.build/out/Products/Release/RestoreKitPerformanceTests.xctest/Contents/MacOS/RestoreKitPerformanceTests`.

## Ownership rules for hot paths

Copies that remain after specialization still cost retains for every reference-counted field. So:

- **Parameters that are stored go `consuming`** (`push(_:)`, `apply(_:)`, `restore(from:)`,
  `setCurrentWithoutHistory(_:)`, `HistoryRing.init(current:undo:redo:capacity:)`). The caller's last use
  moves in for free; a caller that keeps using its value pays exactly the one copy it needs.
  Initializer parameters are already consuming by default.
- **Parameters that are only read stay borrowed** (the default for functions; write `borrowing`
  only where it documents intent).
- **Move out of stored properties with `swap`**, never "copy, then overwrite": `consume` doesn't
  work on stored properties; `swap` does.
- **Move arrays out of a consumed struct** with a take-helper (`swap` with an empty array), so the
  buffer stays uniquely referenced and can be trimmed in place (see
  `RestorableStateMachine.take(_:)`).
- A full `HistoryRing` overwrites its oldest slot and moves `head`: `apply` is O(1) at any
  capacity, nothing is shifted, and storage never grows past `slotCount` (`capacity + 1`). Storage
  is not reserved up front; it grows with use.
- Changing a parameter to `consuming` is source-compatible for callers; it is still an API detail
  — mention it in the release notes.

Value semantics must survive every move: a caller's copy must be untouched after a consuming call
(`restoreLeavesCallersHistoryIntact` tests exactly that). Run `swift test` after any change.

## Known next step

`push` on a full stack is O(capacity) (`removeFirst`). For long histories, a ring buffer would make
it O(1); `testStackPushBeyondLargeCapacity` is the test that would show it.
