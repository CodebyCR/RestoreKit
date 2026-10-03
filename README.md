# RestoreKit

A small, app-agnostic Swift package for Memento-style undo/redo with
crash-safe persistence across a SwiftUI scene's background/foreground
cycle. It grew out of the PDF Page Editor project, but has no PDF or
PDFKit dependency at all — any `Codable & Sendable` state works. The PDF
page editor only shows up in this repo's test fixtures, as a realistic
stand-in state shape.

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
- **`AtomicJSONFileStore<State>`** — writes JSON atomically (temp file +
  rename), so a process killed mid-write never leaves a corrupted file
  behind. `load()` returns `.missing` or `.corrupted` instead of
  throwing, so a fresh install or a damaged file both just mean "nothing
  to restore."
- **`Restorable`** — the protocol your view model implements: give back a
  `PersistedHistory` to persist, accept one back to restore. Usually a
  two-line forward into a `RestorableStateMachine`.
- **`RestorableController<Target>`** — wires a `Restorable` target to
  `ScenePhase` changes: saves on `.background`/`.inactive`, restores on
  `.active`.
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
            .task { await controller.restoreIfAvailable() }
            .onChange(of: scenePhase) { _, newPhase in
                Task { await controller.handle(newPhase.asRestorePhase) }
            }
    }
}
```

`PDFPageArrangement` itself — file path plus start/end page index per
block, in grid order — lives in the app, not in RestoreKit. Missing
source files, drag-gesture batching, the size guard for very large grids,
and page rotation are all app-level concerns that sit on top of this
package, not inside it.

## Open question

Multiple simultaneous scenes (e.g. two windows on iPadOS) writing through
the same `RestorableController`/file pair aren't handled yet — that still
needs either one file per scene keyed by scene ID, or its own merge
format. Not addressed in this package yet; see the PDF Page Editor
concept doc for the discussion.

## Requirements

iOS 17+ / macOS 14+, Swift 6 tools. Tests use the Swift Testing framework
(`import Testing`).
