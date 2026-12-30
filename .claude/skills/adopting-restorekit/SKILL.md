---
name: adopting-restorekit
description: Wire RestoreKit into an app — persist state (with or without undo/redo) across launches and scene-phase changes, with checkpoints, snapshots, several slots (A/B, save games, windows) and optional iCloud sync. Use when adding RestoreKit to a project, writing a Restorable, choosing RestorableController options (restore phases, waitsForRestoreBeforeSaving, sync, a custom RestoreStrategy), mapping save games or windows to StateSlots, or debugging lost or overwritten saves.
---

# Adopting RestoreKit

RestoreKit persists one `Codable & Sendable` value per file, atomically. It decides every launch
edge case in one place: first launch, a broken file, and a file that can't be read right now. Since
1.7.0 every save merges with the file slot by slot, so other processes and devices don't overwrite
each other's slots.

Documentation: https://swiftpackageindex.com/CodebyCR/RestoreKit/documentation. The page *Common use
cases* has a picture and code for each case below.

## 1. Add the package

```swift
.package(url: "https://github.com/CodebyCR/RestoreKit", from: "1.7.0")
```

In an Xcode project, use File → Add Package Dependencies… with the same URL. Everything is
`public`, so `import RestoreKit` is all you need.

## 2. Pick the type for the use case

| The app needs … | Type |
|---|---|
| undo/redo of edits | `RestorableStateMachine<State>` |
| to keep only the latest state (settings, a draft, one running game) | `RestorableStateMachine` with `capacity: .fixed(1)`; read `current` |
| named states to go back to ("Before guessing") | `makeCheckpoint(named:)` / `returnTo(checkpoint:)` on the machine |
| automatic safety points | `snapshotStrategy: .every(steps:keep:)`, `.every(interval:keep:)` or `.manual(keep:)` |
| A/B comparison: two variants, each with its own history | `StateSlots(initial:count: 2, capacity:)` |
| several save games, one played at a time | `StateSlots` with one slot per game |
| several windows, each on its own slot | `StateSlots`, each window uses `machine(at:)` |
| the same file on several devices | `RestorableController(…, sync: .iCloud())` |

`State` should be a small value snapshot (IDs, indices, paths), not the underlying data. Every
history entry, checkpoint and snapshot is a whole `State`. A machine holds up to `capacity + 1`
states, and every live slot is a machine of its own.

## 3. Write the `Restorable`

### One history

If the state machine is all there is to persist, conform to `StateMachineRestorable` and declare
the property. Both methods come as defaults, and `State` is inferred.

```swift
@MainActor
final class EditorModel: StateMachineRestorable {
    let stateMachine = RestorableStateMachine(
        initial: Arrangement.empty,
        capacity: HistoryCapacity(initial: 20, maximum: 200),
        checkpointLimit: 3,                          // default 1; making one past it throws
        snapshotStrategy: .every(steps: 25, keep: 5) // default .never
    )
}
```

Otherwise, conform to `Restorable` directly and forward to the machine:

```swift
func snapshotForPersistence() -> PersistedHistory<Arrangement> {
    stateMachine.persistedHistory()
}

func restore(from history: consuming PersistedHistory<Arrangement>) {
    stateMachine.restore(from: history)   // last use: moved, not copied
}
```

Change the state through `apply(_:)`, `update { $0.title = … }` or `set(\.title, to:)`; each is
one undo step. `apply(_:coalescing:)` merges a run of edits, such as a slider drag, into one step.
End the run with `endCoalescing()` (the gesture's `onEnded`), or, since 1.8.0, let it end by itself:
`set(\.cutoff, to: v, coalescing: true, settlingAfter: .milliseconds(600))`, for input without an
end such as MIDI or a scroll wheel. The optional `isHeld:` closure keeps the run open while a button
or finger is down; let it ask the input itself, not a flag that can stay `true`.
`setCurrentWithoutHistory(_:)` records no step. Hand values to `apply` and `restore(from:)` as their
**last use**: those parameters are `consuming`, so the value is moved in instead of copied.

### A file several processes change

For a small shared list beside the state (favorites, tags), since 1.9.0:
`try await AtomicJSONFileStore<Set<String>>(fileURL: url).update(ifMissing: []) { $0.remove(name) }`.
Read, change and write happen while no other `update` can come in between. Pass the change, never a
value loaded earlier. `FileBusyError` after two seconds of waiting (`waitingAtMost:`). `save(_:)`
does not wait, so every writer of the file uses `update`.

### Slots (A/B, save games, windows)

`StateSlots` is a `Restorable` itself, so pass it to the controller as it is:

```swift
let slots = StateSlots(initial: FilterParams(), count: 2, capacity: .fixed(30))
slots.active.set(\.cutoff, to: 1_200)  // edits A
slots.toggle()                         // now B; switching is not an undo step
slots.copyActive(to: 0)                // B → A, undoable in A
```

- **Save games:** map your own keys to slot indices, for example `level.rawValue - 1`. The index is
  file format: never reorder, append new slots at the end. `machine(at:).apply(board)` stores a
  game, `activate(_:)` marks the open one, and `reset(_:)` clears one.
- **Live slots:** a slot gets its machine the first time it is used, through `active`,
  `machine(at:)` or `copyActive(to:)`. A slot nobody opened stays encoded data and costs no
  memory.
- **Windows:** each window keeps its own index and edits `slots.machine(at: index)`. Two windows on
  one slot share its machine. `activeIndex` (observable) is the slot written at the top of the
  file.
- If something happens around saving, write your own `Restorable` with
  `Persisted = PersistedSlots<State>` (inferred from the methods) and forward to
  `persistedSlots()` / `restore(from:)`. Examples: fold the running game into its slot first, or
  reopen the active slot after restoring.

A file with a single history opens as slot 0, and a slots file read as a single history gives its
active slot. Moving from one history to slots needs no migration.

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

Use one controller per file. With several windows, own the controller and the `StateSlots` at the
app level, not per window.

Choose the options deliberately:

| Situation | Option |
|---|---|
| State lives on in memory while backgrounded (running game, open editor) | `phasesThatTriggerRestore: []`: restore once at launch only. Restoring on `.active` would replace newer in-memory state. |
| Anything can trigger a save early (a `didSet`, an `onChange`) | `waitsForRestoreBeforeSaving: true`. Otherwise the still-empty state can overwrite the file before the launch restore. |
| State should follow the user to their other devices | `sync: .iCloud(containerIdentifier:)`. Needs the iCloud capability with iCloud Documents and a container. Without iCloud it falls back to `.deviceOnly` and logs it. |
| Each device keeps its own state (a workspace, window layout) | `sync: .deviceOnly` (the default) |
| One broken part should not discard everything | a custom `RestoreStrategy` (below) |
| Saves on other events too | call `await controller.save()` yourself |

### How merging behaves

- Each slot carries `changedAt`. It moves only when the slot's content changed since the last save
  or restore, so saving a slot unchanged never wins over a real change elsewhere.
- On save, the controller reads what another process or device wrote and keeps the later change
  per slot. The two edits of the *same* slot are not combined: the later one wins whole.
- A change from another device arrives with the next restore, not live while the app is open. With
  `phasesThatTriggerRestore: []` that means the next launch.

## 5. Custom strategy (optional)

`.setAndForget` restores what loaded. It starts fresh on missing or undecodable files, and starts
fresh **without saving** on unreadable files, so a file that is only locked right now is not
overwritten. Keep that last rule in any custom strategy:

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

For slots, write the extension on `RestoreStrategy where State == PersistedSlots<Board>`.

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

To test merging, let two controllers each restore, change different slots, and save. After a third
restore, both changes must be there. For UI tests, point `fileURL` at a temporary file so runs don't
share state.

## Pitfalls

- RestoreKit logs every failure and decision itself (subsystem `RestoreKit`, categories `Store` and
  `Controller`; Console filter `subsystem:RestoreKit`).
  - Still surface `lastError` and `isSavingSuspended` in the app; both are observable.
  - A non-nil `lastError` after a restore (`hasRestored`) means the saved state was discarded
    (undecodable) or saving is suspended (unreadable).
  - A suspended controller saves nothing for the rest of the process, by design.
  - If the file can't be read while a save merges, that save fails and sets `lastError`; it never
    overwrites the file.
- Give every task a name (`.task(name:)`, `Task(name:)`) so it shows up in Instruments and the
  debugger, and run it `.userInitiated`. The launch restore decides the first screen, and the save
  on `.inactive` or `.background` must finish before suspension. Don't lower it to `.utility` or
  `.background` to "save in the background": the write is already off the main actor.
- Never `try?` around RestoreKit calls: the store throws or returns its errors for a reason.
- Never call `FileManager.fileExists` before loading in your own code: in app-group containers it
  can report a present file as missing. `AtomicJSONFileStore.load()` already reads and classifies.
- Changing `State`'s `Codable` shape makes old files `.undecodable`, so the app starts fresh. Add
  new fields as optionals or decode them with defaults to keep users' saves. With `.onDemand`
  loading (the default), a slot or kept states that don't decode surface later, in
  `slotDecodingError` / `keptStatesError`.
- These types are `@MainActor`. An audio render thread must never read them: push parameters to the
  audio side through the plugin API. Plugin hosts persist state themselves (AUv3 `fullState`, VST3
  chunks), so encode `persistedSlots()` to `Data` for them instead of using the controller.
- iCloud sync is not tested on real devices in CI. Check it once with two devices on one account.
