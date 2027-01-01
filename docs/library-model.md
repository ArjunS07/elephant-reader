# The library model

How Elephant decides what a list contains, what each row shows, and which
actions an item offers. One model, written once per language, checked
against the server by a shared table.

## Why this exists

An audit in December 2026 found 28 places where the UI ignored the list it
was in. Some examples: read rows dimmed in a list where every row is read,
a star on every row of Favorites, Delete restoring items in Trash, swipes
that did nothing, Mark All as Read emptying Later, and reaching the end of
a trashed article quietly taking it out of Later. They looked like 28
separate bugs, but they came from four missing abstractions:

1. **No first-class list.** Each client named lists by a routing hint
   (`from: 'feed' | 'later' | 'read'` on the web, `ListContext { feed,
   later, read }` on iOS). Favorites, Trash and "search everything" all
   passed `read`, so every "if this is the Read list" check also fired
   there.
2. **The facts about a list were scattered.** Which rows belong in it, what
   it is sorted by, and which properties are the same on every row lived in
   SQL on the server and in hand-written filters, date pickers and
   `list != .read` checks on every client. These copies drifted apart.
3. **State changes had no single definition.** The rules ("read takes an
   item out of Later", "saving to Later restores from Trash") were written
   four times: in the server's `PatchState`, the web store and both Apple
   `Library` classes. Nothing defined which changes a trashed item accepts.
4. **Every surface decided for itself which actions to offer.** Row
   buttons, swipes, context menus, the menu bar, keyboard shortcuts, the
   reader toolbar and drag-and-drop each reimplemented the choice. So the
   keyboard did things the screen didn't offer, and swipes ignored the
   row's state.

## The model

The facts live in a **shelf** module: `internal/shelf` (Go),
`src/lib/shelf.ts` (web) and `apple/ElephantKit/Sources/ElephantKit/Shelf.swift` (iOS and Mac).

### Facets

An item's state comes down to four booleans: **read**, **later**,
**favorite** and **trashed**. Read and Later can't both be true, so 12
combinations are valid.

### Lists

A list is identified by a `ListID`: `feed`, `later`, `read`, `favorites`,
`trash`, `search` or `highlights`. Each list defines exactly two things:

- **`member(state)`**: whether an item with this state belongs in the list.
  This must match the server's SQL `WHERE` clause.
- **`sortKey`**: the timestamp the server sorts by (`publishedAt`,
  `savedAt`, `readAt`, `favoritedAt` or `trashedAt`).

Everything else about a list is **derived** from those two:

| Derived | Rule | Fixes |
|---|---|---|
| `fixed(list)` | Each facet that has the same value in every valid member state | – |
| `showsMark(list, facet)` | Only facets that aren't fixed. So the dimmed read state, the star and the Later bookmark appear only where they can differ from row to row. | dimming in Read, star in Favorites, Mac "Everything", VoiceOver "Read" |
| `showsExcerpt(list)` | Hidden only where `fixed.read == true`, because you've already read those items | excerpts lost in Favorites and search |
| `date(list, row)` | The row's `sortKey` timestamp, falling back to `publishedAt` | dates out of order in Favorites and Trash |
| `leaves(list, state, action)` | The item is in the list now and won't be after the action | rows that stay in a list they no longer belong to, the "Remove" wording, moving focus after Delete |

No list ever states "hide the star here". It falls out of `member`, so a
new list, or a change to an old one, can't get it wrong.

A **context** is a list plus whatever narrows it: the feed filtered to one
source, or a search query. The feed filtered to one source fixes the
source, so rows drop the source name. An empty query on `search` gives the
same rows as `read`, so `search` only exists while there's a query.

### Actions

The actions are `read`, `unread`, `later`, `unlater`, `favorite`,
`unfavorite`, `trash` and `restore`.

- **`apply(state, action, now)`**: the one definition of every state
  change. The server's `PatchState` and every client's optimistic update
  use it, or mirror it under test.
- **`available(state)`**: the actions that change something and are
  allowed. **A trashed item is frozen**: `restore` is its only action.
  The server enforces this too, and ignores read and favorite changes to a
  trashed item.

Every surface on every platform asks `available` before showing or running
an action: row buttons, swipes, context menus, the menu bar, keyboard
shortcuts, the reader toolbar, drag-and-drop, and the reader's
"reached the end" auto-read. A no-op action can't be shown, and an action
on a trashed item can't be performed.

### Order

Every surface puts an item's buttons in one order, left to right or top to
bottom, and leaves out what it doesn't offer:

1. What you do with the item: **Later, Favorite, Read**. A download button
   goes right after Later.
2. Where else it lives: **Comments, Original, Share**.
3. **Trash**, last.

The reader keeps its own controls (Aa, highlights, full screen) before these.
On iPhone only Later fits beside them, and the ••• menu goes on from there.
Mac context menus keep the Open commands first, as the Finder does. Row
swipes put Read on the leading edge and, from the edge inward, Later, Favorite
and Trash on the trailing edge. A card for an item that opens elsewhere leads
with its main button.

| | Web | iOS and Mac |
|---|---|---|
| Later | bookmark | `bookmark` |
| Favorite | star | `star` |
| Read | circled check | `checkmark.circle` |
| Comments | speech bubble | `bubble.left` |
| Original | arrow leaving a box | `safari` |

### Bulk actions

Only `feed` offers Mark All as Read, and only while some visible row has
`read` available.

### Changes

Everything a client shows is a copy of the server's data, from an answer
asked for at some moment. What you do goes into a **log of changes** kept on
the device, and there is one rule: **show the copy, with every change it is
too old to include applied on top.** A change is included in copies asked for
after the server took it.

- It doesn't matter whether the copy just loaded, came from a cache last week
  or was downloaded for a flight, so being offline needs no cases of its own.
- A change is saved on the device first and sent when it can be, in order.
  Having no connection is a wait, not an error. Only a change the server
  refuses is taken back.
- Lists are derived, not edited. A row leaves when its state stops belonging
  and comes back where it was when that is undone, even if the list was
  refreshed in between. The feed and searches can't tell where an unlisted
  item goes, so they keep the rows they lost to a change made here.
- Reading position, notes and preferences replace their own last unsent
  change, so a long read offline sends one position.

The log covers state, reading position, highlights, notes and reading
preferences. It is `src/lib/changes.ts` on the web and `Changes.swift` and
`ChangeLog.swift` in ElephantKit.

`POST /v1/changes` takes a batch, each change with its **age in seconds**
rather than a time, so a device with a wrong clock still orders correctly.
For each part of an item (shelf, favorite, trash, position) the newest change
wins: something done on a plane and sent a day later doesn't undo what you
did at home in between. Changes within a minute of each other apply as they
arrive.

## One table keeps three implementations honest

`spec/library.json` records, for each of the 12 valid states:

- which lists contain it, taken from the **server's real SQL** queries;
- the state after each of the 8 actions, taken from the **server's real
  `PatchState`**;
- the available actions.

It also records each list's `sortKey` and derived `fixed` facets.

`go test ./internal/db -run TestLibrarySpec -update` regenerates the table
from the database. Without `-update`, the test fails if the server's
behaviour and the table disagree. The web (`npm test`) and ElephantKit
(`swift test`) suites check their own `member`, `apply`, `available` and
`fixed` against the same file. So a change to a SQL `WHERE` clause that
isn't made in all three clients breaks a test.

## Platform conventions kept on purpose

- On Mac, ⌘⌫ in Trash means Restore, as Put Back does in the Finder.
- Refresh on Mac syncs every source from any list, as Get Mail does.
- The filled bookmark in the reader is also the Remove from Later button,
  so it stays.
