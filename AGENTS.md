# AGENTS.md — RestoreKit

Guidance for coding agents (Claude Code, Codex, Cursor, …) working in this repository.
`README.md` explains the package for users; this file holds the rules for changing it.

## What this package is

An app-agnostic Swift package for Memento-style undo/redo with crash-safe persistence across a
SwiftUI scene's background/foreground cycle. Any `Codable & Sendable` state works. User docs live
in the [wiki](https://github.com/CodebyCR/RestoreKit/wiki) and in the DocC catalog, published at
<https://codebycr.github.io/RestoreKit/documentation/restorekit/>; the README links to both.

## Language

Everything that appears on GitHub is written in **English**: issues (title, body, comments), pull
requests, reviews, commit messages, release notes, the wiki and all documentation. That holds no
matter which language the conversation with the maintainer is in.

| Type | Role |
|---|---|
| `HistoryRing<Element>` | internal ring buffer with a cursor: undo steps, current state, redo steps; O(1) apply/undo/redo |
| `UndoRedoStack<State>` | **deprecated**, unused since `HistoryRing`; removed in 2.0 |
| `HistoryCapacity` | start value and upper bound for the history; `setCapacity(_:)` resizes at runtime |
| `RestorableStateMachine<State>` | current state + undo/redo history in a `HistoryRing`; `apply(_:)` snapshots whole states |
| `PersistedHistory<State>` | current state + both stacks + kept states — the unit written to disk |
| `Checkpoint<State>` / `Snapshot<State>` / `KeptStates<State>` | states kept outside the timeline: named checkpoints (never dropped; `checkpointLimit`, default 1, refuses with `CheckpointError`) and automatic snapshots (oldest dropped) |
| `SnapshotStrategy` | protocol: when a machine snapshots on its own and how many it keeps; `.never` (default), `.manual`, `.every(steps:)`, `.every(interval:)`, or the app's own type |
| `LoadingStrategy` | closed set: `.onDemand` (default) keeps kept states and inactive slots as an encoded part of the same file, decoded on first use; `.eager` writes plain JSON |
| `StateSlots<State>` | `@Observable` slots (A/B, save games, one per window): a slot gets its machine on first use (`machine(at:)`), unopened slots hold only their saved part; `activeIndex` is the slot in focus; a `Restorable` itself |
| `PersistedSlots<State>` | what `StateSlots` writes: the active slot in the shape of `PersistedHistory`, the others under `otherSlots`, so each type (and 1.4) decodes the other's files |
| `AtomicJSONFileStore<State>` | actor; `.atomic` JSON writes; `load()` returns `.missing` / `.undecodable` / `.unreadable`; `update(ifMissing:)` changes a file several processes write, under `NSFileCoordinator` (`flock` elsewhere), `FileBusyError` after the time limit |
| `RestoreStrategy<State>` | turns a `LoadResult` into `.restore` / `.startFresh` / `.startFreshWithoutSaving` |
| `Restorable` | `@MainActor` protocol a view model implements; `associatedtype Persisted: PersistedValue = PersistedHistory<State>`, inferred, so existing conformers name nothing |
| `PersistedValue` | what a controller writes: `PersistedHistory` or `PersistedSlots` |
| `StateMachineRestorable` | `Restorable` with defaults from a `stateMachine` property (restates `associatedtype State` so it is inferred) |
| `RestorableController<Target>` | scene phase → save / restore, for a single history and for slots; delegates to the internal `PersistenceCore`, which writes through the internal `PersistenceFiles` |
| `SyncMode` | `.deviceOnly` (default) or `.iCloud(containerIdentifier:)`: the file in the iCloud container plus a copy at `fileURL`; falls back to device-only without iCloud |
| `ChangeStamps` (internal) | per save, moves a slot's `changedAt` only if its content differs from what was last saved or restored (`Equatable` by value, else JSON without dates) |
| `RestorePhase` | mirrors `ScenePhase` without importing SwiftUI |
| `RestoreKitLog` | unified-log loggers, subsystem `RestoreKit`; a stderr stand-in where `os` is missing |

## Hard rules

1. **App-agnostic.** No app types and no domain frameworks (PDFKit, …). Domain-shaped types appear
   only as test fixtures (`Tests/RestoreKitTests/Fixtures/`). Code, tests, docs, skills and the wiki
   never name a specific app or repository that uses RestoreKit, nor anyone's paths or names:
   examples speak of "an editor", "a game", "an audio plugin".
2. **SwiftUI only behind `#if canImport(SwiftUI)`** — the core builds and tests without it
   (`RestorePhase` + the `ScenePhase.asRestorePhase` bridge).
3. **Swift 6 language mode, strict concurrency.** No `@unchecked Sendable`, no
   `nonisolated(unsafe)` to silence the compiler.
4. **Nothing fails silently.** Every error is thrown, returned as a value (`LoadResult`,
   `RestoreDecision`) or kept in `RestorableController.lastError` — and logged via `RestoreKitLog`.
   No `try?` that swallows an error. Error domain/code are `.public`, descriptions and file names
   `.private`.
5. **"Could not read" is not "nothing there".** A `.unreadable` file must never be overwritten by
   the next save; that is what `.startFreshWithoutSaving` and `isSavingSuspended` exist for. The
   controller gets this from `PersistenceCore`; don't duplicate its logic.
6. **The on-disk format is API.** `PersistedHistory` and `PersistedSlots` are `Codable` and live in users' files. A
   change must keep decoding files written by earlier versions, or they land in `.undecodable` and
   the saved state is lost. Add a test that decodes the old shape.
7. **Hot paths stay fast.** `HistoryRing`, `RestorableStateMachine` and `PersistedHistory.init`
   are `@inlinable` with `@usableFromInline internal` storage and take values `consuming` / move
   with `swap`. Keep it that way; measure with the `restorekit-performance` skill.
8. **Name tasks and run them `.userInitiated`** (`Task(name:priority:)`, `.task(name:priority:)`).

## Platforms & toolchain

- `swift-tools-version: 6.0`, Swift 6 language mode (complete strict-concurrency checking),
  iOS 17+ / iPadOS 17+ / macOS 14+ / visionOS 1+, plus Linux and Android (Swift 6.0+).
- **Apple-only APIs behind `#if canImport(…)`**, never behind `#if os(…)` lists or custom flags:
  `os.Logger` is reached only through `RestoreKitLogger`, which falls back to standard error
  where `os` is missing. Call sites keep the `Logger` interpolation (`privacy:`) on every platform.
- Every target enables `ExistentialAny` and `InternalImportsByDefault`: write `any` for existentials,
  and `public import` only where a public signature needs the module's types (Foundation for
  `Date`/`URL`, SwiftUI for the `ScenePhase` bridge).
- No default `MainActor` isolation: the store, stacks and value types must stay usable off the main
  actor. No `unsafeFlags` — they make the package unusable as a dependency.
- The package version is the git tag, not a field in `Package.swift`.
- Don't raise the deployment targets without a reason in the PR — apps depend on them.

## Commands

```sh
swift build
swift test                                                  # unit tests (Swift Testing)
swift test --enable-code-coverage
swift test -c release --filter RestoreKitPerformanceTests   # performance (XCTest, release)
xcodebuild build -scheme RestoreKit -destination 'generic/platform=iOS'

swiftlint lint --strict                 # rules in .swiftlint.yml
python3 scripts/make_docc_figures.py    # redraws the DocC figures (light + ~dark); edit the script, not the SVGs
scripts/swift-format.sh lint            # check formatting (.swift-format)
scripts/swift-format.sh format          # apply formatting
git config core.hooksPath .githooks     # once per clone: format staged files on commit
```

CI (`.github/workflows/ci.yml`) runs lint, format check, macOS tests with a coverage summary, the
performance suite, an iOS build, Linux builds and tests (Swift 6.0 and 6.2) and an Android build
and test on every pull request to `main`.

`.github/workflows/docs.yml` builds the DocC catalog with `xcodebuild docbuild` (documentation
warnings fail it) on every pull request and deploys it to GitHub Pages from `main`:
<https://codebycr.github.io/RestoreKit/documentation/restorekit/>. No `swift-docc-plugin`
dependency — apps that depend on RestoreKit would have to resolve it. The header colour comes from
`RestoreKit.docc/theme-settings.json` (blue, light and dark); the workflow copies it into the site
after the transform, which would otherwise replace it with DocC's empty default.

## Style

- swift-format owns brace
  placement and import order; SwiftLint's `opening_brace` is disabled for that reason.
- Line length 120 (error at 160); long `os_log` interpolations are exempt because an
  `OSLogMessage` cannot be split.
- Unit tests use Swift Testing (`import Testing`, `@Test`, `#expect`); performance tests use
  XCTest's `measure`, public API only (no `@testable`).
- Doc comments with `///` on public API.

## Releasing

Semantic versioning via git tags (`1.2.0`, …). A breaking change to public API or to the on-disk
format is a new major version. The Swift Package Index picks up new tags on its own.

## Documentation

Every declaration, public or not, has a `///` doc comment. A new public declaration (type, method,
initializer, property, enum case) states the release it arrives in, as the last line of its doc
comment: `/// - Since: 1.8.0` (the next version, decided by semantic versioning). A new parameter on
an existing method says so in its `- Parameter` text ("since 1.8.0"). Declarations from before this
rule have no `- Since:`; don't guess one.

The DocC catalog
(`Sources/RestoreKit/RestoreKit.docc`) holds the overview, *Common use cases*, *Slots,
checkpoints and snapshots* and *Several processes, several devices*; build it with `xcodebuild docbuild -scheme RestoreKit -destination
'generic/platform=macOS'` (no warnings allowed: every symbol link must resolve). The Swift Package
Index builds it too (`.spi.yml`).

The README stays short and links to the wiki (`https://github.com/CodebyCR/RestoreKit/wiki`), which
holds the details. When public API or behaviour changes, update the matching wiki page in the same
change (the wiki is its own git repository: `RestoreKit.wiki.git`).

## Skills

`.claude/skills/` — `adopting-restorekit` (wiring the package into an app) and
`restorekit-performance` (measuring, ownership rules for hot paths, reference numbers).

Keep them in step with the code, like the wiki: a change to public API, defaults or behaviour
updates `adopting-restorekit` in the same change; a change to a hot path, the save path or the
performance tests updates `restorekit-performance`, with new reference numbers at each release.
