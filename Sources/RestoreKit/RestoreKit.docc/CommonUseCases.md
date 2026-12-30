# Common use cases

What RestoreKit is for: eight situations from real apps, each with the type that covers it, a
picture of what it keeps, and the code an app writes.

## Overview

Every use case has its own type in memory, and all of them are saved through one
``RestorableController`` — with the same rules: atomic writes, a file that could not be read is
never overwritten, nothing is saved before the first restore, and saves merge slot by slot.

![Use cases on the left, the type that covers each in the middle; one controller delegates to an
internal core and writes one JSON file, on the device or in iCloud.](architecture.svg)

| Use case | You need this when … | Example | Type |
|---|---|---|---|
| Undo and redo | users should take back and repeat their edits | rearranging pages in a document editor | ``RestorableStateMachine`` |
| Coming back from the background | the system may end your app, and users should continue exactly where they were, history included | a game that reopens the running board, paused | ``RestorableController`` |
| Checkpoint | users want to mark a state and return to it later, even after the history has moved on | "Before guessing" in a puzzle, "Original" before editing | ``RestorableStateMachine/makeCheckpoint(named:at:)`` |
| Snapshot | safety points should appear on their own, without the user doing anything | an editor that keeps a state every 25 steps | ``SnapshotStrategy`` |
| A/B comparison | two variants should exist side by side, each with its own history, and users switch quickly | two settings of an audio plugin, heard in turn | ``StateSlots`` with 2 slots |
| Save games | you want several save games, one of which is played at a time | one game per difficulty, save slot 1–3 | ``StateSlots`` with n slots |
| Several windows | several windows should be open at the same time, each on its own slot | a Mac or iPad app with save game 1 left and save game 2 right | ``StateSlots/machine(at:)`` per window |
| Several devices or processes | the same file is written from two devices or two instances of the app | save games in iCloud, played on iPhone and iPad | ``SyncMode``, see <doc:SyncAndMerging> |

## Undo and redo

You need this when users should take back and repeat their edits. *Example: rearranging pages in a
document editor and taking the last move back.*

![A history of states with the cursor on the current one: undo steps to the left, one redo step to
the right.](usecase-undo.svg)

- Whole states as mementos, no command pattern: there is never an inconsistent in-between.
- A ring buffer with a cursor: `apply`, `undo` and `redo` in O(1).
- ``HistoryCapacity`` sets a start value and an upper bound; the app can resize at runtime.

A ``RestorableStateMachine`` holds the current state and a bounded history of whole states.
Changes made through `apply`, `update` or `set` are undo steps.

```swift
@MainActor @Observable
final class NoteEditor: StateMachineRestorable {
    let stateMachine = RestorableStateMachine(
        initial: Note(),
        capacity: HistoryCapacity(initial: 20, maximum: 200)
    )

    func rename(to title: String) { stateMachine.set(\.title, to: title) }  // one undo step
    func undo() { stateMachine.undo() }
    func redo() { stateMachine.redo() }
}
```

``StateMachineRestorable`` implements ``Restorable`` from the `stateMachine` property, so there
is nothing else to write.

### Knobs and sliders

A drag or a turned knob sends many values, but is one action. Coalesced changes are one undo step;
`settlingAfter:` ends that step by itself once no change has arrived for that long, also for input
that never says it is done, such as a MIDI controller.

```swift
machine.set(\.cutoff, to: value, coalescing: true, settlingAfter: .milliseconds(600),
            isHeld: { NSEvent.pressedMouseButtons != 0 })  // a resting hand keeps the step open
```

Where the app learns that the input is done, such as in a gesture's `onEnded`, call
`endCoalescing()` to end the step at once.

## Coming back from the background

You need this when the system may end your app, and users should continue exactly where they
were, undo history included. *Example: a puzzle game, ended in the background, reopens the running
board paused at the next launch.*

![Timeline: leaving the foreground saves to the file; the next launch restores from
it.](usecase-background.svg)

- Saves on `.inactive` and `.background`, atomically: the file is the old or the new state, never
  half of one.
- A file that could not be read starts fresh *without* saving, so it is never overwritten.
- `waitsForRestoreBeforeSaving` keeps an early save from writing an empty state over the file.

One ``RestorableController`` per file, whatever the target: a single history or slots. It saves
when the scene leaves the foreground and restores at launch.

```swift
struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller = RestorableController(target: editor, fileURL: url)

    var body: some View {
        ContentView()
            .task(name: "Restore", priority: .userInitiated) { await controller.restoreIfAvailable() }
            .onChange(of: scenePhase) { _, phase in
                Task(name: "Scene phase", priority: .userInitiated) {
                    await controller.handle(phase.asRestorePhase)
                }
            }
    }
}
```

For state that lives on in memory while the app is in the background, such as a running game,
pass `phasesThatTriggerRestore: []` and `waitsForRestoreBeforeSaving: true`: it is restored once
at launch, and nothing is saved before that.

## Checkpoints and snapshots

You need a **checkpoint** when users want to mark a state and return to it later, even after the
history has moved on. *Example: "Before guessing" in a puzzle, "Original" before editing a
document.* You need **snapshots** when safety points should appear on their own. *Example: an editor
that keeps a state every 25 steps and holds on to the last five.*

![The history moves on and old steps fade; a named checkpoint stays, snapshots are taken
automatically.](usecase-checkpoints.svg)

- A checkpoint is never dropped silently: at `checkpointLimit`, making another one throws.
- Snapshots follow a ``SnapshotStrategy``; the oldest is dropped once the limit is reached.
- Returning to either is a new undo step, so it can be undone too.

Both are kept outside the undo timeline, per machine:

```swift
let board = RestorableStateMachine(
    initial: Puzzle(),
    capacity: .fixed(200),
    checkpointLimit: 3,
    snapshotStrategy: .every(steps: 25, keep: 5)
)

let beforeGuess = try board.makeCheckpoint(named: "Before guessing")  // throws at the limit
// … guess, it does not work out …
board.returnTo(checkpoint: beforeGuess.id)                           // itself an undo step
```

## A/B comparison

You need this when two variants should exist side by side, each with its own history, and users
switch quickly between them. *Example: two settings of an audio plugin, heard in turn; the better
one is kept.*

![Two slots A and B, each with its own history; a switch changes the active slot.](usecase-ab.svg)

- Each slot is a machine of its own, with history and checkpoints.
- Switching (`toggle()`, `activate(_:)`) is not an undo step; copying to another slot is one there.
- A file with a single history opens as slot A.

```swift
let slots = StateSlots(initial: FilterParams(), count: 2, capacity: .fixed(30))

slots.active.set(\.cutoff, to: 1_200)  // edits A
slots.toggle()                          // now B
slots.active.undo()                     // in B only
slots.copyActive(to: 0)                 // B → A, undoable in A

let controller = RestorableController(target: slots, fileURL: url)
```

## Save games

You need this when you want several save games, one of which is played at a time. *Example: one
running game per difficulty; save slots 1–3 in a role-playing game.*

![Four slots, three with a saved game; the active index points at the one being
played.](usecase-savegames.svg)

The same type with more slots. A slot gets its machine when it is first used; the others hold only
what was saved for them. Map your own keys to slot indices: the index is part of the file format,
so never reorder it, and add new slots at the end.

```swift
extension Level {
    var saveSlot: Int { rawValue - 1 }  // easy 1 … expert 4  →  0 … 3
}

let games = StateSlots(initial: Board.empty, count: Level.allCases.count, capacity: .fixed(1))

games.machine(at: level.saveSlot).apply(board)  // store the game
games.activate(level.saveSlot)                  // the game that is open
games.reset(level.saveSlot)                     // new game: back to `initial`, no history
```

`capacity: .fixed(1)` keeps no undo history to speak of; give a save game a longer one to let the
player undo moves across launches.

An app that does something around saving — folds the running game into its slot first, reopens
the active one afterwards — writes its own ``Restorable`` and forwards to the slots:

```swift
@MainActor
final class GameRestoration: Restorable {
    let game: GameViewModel

    func snapshotForPersistence() -> PersistedSlots<Board> {
        game.storeRunningGame()
        return game.savedGames.persistedSlots()
    }

    func restore(from saved: consuming PersistedSlots<Board>) {
        game.savedGames.restore(from: saved)
        game.reopen(slot: game.savedGames.activeIndex)
    }
}
```

## Several windows

You need this when several windows should be open at the same time, each on its own slot.
*Example: a Mac or iPad app with save game 1 on the left and save game 2 on the right, both open
and editable.*

![Two windows of one app, each on its own slot; one controller saves both.](usecase-windows.svg)

``StateSlots/activeIndex`` is the slot in focus; every slot is reachable through
``StateSlots/machine(at:)``. Each window keeps its own index and edits its own slot at the same
time. Two windows on the same slot share one machine and see each other's edits.

```swift
struct GameWindow: View {
    let slots: StateSlots<Board>
    let slot: Int

    var body: some View {
        BoardView(machine: slots.machine(at: slot))
            .onAppear { slots.activate(slot) }  // written at the top of the file
    }
}
```

Only slots in use cost memory: two windows, two machines; the other slots stay data.

## Several devices or processes

You need this when the same file is written from two devices or two instances of the app.
*Example: save games in iCloud, played on iPhone and iPad; a Mac app opened twice.*

![Two devices change different slots of the same file; the merged file keeps both.](usecase-devices.svg)

Every save merges with the file slot by slot: each slot keeps its later change, so two devices
working on different slots never undo each other's work. Whether the file goes to iCloud is your
choice — an editor may rather keep each device's own workspace:

```swift
// Each device keeps its own state (the default).
RestorableController(target: workspace, fileURL: url)

// Save games follow the player.
RestorableController(
    target: games,
    fileURL: url,
    sync: .iCloud(containerIdentifier: "iCloud.com.example.game")
)
```

How change times are kept and what a merge does: <doc:SyncAndMerging>.
