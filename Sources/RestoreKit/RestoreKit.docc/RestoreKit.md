# ``RestoreKit``

Undo/redo, checkpoints and slots for any `Codable & Sendable` state, saved crash-safe across a
SwiftUI scene's background/foreground cycle.

## Overview

RestoreKit keeps whole states, not commands: every change is a new state in a bounded history, so
there is never an inconsistent in-between. The same state comes back after the system ended the
app, with its undo history, because one controller writes it atomically when the scene leaves the
foreground and reads it at the next launch.

![Use cases on the left, the type that covers each in the middle; one controller delegates to an
internal core and writes one JSON file, on the device or in iCloud.](architecture.svg)

Each use case has its own type in memory; all of them are saved through
``RestorableController``, with the same rules: atomic writes, a file that could not be read is never
overwritten, nothing is saved before the first restore, and a save merges slot by slot with what
another process or device wrote — on this device only, or through iCloud.

```swift
import RestoreKit

@MainActor
final class NoteEditor: StateMachineRestorable {
    let stateMachine = RestorableStateMachine(
        initial: Note(),
        capacity: HistoryCapacity(initial: 20, maximum: 200)
    )
}

let controller = RestorableController(target: editor, fileURL: url)
```

## Topics

### Essentials

- <doc:CommonUseCases>
- <doc:SlotsCheckpointsAndSnapshots>
- <doc:SyncAndMerging>

### Undo and redo

- ``RestorableStateMachine``
- ``HistoryCapacity``
- ``PersistedHistory``

### Checkpoints and snapshots

- ``Checkpoint``
- ``Snapshot``
- ``KeptStates``
- ``CheckpointError``
- ``SnapshotStrategy``
- ``SnapshotContext``
- ``NoSnapshots``
- ``ManualSnapshots``
- ``StepSnapshots``
- ``IntervalSnapshots``

### Slots

- ``StateSlots``
- ``PersistedSlots``
- ``DeferredDecodingError``

### Saving and restoring

- ``Restorable``
- ``StateMachineRestorable``
- ``PersistedValue``
- ``RestorableController``
- ``SyncMode``
- ``RestorePhase``
- ``RestoreStrategy``
- ``RestoreDecision``
- ``AtomicJSONFileStore``
- ``FileBusyError``
- ``LoadingStrategy``

### Deprecated

- ``UndoRedoStack``
