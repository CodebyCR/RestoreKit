# Several processes, several devices

Keep the file on the device or share it through iCloud, and let saves from two processes or two
devices keep each other's slots.

## Overview

One process with several windows shares one ``StateSlots`` and one ``RestorableController``:
nothing to merge. Two copies of the state in memory are another matter — the same Mac app opened
twice, or the file in iCloud played on iPhone and iPad. Each writes the whole file, and before
RestoreKit 1.7 the last save won for every slot.

Now every save merges with what the file holds, slot by slot: **each slot keeps its later
change**. Device A plays slot 2, device B plays slot 0 — both stay. Only when both changed the same
slot does the later one win, whole; slots are not merged inside.

A single ``PersistedHistory`` counts as one slot: an app with one undo history gets "the later
change wins" for its whole state.

## A shared file of your own

For a small file beside the state that several processes change — favorites, tags, a list of hidden
presets — use ``AtomicJSONFileStore/update(ifMissing:waitingAtMost:_:)``. It reads the file, applies
your change and writes it while no other update can come in between.

```swift
let store = AtomicJSONFileStore<Set<String>>(fileURL: favoritesURL)
let favorites = try await store.update(ifMissing: []) { $0.insert(preset) }
```

Describe the change instead of assigning a set you loaded earlier. Two lists alone can't say whether
an entry was added here or removed there; a change applied to the current content can, so removed
entries stay removed. Waiting is limited: after two seconds, unless you pass another limit, the
call throws ``FileBusyError``.

## Device only or iCloud

Not every app wants its state on every device. An editor may rather keep each device's
own workspace; a game may want its save games to follow the player. ``SyncMode`` says which:

```swift
// Each device keeps its own state (the default).
RestorableController(target: workspace, fileURL: url)

// Save games follow the player through iCloud.
RestorableController(
    target: games,
    fileURL: url,
    sync: .iCloud(containerIdentifier: "iCloud.com.example.game")
)
```

With ``SyncMode/iCloud(containerIdentifier:)`` the file lives in the app's iCloud container, under
the file name of `fileURL` and outside `Documents`, so the Files app does not show it. A copy stays
at `fileURL`: signing out of iCloud keeps the state on the device, and at launch the two are merged
slot by slot. The app needs the iCloud capability with iCloud Documents and a container.

Without iCloud — signed out, the capability missing, or Linux and Android — the controller works as
``SyncMode/deviceOnly`` and logs it. A change made on another device arrives with the next restore,
by default on every return to `.active`.

## When a slot changed

Every slot carries ``PersistedHistory/changedAt``. A save hands over every slot, changed or not, so
the time of the save says nothing about a single slot. The controller compares each slot with what
it last saved or restored instead, and moves its `changedAt` to now only if the content differs:

- An `Equatable` state is compared as values — cheap.
- Any other state is compared as JSON without its dates. A `Set` in the state can make two equal
  values encode differently; the slot then gets a newer date than it deserves, nothing more.
- A slot still encoded from the file (``LoadingStrategy/onDemand``) is compared by its bytes,
  without decoding it.

On disk, `changedAt` is an ISO 8601 date with milliseconds, beside the slot's history or beside the
bytes of an encoded slot. Files from RestoreKit 1.6 and earlier have none; their slots count as
older than any slot with a date. Older versions ignore the field.

```json
{
  "current": { },
  "savedAt": "2026-12-23T15:20:00Z",
  "changedAt": "2026-12-23T15:19:42.311Z",
  "activeIndex": 2,
  "otherSlots": [
    { "current": { }, "changedAt": "2026-12-22T21:03:10.004Z" },
    { "changedAt": "2026-12-20T08:00:00.000Z", "encodedSlot": "eyJjdXJy…" }
  ]
}
```

## How a save merges

1. The target's state is stamped: `changedAt` moves only for the slots that changed.
2. Inside a coordinated write (`NSFileCoordinator`, Apple platforms) the file is read, merged with
   ``PersistedSlots/merged(with:)`` and written. While nobody else wrote the file since this
   process last read or wrote it, nothing is read again.
3. In iCloud, unresolved conflict versions are merged in as well and marked resolved once the
   result is written.

A file that is there but cannot be read is never overwritten: the save is skipped and the error
kept in ``RestorableController/lastError``.

> Note: Clocks of two devices differ by a few seconds. That decides only when both changed the
> same slot within those seconds — then either may win.

A save does not change the state in memory: a slot another process changed later stays as it is
here until the next restore. Saving it again, unchanged, does not overwrite the newer slot in the
file; editing it here makes this the later change.
