---
name: adopting-restorekit
description: Wire RestoreKit into an app — persist state (with or without undo/redo) across launches and scene-phase changes. Use when adding RestoreKit to a project, writing a Restorable, choosing RestorableController options (restore phases, waitsForRestoreBeforeSaving, a custom RestoreStrategy), or debugging lost or overwritten saves.
---

# Adopting RestoreKit

RestoreKit persists one `Codable & Sendable` value per file, atomically, and decides every launch
edge case (first launch, broken file, file that can't be read right now) in one place.

## 1. Add the package

```swift
.package(url: "https://github.com/CodebyCR/RestoreKit", from: "1.4.0")
```

In an Xcode project: File → Add Package Dependencies… → same URL. Everything is `public`; import
`RestoreKit`.

## 2. Pick the shape of the state

- **With undo/redo** — keep a `RestorableStateMachine<State>` and forward to it. `State` should be a
  small value snapshot (IDs, indices, paths), not the underlying data: every entry on the stacks is a
  whole `State`.
- **Without undo/redo** (a game, settings, a draft) — persist a `PersistedHistory(current: state,
  undoStack: [], redoStack: [])` and only ever read `history.current`.

## 3. Write the `Restorable`

When the state machine is all there is to persist, conform to `StateMachineRestorable` and declare
the property — both methods come as defaults and `State` is inferred:

```swift
@MainActor
final class EditorModel: StateMachineRestorable {
    let stateMachine = RestorableStateMachine(
        initial: Arrangement.empty,
        capacity: HistoryCapacity(initial: 20, maximum: 200)
    )
}
```

Otherwise conform to `Restorable` directly:

```swift
@MainActor
final class EditorModel: Restorable {
    let stateMachine = RestorableStateMachine(
        initial: Arrangement.empty,
        capacity: HistoryCapacity(initial: 20, maximum: 200)
    )

    func snapshotForPersistence() -> PersistedHistory<Arrangement> {
        stateMachine.persistedHistory()
    }

    func restore(from history: consuming PersistedHistory<Arrangement>) {
        stateMachine.restore(from: history)   // last use: moved, not copied
    }
}
```

`HistoryCapacity(initial:maximum:)` sets where the history starts and how far it may grow;
`stateMachine.setCapacity(_:)` resizes it at runtime (clamped; redo steps furthest ahead dropped
first, then the oldest undo steps), e.g. from a memory budget divided by the measured snapshot
size; `slotCount` is the most states held at once. `capacity: n` is the fixed shorthand. Details: https://github.com/CodebyCR/RestoreKit/wiki/History-Capacity

Hand values to `apply(_:)` and `restore(from:)` as their **last use**
(a fresh value, a local you don't touch afterwards): those parameters are `consuming`, so the value
is moved in instead of copied.

## 4. Own a `RestorableController` at the root

```swift
@main
struct EditorApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: EditorModel
    @State private var controller: RestorableController<EditorModel>

    init() {
        let model = EditorModel()
        _model = State(initialValue: model)
        _controller = State(initialValue: RestorableController(
            target: model,
            fileURL: .applicationSupportDirectory.appending(path: "Editor.json")
        ))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .task(name: "Restore saved state", priority: .userInitiated) { await controller.restoreIfAvailable() }
                .onChange(of: scenePhase) { _, phase in
                    Task(name: "Handle scene phase", priority: .userInitiated) { await controller.handle(phase.asRestorePhase) }
                }
        }
    }
}
```

Choose the options deliberately:

| Situation | Option |
|---|---|
| State lives on in memory while backgrounded (running game, open editor) | `phasesThatTriggerRestore: []` — restore once at launch only; restoring on `.active` would replace newer in-memory state |
| Anything can trigger a save early (a `didSet`, an `onChange`) | `waitsForRestoreBeforeSaving: true` — otherwise the still-empty state can overwrite the file before the launch restore |
| One broken part should not discard everything | a custom `RestoreStrategy` (below) |
| Saves on other events too | call `await controller.save()` yourself |

## 5. Custom strategy (optional)

`.setAndForget` restores what loaded, starts fresh on missing/undecodable files, and starts fresh
**without saving** on unreadable files (so a file that is only locked right now is not overwritten).
Keep that last rule in any custom strategy:

```swift
extension RestoreStrategy where State == PersistedHistory<Arrangement> {
    static var dropEmpty: Self {
        Self { result in
            switch result {
            case .loaded(let h) where h.current.blocks.isEmpty: .startFresh
            case .loaded(let h): .restore(h)
            case .missing, .undecodable: .startFresh
            case .unreadable(let error): .startFreshWithoutSaving(error)
            }
        }
    }
}
```

## 6. Test it

Use a unique temporary file per test and two controllers to simulate two launches:

```swift
let url = FileManager.default.temporaryDirectory
    .appending(path: "RestoreTests-\(UUID().uuidString)/state.json")
let first = RestorableController(target: modelA, fileURL: url)
modelA.stateMachine.apply(.fixture("b"))
await first.handle(.background)

let second = RestorableController(target: modelB, fileURL: url)
await second.restoreIfAvailable()
#expect(modelB.stateMachine.current == .fixture("b"))
```

For UI tests, point `fileURL` at a temporary file so runs don't share state.

## Pitfalls

- RestoreKit logs every failure and decision itself (subsystem `RestoreKit`, categories `Store` /
  `Controller`; Console filter `subsystem:RestoreKit`). Still surface `lastError` and
  `isSavingSuspended` in the app (they are observable): after a restore, a non-nil `lastError`
  with `hasRestored` means the saved state was discarded (undecodable) or saving is suspended
  (unreadable) — a suspended controller saves nothing for the rest of the process by design.
- Give every task a name (`.task(name:)`, `Task(name:)`) — it shows up in Instruments and the
  debugger — and run it `.userInitiated`: the launch restore decides the first screen, and the
  save on `.inactive`/`.background` must finish before suspension. Don't lower it to `.utility` /
  `.background` to "save in the background"; the write is already off the main actor. Never `try?` around RestoreKit calls: the store throws or returns its errors for a
  reason.
- One controller per file. Several scenes writing the same file are not supported yet (README,
  "Open question").
- Never call `FileManager.fileExists` before loading in your own code: in app-group containers it
  can report a present file as missing. `AtomicJSONFileStore.load()` already reads and classifies.
- Changing `State`'s `Codable` shape makes old files `.undecodable` → start fresh. Add new fields
  as optionals or decode them with defaults to keep users' saves.
