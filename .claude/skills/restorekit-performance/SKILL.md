---
name: restorekit-performance
description: Measure and improve RestoreKit's performance — run the XCTest performance suite in release, compare against a baseline, and apply the package's ownership rules (consuming/borrowing, swap-moves) when changing hot paths. Use when touching HistoryRing, RestorableStateMachine, PersistedHistory, StateSlots, ChangeStamps, PersistenceFiles or AtomicJSONFileStore, when adding a performance test, or when asked whether a change made RestoreKit faster or slower.
---

# RestoreKit performance

## Run the suite

Only optimized numbers mean anything. The suite uses the public API only (no `@testable`), so it
builds in release:

```bash
swift test -c release --filter RestoreKitPerformanceTests
```

Each test reports clock time, CPU time and cycles, **instructions retired**, and memory, over 5
iterations. Compare **instructions retired** first. It is far more stable than wall time (about
0.1 % against several % deviation), and it is the right signal for copy and ARC changes. Wall time
matters for the store, launch and controller tests, which are dominated by JSON and the file system.

A plain `swift test` also runs the suite, in debug. That checks it still passes, not how fast it is.
The suite builds only where Apple's XCTest is (`XCTMetric`), not on Linux or Android.

## Compare before/after

1. On the base commit, run the suite and keep the averages. In Xcode you can set baselines instead:
   open `Package.swift`, run a test, click the gutter diamond → Set Baseline.
2. Apply the change, run again, and compare per test. Treat instruction changes under 2 % as noise.
3. Put the table in the PR description, and add a row for each release to the wiki page
   *Performance*.

To find which commit changed a number, measure tags or commits in worktrees under the scratchpad:
`git worktree add --detach <dir> <tag>`, then
`swift test -c release --filter <test>` in each. Remove the worktrees afterwards.

## Reference (1.8.0, Apple Silicon, Swift 6.4, release)

Measured again for 1.9.0: every test within 1 % of these numbers.

| Test | What it measures | Time | Instructions |
|---|---|---|---|
| `testApplyUndoRedo` | apply / undo / redo | ≈1 ms | ≈32 M |
| `testApplyBeyondCapacity` | apply on a full ring, capacity 10 | ≈5 ms | ≈110 M |
| `testApplyBeyondLargeCapacity` | the same at capacity 10 000 | ≈5 ms | ≈110 M |
| `testRestoreWithinCapacity` | `restore(from:)` of a history that fits | ≈23 ms | ≈436 M |
| `testPersistedHistoryRoundTrip` | `persistedHistory()` + `restore(from:)`, 20 000× | ≈38 ms | ≈718 M |
| `testStoreSaveAndLoad` | encode + atomic write + read + decode | ≈79 ms | ≈1.85 G |
| `testLaunchEager` | decode + restore, 50 checkpoints decoded | ≈75 ms | ≈1.76 G |
| `testLaunchOnDemand` | the same, checkpoints left encoded | ≈23 ms | ≈570 M |
| `testControllerSave` | 10 controller saves of 4 live slots: snapshot, change stamps, merge, write | ≈46 ms | ≈920 M |

The two `testApplyBeyond…` tests must stay equal: the ring drops its oldest entry in O(1) at any
capacity. Since 1.8.0 `apply`, `undo` and `redo` also check for a waiting settling run
(`hasSettlingRun`), ≈3.5 % in `testApplyUndoRedo` without a measurable change in time. `testLaunchOnDemand` against `testLaunchEager` is what `.onDemand` loading saves.

`StateMachineRestorablePerformanceTests` runs the round-trip workload through `Restorable`:

| Test | Instructions |
|---|---|
| `testDefaultRoundTrip` / `…ThroughGeneric` (`StateMachineRestorable`) | ≈718 M |
| `testHandWrittenConsumingRoundTrip` | ≈718 M |
| `testHandWrittenRoundTrip` / `…ThroughGeneric` (borrowed parameter) | ≈954 M |

The first two must stay at `testPersistedHistoryRoundTrip`'s level. If the default drifts towards the
borrowed number, the `consuming` move through `Restorable.restore(from:)` was lost.

### Expected: the round trip copies since 1.5.0

Until 1.4.0, `testPersistedHistoryRoundTrip` was ≈18 M. The undo stacks were arrays, so
`persistedHistory()` and `restore(from:)` handed them over by copy-on-write without touching a
single state. Since the ring buffer (6dd3727, 1.5.0) both directions copy every state, and the test
sits at ≈713 M (≈436 M for `testRestoreWithinCapacity`). **That is expected, not a regression to
chase** (#30, closed as not planned):

- The cost is the per-element retain/release, not the copy loop. Copying contiguous ranges of
  `storage` and `reserveCapacity` in the ring's init were tried and gained nothing (713 M → 729 M).
- One round trip of a 200-step history is ≈70 k instructions; one save + load of it is ≈180 M
  (`testStoreSaveAndLoad`), so ≈0.04 % of a real save.
- The only way back to O(1) would be `PersistedHistory` holding the ring and computing
  `undoStack`/`redoStack` on access: a change to a public type that makes every mutation of those
  arrays O(n). Don't, and don't give up the ring: it is what makes `apply` on a full ring O(1).

## Adding a performance test

- Put it in `Tests/RestoreKitPerformanceTests/` and use only public API.
- Build inputs **outside** `measure { }` (`BenchmarkState.pool(_:)`), so the block times RestoreKit.
- Do a fixed amount of work and assert on the result, so the optimizer can't drop it.
- Put `@MainActor` on tests that touch `RestorableStateMachine` or `StateSlots`.
- Async calls (store, controller) go inside the block through a named
  `Task(name:priority: .userInitiated)` (or `Task.detached`, for the store) plus an `expectation` and `wait(for:)`. A lower priority
  can land on efficiency cores and skew the numbers.
- Keep these tests **synchronous**. `wait(for:)` inside an `async` `@MainActor` test deadlocks,
  because the task it waits for needs the main actor.
- No `try?`: clean up with `addTeardownBlock { try … }`, so a failed cleanup is reported.
- `BenchmarkState` is deliberately ARC-heavy (a `String` and two arrays). Keep that: it is what
  makes copy regressions visible.

## Generic code across the module boundary

A generic function from another module is **not specialized** for the client's `State` unless its
body is visible to the client. Without that, every copy, move and destroy of a `State` is a runtime
value-witness call through type metadata. Cross-module optimization does not cover this. So:

- Hot paths are `@inlinable`: `HistoryRing`, `RestorableStateMachine` (apply, undo, redo,
  `persistedHistory`, `restore(from:)`, init), `PersistedHistory.init`, and the
  `StateMachineRestorable` defaults.
- What they touch is `@usableFromInline internal`, for example `timeline`, the ring's `storage`,
  `head`, `count`, `cursor`, and `keptStorage`. The public `current` is a get-only `@inlinable` view.
- Inlinable code may only use `public` or `@usableFromInline` declarations. Keep those internals
  out of the public API and out of the README.
- Don't make the store, the controller, `PersistenceCore`, `PersistenceFiles` or `ChangeStamps`
  inlinable. JSON, file I/O and a few calls per session dominate them, and inlining would pin their
  internals.
- Verify after changing a hot path:
  1. Build release with tests.
  2. Run `nm <test binary> | swift demangle | grep specialized`.
  3. Run `otool -tV <test binary> | swift demangle` to confirm the test functions no longer `bl`
     into the generic `apply`/`undo`/….

  The test binary is
  `.build/out/Products/Release/RestoreKitPerformanceTests.xctest/Contents/MacOS/RestoreKitPerformanceTests`.

## The save path (since 1.7.0)

Every controller save does three things before the atomic write:

- It takes the snapshot.
- It decides per slot whether `changedAt` moves (`ChangeStamps`).
- It merges with what is on disk (`PersistenceFiles`, inside a coordinated write on Darwin).

Keep it cheap:

- **Change detection:**
  - States that are `Equatable` (and have no kept states) are compared by value.
  - Other states are compared as JSON with sorted keys.
  - Slots still encoded are compared by their bytes.
  - Comparing everything as JSON made a save about three times slower: ≈12.6 ms, against
    ≈4.2 ms in 1.6.0 and ≈4.4 ms with the `Equatable` path. Don't remove that path.
- **No re-reading:** `lastKnown` (the last state and the file's modification date) skips reading
  the file again while nobody else wrote it. A change there makes every save decode the whole file.
- **Dormant slots:** they stay `Entry.encoded` through save and merge. Decoding them to compare or
  merge would undo what `.onDemand` loading saves at launch.

`testControllerSave` covers this path. Compare its wall time too, since most of it is I/O.

## Ownership rules for hot paths

Copies that remain after specialization still cost a retain for every reference-counted field. So:

- **Parameters that are stored go `consuming`:** `apply(_:)`, `restore(from:)`,
  `setCurrentWithoutHistory(_:)`, `HistoryRing.apply(_:)` and
  `HistoryRing.init(current:undo:redo:capacity:)`. The caller's last use moves in for free. A
  caller that keeps using its value pays exactly the one copy it needs. Initializer parameters are
  already consuming by default.
- **Parameters that are only read stay borrowed.** That is the default for functions. Write
  `borrowing` only where it documents intent.
- **Move out of stored properties with `swap`**, never "copy, then overwrite". `consume` doesn't
  work on stored properties; `swap` does.
- **Move arrays out of a consumed struct** with a take helper (`swap` with an empty array), so the
  buffer stays uniquely referenced and can be trimmed in place. See
  `RestorableStateMachine.take(_:)`.
- **Ring behaviour:**
  - A full `HistoryRing` overwrites its oldest slot and moves `head`, so `apply` is O(1) at any
    capacity and nothing is shifted.
  - Storage never grows past `slotCount` (`capacity + 1`).
  - Storage is not reserved up front; it grows with use.
- Changing a parameter to `consuming` is source-compatible for callers. It is still an API detail,
  so mention it in the release notes.

Value semantics must survive every move: a caller's copy must be untouched after a consuming call
(`restoreLeavesCallersHistoryIntact` tests exactly that). Run `swift test` after any change.
