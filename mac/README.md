# elephant for Mac

A native macOS app (SwiftUI + AppKit, macOS 26) for the same `/v1` API as the
web and iOS apps. It is its own codebase, not a Catalyst port of the iPad app.
Models, the API client, the response cache and highlight anchoring live in the
shared `ElephantKit` package at the repo root.

- **Window**: sidebar (feed folders, Later, Read, Favorites, Highlights, Trash, Sources),
  list, and reader in a split view. Open as many windows as you like; each has
  its own selection. Double-click or ⌘↩ opens an article in its own window.
- **Reader**: native TextKit 2 text, not a web view. Selection, Look Up,
  Services, Writing Tools, the find bar (⌘F), copy and drag behave like any
  Mac app. Space, arrows and Page keys scroll; j/k step through the list.
  Code blocks, quotes, tables (scroll sideways) and images are drawn natively.
- **Highlights** use the web app's quote/prefix/suffix anchors, so they sync
  both ways. ⇧⌘H or right-click to highlight; click one to edit its note or
  color. Notes sit in the right margin when the window is wide enough; the
  inspector (⌥⌘I) lists them all and copies them as Markdown.
- **Highlights** (⌘5) lists every highlight, grouped by article, the most
  recently highlighted first. Selecting a quote opens its article beside the
  list at that passage; j/k step through quotes. Return edits the note, ⌫
  removes (⌘Z puts it back), ⌘C copies as Markdown, and quotes drag out as
  Markdown. The toolbar filters by color and searches quotes, notes and
  titles. `elephant://highlights` opens it.
- **Undo**: ⌘Z undoes Read, Later, Favorite, Trash, Mark All Read and removing
  a highlight.
- **Saving links**: File > Save Link (⇧⌘L), or Services > Save Link to
  elephant Later from any app. Pages go through the Chrome extension's
  extractor, like the iOS share sheet.
- Theme, font and size are the server's reading preferences, shared with the
  web app and phone. ⌘+ / ⌘− change the size.

## Build

1. `brew install xcodegen`
2. Signing reuses `ios/Config/Local.xcconfig` (`BUNDLE_PREFIX`,
   `DEVELOPMENT_TEAM`); see `ios/README.md`.
3. `cd mac && xcodegen && open ElephantMac.xcodeproj`, then run the
   **Elephant** scheme.

`mac/scripts/install.sh` builds a Release copy, replaces
`/Applications/Elephant.app` and relaunches it. It builds under
`build.noindex` and deletes the build afterwards, so Spotlight and Alfred
show only the installed app.

`swift test --package-path ElephantKit` runs the shared package's tests.
