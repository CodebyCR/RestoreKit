# Slots, checkpoints and snapshots

A checkpoint is a frozen copy of a state; a slot is a separate, live state.

## Overview

The undo history is a sliding window over one state: after `capacity` steps the oldest state is
gone. Three things live beside it.

| | What it is | Can it be edited? | Own undo history | Think of it as |
|---|---|---|---|---|
| **Undo history** | the timeline of one state | only at its current end | it is the history | ⌘Z |
| **Checkpoint** | a named copy of a state, outside the timeline | no, only returned to | no | a bookmark |
| **Snapshot** | like a checkpoint, but automatic and unnamed; the oldest is dropped | no | no | an automatic backup |
| **Slot** | a separate, live state beside others | yes | yes, each slot its own | a save file, a tab |

### Where the A/B comparison fits

An A/B comparison is not a feature of its own: it is two slots that are switched often
(``StateSlots/toggle()``), with ``StateSlots/copyActive(to:)`` to take over the better one. Save
games are the same type with more slots that are switched rarely. Same type, used differently.

### How they relate

Checkpoints and snapshots belong to one history. Each slot has its own history, so each slot has
its own checkpoints and snapshots: a "Before guessing" checkpoint in one save game does not show up
in another.

Put a checkpoint "Before guessing" in a puzzle, guess, and it does not work out: you return — that
is a checkpoint. Play the same puzzle twice, once with a 3 in a cell and once with a 7, switching
between the two — those are two slots.

## Live slots and memory

A slot gets its ``RestorableStateMachine`` the first time it is used and keeps it until the process
ends. A slot nobody has opened holds only what was saved for it — with
``LoadingStrategy/onDemand`` still encoded — and costs no machine and no history ring.

| Situation | Live slots |
|---|---|
| Save games, one played at a time | 1 |
| A/B comparison | 2 |
| Two windows, each on its own slot | 2 |

Each live slot holds at most `capacity + 1` states in its history, plus its checkpoints and
snapshots. Multiply by the measured size of a state for the budget.

## One file format

A slots file holds the active slot at the top level, in exactly the shape of a single history, and
the other slots beside it under `otherSlots`. So both read each other's files:

| File written by | Read as slots | Read as a single history |
|---|---|---|
| a single ``RestorableStateMachine``, any version | slot 0, active, with undo/redo and checkpoints | as always |
| ``StateSlots`` | every slot | the active slot |

An app moves from one history to slots without a migration. The way back loses data only on
saving: once a slots file read as a single history is saved again, the other slots are gone.
