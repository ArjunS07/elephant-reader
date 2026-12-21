# elephant for iOS

A native SwiftUI client for the same `/v1` API as the web app, plus a share
extension for sending pages from Safari and other apps. iOS 17 or later.

- **Feed, Later, Read** tabs. Feed shows one Pacific day at a time; step days
  with the bar at the bottom or jump with the calendar.
- **Rows** swipe right for Later and left for Read or Favorite. Long-press for
  the full menu and a preview.
- **Reader** renders the stored Markdown with the web app's own code and CSS
  (`Reader/reader.ts` bundles `src/lib/markdown.ts`, `article.ts` and
  `highlight.ts`), so articles and highlights look the same. Select text and
  choose **Highlight**; tap a highlight to add a note, recolor or remove it.
  Reaching the end marks the item read, and reading position syncs.
  *Next Article* in the ••• menu, the Up next link at the end, and j/k on a
  keyboard step through the list you opened it from.
- **Highlights** is a chip on the Read tab: every highlight, grouped by
  article, the most recently highlighted first and in reading order within
  each. The dots beside the chips filter by color, and search covers quotes,
  notes and titles. Tap a quote to open the article at that passage;
  long-press to recolor, edit the note, copy or share it as Markdown, or
  delete it (also a swipe left).
- **Offline**: Later's articles download in the background, and every
  article you open is kept, so they open without a connection.
- **Theme, font and size** come from the same preferences as the web app's
  Aa menu, so changing them on one changes both. *Auto* follows dark mode.
  The article text also scales with the system text size (Dynamic Type).
- **Podcasts** open their show notes in the reader. *Open Original* in the
  long-press menu goes to the episode page.
- **Share sheet**: *Read Later* or *Read Now*. Read Now opens the article and
  keeps it in Later until you reach the end. In Safari it runs the Chrome
  extension's Readability extraction on the live page, so the article text is
  saved. From other apps only a URL arrives, so the extension fetches the page
  and runs the same extractor. Pages it can't read are saved as links.
- **Shortcuts**: *Save to elephant Later* (runs without opening the app),
  *Read Now in elephant*, and *Open elephant Later*. Put one on the Action
  button or Back Tap.
- URL scheme: `elephant://item/<id>`, `elephant://later`, `elephant://read`.

## Set up on your Mac

1. Install XcodeGen: `brew install xcodegen`.
2. Copy `ios/Config/Local.example.xcconfig` to `ios/Config/Local.xcconfig` and
   set `BUNDLE_PREFIX` (a reverse-DNS prefix you own, like `com.yourname`) and
   `DEVELOPMENT_TEAM` (your Apple team ID). This file is not committed.
3. Bitter (titles) and Geist Mono (metadata) are bundled in
   `Elephant/Resources/Fonts` under the SIL Open Font License (see the
   `*-OFL.txt` files there). `scripts/fetch-fonts.sh` downloads fresh copies.
4. `cd ios && xcodegen`, then open `Elephant.xcodeproj`.
5. In Xcode, select the **Elephant** target > Signing & Capabilities. With
   automatic signing, Xcode registers the bundle IDs. Check that both
   **Elephant** and **ShareExtension** list:
   - **App Groups**: `group.<BUNDLE_PREFIX>.elephant` (tick it; Xcode creates
     it the first time)
   - **Keychain Sharing**: `<BUNDLE_PREFIX>.elephant.shared`

   Both come from the entitlements files, so usually you only confirm them.
   The app and the extension share the server URL through the App Group and
   the API token through the Keychain group; if either is missing the share
   sheet says to sign in.
6. Run on your phone. Sign in with the server URL and `ELEPHANT_API_TOKEN`.
7. In Safari, tap Share, scroll the app row, choose **More**, and move
   **elephant** up so it shows first.

The project file is generated, so it is not committed. Run `xcodegen` again
after pulling changes that add or move files.

## Rebuilding the reader and share scripts

`Elephant/Resources/Reader/` and `Shared/Preprocess.js` are generated from
the web app and the Chrome extension, and committed so Xcode doesn't need
Node. After changing `src/lib/markdown.ts`, `highlight.ts`, `article.ts`,
`src/styles.css`, `chrome-extension/extract.js` or anything in `ios/Reader/`,
run:

```bash
npm run build:ios
```

## Layout

- Both the app and the share extension link `../ElephantKit` (the models, API
  client, account storage and response cache, shared with the Mac app) and
  compile `Shared/`: the palettes, fonts and page saving.
- `Elephant/` is the app: `App/` (entry, root tabs, sign-in, settings),
  `Library/` (shared reading state, routing, opening items), `Views/` (lists
  and rows), `Reader/` (reader screen and web view), `Intents/` (Shortcuts).
- `ShareExtension/` is the share sheet.
- `Reader/` is the source of the reader page.
