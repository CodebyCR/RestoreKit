# RestoreKit


 [![Platforms](https://img.shields.io/badge/platforms-iOS%2017%20%7C%20iPadOS%2017%20%7C%20macOS%2014%20%7C%20visionOS-blue)](#requirements)
 <br>
 [![SwiftPM compatible](https://img.shields.io/badge/SwiftPM-compatible-brightgreen?logo=swift&logoColor=white)](#installation)
 [![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://www.swift.org)
 [![License: MIT](https://img.shields.io/badge/license-MIT-lightgrey)](LICENSE)
 <br>
 [![CI](https://github.com/CodebyCR/RestoreKit/actions/workflows/ci.yml/badge.svg)](https://github.com/CodebyCR/RestoreKit/actions/workflows/ci.yml)
 [![Coverage](https://img.shields.io/badge/coverage-84%25-green)](#development)
 [![SwiftLint](https://img.shields.io/badge/lint-SwiftLint-orange)](.swiftlint.yml)
 [![swift-format](https://img.shields.io/badge/format-swift--format-orange)](.swift-format)



A small, app-agnostic Swift package for Memento-style undo/redo with
crash-safe persistence across a SwiftUI scene's background/foreground
cycle. It grew out of the PDF Page Editor project, but has no PDF or
PDFKit dependency at all — any `Codable & Sendable` state works. The PDF
page editor only shows up in this repo's test fixtures, as a realistic
stand-in state shape.

## Installation

Swift Package Manager, in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/CodebyCR/RestoreKit", from: "1.2.0")
],
targets: [
    .target(name: "MyApp", dependencies: ["RestoreKit"])
]
```

In Xcode: File → Add Package Dependencies… → `https://github.com/CodebyCR/RestoreKit`.

## Pieces

- **`UndoRedoStack<State>`** — a bounded LIFO stack (default capacity 10);
  pushing beyond capacity drops the oldest entry.
- **`RestorableStateMachine<State>`** — holds the current state plus an
  undo and a redo stack, and applies the Memento pattern: `apply(_:)`
  snapshots the whole new state rather than an invertible command, so
  there's no way to end up in an inconsistent in-between state.
- **`PersistedHistory<State>`** — current state + both stacks, the unit
  that actually gets written to disk (so undo/redo survives an app
  restart, not only the current arrangement).
- **`AtomicJSONFileStore<State>`** — writes JSON atomically (`.atomic`
  write), so a process killed mid-write never leaves a half-written file
  behind. `load()` returns `.missing`, `.undecodable` or `.unreadable`
  instead of throwing — and keeps the last two apart: a file that does
  not decode has nothing left to lose, a file that could not be *read*
  is most likely intact and only inaccessible right now.
- **`RestoreStrategy<State>`** — turns a `LoadResult` into a
  `RestoreDecision`: `.restore(state)`, `.startFresh`, or
  `.startFreshWithoutSaving(error)`. The stance is **set and forget**:
  wire persistence up once at launch, act on the decision, and never
  think about the file again — a first launch, a file an older version
  left undecodable, a file the OS would not hand over while the device
  was locked are all decided here, in one place. The last one is the one
  apps get wrong on their own: treating "could not read" like "nothing
  there" makes the next save overwrite a perfectly good file.
  `.setAndForget` is the built-in strategy; `store.load(using:)` applies
  one.
- **`Restorable`** — the protocol your view model implements: give back a
  `PersistedHistory` to persist, accept one back to restore. Usually a
  two-line forward into a `RestorableStateMachine`.
- **`RestorableController<Target>`** — wires a `Restorable` target to
  `ScenePhase` changes: saves on `.background`/`.inactive`, restores on
  `.active` through `RestoreStrategy.setAndForget`; after
  `.startFreshWithoutSaving` its `save()` does nothing for the rest of
  the process (`isSavingSuspended`). Both are adjustable in `init`:
  `strategy:` takes an app's own `RestoreStrategy`, and
  `phasesThatTriggerRestore: []` stops restoring on every return to
  `.active` — for state that lives on in memory while the app is in the
  background (a running game), where only the launch should restore:

  ```swift
  let controller = RestorableController(
      target: game,
      fileURL: url,
      strategy: .dropBrokenEntries,        // the app's own strategy
      phasesThatTriggerRestore: [],        // restore once, at launch
      waitsForRestoreBeforeSaving: true    // no save before that restore
  )
  ```

  `waitsForRestoreBeforeSaving` closes the launch race: a save that lands
  before the first `restoreIfAvailable()` has finished would write the
  still-empty state over the file. `hasRestored` tells when it is done.
- **`RestorePhase`** — mirrors `ScenePhase` without importing SwiftUI, so
  the core logic builds and tests without a SwiftUI dependency; a
  `ScenePhase.asRestorePhase` bridge is provided when SwiftUI is
  available.

## Usage sketch

```swift
@MainActor
final class PDFGridViewModel: Restorable {
    let stateMachine: RestorableStateMachine<PDFPageArrangement>

    init(initial: PDFPageArrangement) {
        stateMachine = RestorableStateMachine(initial: initial, stackCapacity: 10)
    }

    func snapshotForPersistence() -> PersistedHistory<PDFPageArrangement> {
        stateMachine.persistedHistory()
    }

    func restore(from history: PersistedHistory<PDFPageArrangement>) {
        stateMachine.restore(from: history)
    }
}

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    let controller: RestorableController<PDFGridViewModel>

    var body: some View {
        ContentView()
            .task(name: "Restore saved state", priority: .userInitiated) { await controller.restoreIfAvailable() }
            .onChange(of: scenePhase) { _, newPhase in
                Task(name: "Handle scene phase", priority: .userInitiated) { await controller.handle(newPhase.asRestorePhase) }
            }
    }
}
```

An app that drives the store itself instead of through the controller
makes the same decision in one `switch`:

```swift
switch await store.load(using: .setAndForget) {
case .restore(let history): viewModel.restore(from: history)
case .startFresh: break
case .startFreshWithoutSaving: isSavingSuspended = true  // and skip every save
}
```

`PDFPageArrangement` itself — file path plus start/end page index per
block, in grid order — lives in the app, not in RestoreKit. Missing
source files, drag-gesture batching, the size guard for very large grids,
and page rotation are all app-level concerns that sit on top of this
package, not inside it.

## Performance

The hot paths of `UndoRedoStack`, `RestorableStateMachine` and
`PersistedHistory.init` are `@inlinable`: the app's module specializes them
for its own `State` instead of calling a generic implementation across the
module boundary, where every copy, move and destroy of a `State` is a
runtime call through its type metadata. Their storage is
`@usableFromInline internal` for that — still not public API.

They also move values instead of copying them: `UndoRedoStack.push(_:)`,
`RestorableStateMachine.apply(_:)`, `restore(from:)`,
`setCurrentWithoutHistory(_:)` and `UndoRedoStack.init(capacity:elements:)`
take their argument `consuming`, and the state machine moves states between
`current` and the stacks with `swap` — no copy, no destroy. Pass a value as its
last use (a fresh value, a local you don't touch afterwards) and it is moved
in for free; a caller that keeps using its value gets exactly the one copy it
needs, and its value stays untouched.

`Tests/RestoreKitPerformanceTests` measures the hot paths with XCTest
(public API only, so it runs optimized):

```bash
swift test -c release --filter RestoreKitPerformanceTests
```

Against 1.1.0 (instructions retired, release build):

| Path | 1.1.0 | now |
|---|---|---|
| apply / undo / redo | ≈346 M | ≈39 M (−89 %) |
| `persistedHistory()` → `restore(from:)` | ≈183 M | ≈18 M (−90 %) |
| stack push, stack init, store save + load | — | within noise |

Ownership alone took the restore path to ≈73 M; specialization across the
module boundary did the rest, and nearly all of the apply/undo/redo gain.
`AtomicJSONFileStore` and `RestorableController` stay non-inlinable: the
store's time is JSON and the file system, the controller runs a few times per
app session.

## Logging

Nothing fails silently. Every error is thrown, returned as a value
(`LoadResult`, `RestoreDecision`) or kept in `RestorableController.lastError`
— and logged to the unified log, subsystem `RestoreKit`: category `Store` for
file operations (a failed save or delete, a file that could not be read or
decoded), category `Controller` for decisions (restored, started fresh and
why, saving suspended, a skipped save). Error domain and code are public;
descriptions and file names are private. In Console: `subsystem:RestoreKit`.

A file that does not decode still starts fresh, but its decoding error stays
in `lastError`, so an app can tell a first launch from lost saved state.

Name the tasks that drive the controller (`.task(name:)`, `Task(name:)`, as
above): the names show up in Instruments' Swift Tasks view and in the
debugger. Run them `.userInitiated`: the launch restore decides what the user
sees first, and the save on `.inactive`/`.background` has to finish before
the app is suspended — at `.utility` or `.background` it could still be
queued when that happens.

## Agent skills

`.claude/skills/` holds two skills for coding agents working with this
package: `adopting-restorekit` (wiring RestoreKit into an app) and
`restorekit-performance` (running the suite, comparing against a baseline,
the ownership rules for hot paths).

## Open question

Multiple simultaneous scenes (e.g. two windows on iPadOS) writing through
the same `RestorableController`/file pair aren't handled yet — that still
needs either one file per scene keyed by scene ID, or its own merge
format. Not addressed in this package yet; see the PDF Page Editor
concept doc for the discussion.

## Requirements

| | Minimum |
|---|---|
| iOS / iPadOS | 17.0 |
| macOS | 14.0 |
| visionOS | builds by default (not declared in `Package.swift`) |
| Swift tools | 6.0 (Swift 6 language mode) |
| Xcode | 16 or later |

No third-party dependencies. Unit tests use the Swift Testing framework
(`import Testing`); the performance tests use XCTest's `measure`, which
Swift Testing does not offer.

## Development

```sh
git config core.hooksPath .githooks     # once per clone: format staged files on commit
swiftlint lint --strict                 # lint (.swiftlint.yml)
scripts/swift-format.sh lint            # format check (.swift-format)
swift test --enable-code-coverage       # unit tests with coverage
```

Lint and formatting follow the same configuration as PDF Organizer. CI
(`.github/workflows/ci.yml`) runs lint, the format check, the macOS tests
with a coverage summary, the performance suite and an iOS build on every
pull request. Line coverage of `Sources/` is currently 84 %.

Coding agents: see [`AGENTS.md`](AGENTS.md).

## Contributing

See [`CONTRIBUTORS.md`](CONTRIBUTORS.md).

## License

RestoreKit is available under the MIT license. See [`LICENSE`](LICENSE).
