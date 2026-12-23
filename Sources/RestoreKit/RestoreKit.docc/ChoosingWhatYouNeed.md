# Choosing what you need

Eight situations, each with the type that covers it and the code an app writes.

## Overview

| Use case | You need this when … | Example | Type |
|---|---|---|---|
| Undo and redo | users should take back and repeat their edits | rearranging pages in a PDF editor | ``RestorableStateMachine`` |
| Coming back from the background | the system may end your app, and users should continue exactly where they were, history included | a game that reopens the running board, paused | ``RestorableController`` |
| Checkpoint | users want to mark a state and return to it later, even after the history has moved on | "Before guessing" in a puzzle, "Original" before editing | ``RestorableStateMachine/makeCheckpoint(named:at:)`` |
| Snapshot | safety points should appear on their own, without the user doing anything | an editor that keeps a state every 25 steps | ``SnapshotStrategy`` |
| A/B comparison | two variants should exist side by side, each with its own history, and users switch quickly | two settings of an audio plugin, heard in turn | ``StateSlots`` with 2 slots |
| Save games | you want several save games, one of which is played at a time | one game per difficulty, save slot 1–3 | ``StateSlots`` with n slots |
| Several windows | several windows should be open at the same time, each on its own slot | a Mac or iPad app with save game 1 left and save game 2 right | ``StateSlots/machine(at:)`` per window |
| Several devices or processes | the same file is written from two devices or two instances of the app | a file in iCloud, played on iPhone and iPad | not yet: see the note below |

## Undo and redo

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

## Coming back from the background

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

Both are states kept outside the undo timeline. A checkpoint has a name and is never dropped
silently; a snapshot is taken by a ``SnapshotStrategy``, and the oldest is dropped once its limit
is reached.

```swift
let board = RestorableStateMachine(
    initial: Sudoku(),
    capacity: .fixed(200),
    checkpointLimit: 3,
    snapshotStrategy: .every(steps: 25, keep: 5)
)

let beforeGuess = try board.makeCheckpoint(named: "Before guessing")  // throws at the limit
// … guess, it does not work out …
board.returnTo(checkpoint: beforeGuess.id)                           // itself an undo step
```

## A/B comparison

Two slots, each with its own history. Switching is not an undo step.

```swift
let slots = StateSlots(initial: FilterParams(), count: 2, capacity: .fixed(30))

slots.active.set(\.cutoff, to: 1_200)  // edits A
slots.toggle()                          // now B
slots.active.undo()                     // in B only
slots.copyActive(to: 0)                 // B → A, undoable in A

let controller = RestorableController(target: slots, fileURL: url)
```

## Save games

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

> Note: Several windows of one process share one ``StateSlots`` and are covered. Two processes —
> or two devices through iCloud — writing the same file are not yet: the last save of the whole
> file wins. Merging per slot, where the later state of each slot wins, is planned.
