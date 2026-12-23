# RestoreKit

[![Platforms](https://img.shields.io/badge/platforms-iOS%2017%2B%20%7C%20iPadOS%2017%2B%20%7C%20macOS%2014%2B%20%7C%20visionOS%201%2B%20%7C%20Linux%20%7C%20Android-blue?logo=apple)](https://swiftpackageindex.com/CodebyCR/RestoreKit)
<br>
[![SwiftPM compatible](https://img.shields.io/badge/SwiftPM-compatible-brightgreen?logo=swift&logoColor=white)](#installation)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://swiftpackageindex.com/CodebyCR/RestoreKit)
[![Release](https://img.shields.io/github/v/tag/CodebyCR/RestoreKit?label=release&sort=semver)](https://github.com/CodebyCR/RestoreKit/tags)
[![License](https://img.shields.io/github/license/CodebyCR/RestoreKit)](LICENSE)
<br>
[![CI](https://github.com/CodebyCR/RestoreKit/actions/workflows/ci.yml/badge.svg)](https://github.com/CodebyCR/RestoreKit/actions/workflows/ci.yml)
[![Coverage](https://img.shields.io/badge/coverage-89%25-green)](https://github.com/CodebyCR/RestoreKit/wiki/Development)
[![SwiftLint](https://img.shields.io/badge/lint-SwiftLint-orange)](.swiftlint.yml)
[![swift-format](https://img.shields.io/badge/format-swift--format-orange)](.swift-format)

A small, app-agnostic Swift package for Memento-style undo/redo with crash-safe persistence across a
SwiftUI scene's background/foreground cycle. Any `Codable & Sendable` state works.

- **Undo/redo** over a bounded history of whole state snapshots (a ring buffer, O(1) per step), with
  a start capacity and an upper bound that the app can adjust at runtime.
- **Undo/redo survives a restart**: the current state and its history are written atomically as JSON.
- **Set and forget**: first launch, a broken file, a file the OS won't hand over right now — every
  launch case is decided in one place, and a file that couldn't be *read* is never overwritten.
- **Scene-phase driven**: saves on `.background`/`.inactive`, restores on `.active`.
- **Checkpoints, snapshots and slots**: named states to return to, automatic safety points, and
  several live states side by side — A/B, save games, one per window — in one file format.
- **On the device or in iCloud**: saves merge slot by slot, so two processes or two devices keep
  each other's slots; the later change of a slot wins.
- **Fast**: hot paths are `@inlinable` and move values instead of copying them.

## Quick start

```swift
import RestoreKit

@MainActor
final class NoteEditor: StateMachineRestorable {
    let stateMachine = RestorableStateMachine(
        initial: NoteState(title: "", paragraphs: []),
        capacity: HistoryCapacity(initial: 20, maximum: 200)
    )
}
```

`StateMachineRestorable` implements persistence from the `stateMachine` property — no methods to
write. Wire it to the scene phase with a `RestorableController`; the full walkthrough is in
[Getting Started](https://github.com/CodebyCR/RestoreKit/wiki/Getting-Started).

## Installation

```swift
.package(url: "https://github.com/CodebyCR/RestoreKit", from: "1.7.0")
```

In Xcode: **File → Add Package Dependencies…** → `https://github.com/CodebyCR/RestoreKit`.

No third-party dependencies.

## Documentation

The [wiki](https://github.com/CodebyCR/RestoreKit/wiki) has the details:

| Topic | |
|---|---|
| [Getting Started](https://github.com/CodebyCR/RestoreKit/wiki/Getting-Started) | Installation, `Restorable`, wiring the controller |
| [Architecture](https://github.com/CodebyCR/RestoreKit/wiki/Architecture) | The types and how they fit together |
| [History Capacity](https://github.com/CodebyCR/RestoreKit/wiki/History-Capacity) | Start value, upper bound, sizing the history from your state's memory |
| [Checkpoints and Slots](https://github.com/CodebyCR/RestoreKit/wiki/Checkpoints-and-Slots) | Checkpoints, snapshots, A/B slots, save slots |
| [Restore Strategies](https://github.com/CodebyCR/RestoreKit/wiki/Restore-Strategies) | `.setAndForget`, the three decisions, writing your own |
| [Restorable Controller](https://github.com/CodebyCR/RestoreKit/wiki/Restorable-Controller) | Scene phases, restore phases, the launch race |
| [Performance](https://github.com/CodebyCR/RestoreKit/wiki/Performance) | `@inlinable` hot paths, ownership, the performance suite |
| [Logging](https://github.com/CodebyCR/RestoreKit/wiki/Logging) | Unified log categories, task names and priorities |
| [Development](https://github.com/CodebyCR/RestoreKit/wiki/Development) | Lint, format, tests, CI, releasing |
| [Open Questions](https://github.com/CodebyCR/RestoreKit/wiki/Open-Questions) | Known gaps |

API reference and articles (DocC): **[codebycr.github.io/RestoreKit](https://codebycr.github.io/RestoreKit/documentation/restorekit/)**
— start with [Common use cases](https://codebycr.github.io/RestoreKit/documentation/restorekit/commonusecases).
Also on the [Swift Package Index](https://swiftpackageindex.com/CodebyCR/RestoreKit/documentation/restorekit),
or **Product → Build Documentation** in Xcode.
Coding agents: [`AGENTS.md`](AGENTS.md).

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md).

## License

MIT — see [`LICENSE`](LICENSE).
