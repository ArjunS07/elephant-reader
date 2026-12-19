# elephant for Chrome

Send the page you're on to elephant, to read later or to read now.

- **Read later** saves the page into Later. If it was already in your library and marked read, it goes back into Later.
- **Read now** opens the page in elephant's reader in the next tab. An article is saved to Later and marked read once you reach its end, so one you stop halfway through is still waiting. A page saved as a link opens on its site and counts as read straight away.
- **Undo** in the popup takes a just-saved page back out of Later.

The page is cleaned up with Mozilla Readability in the tab, and the cleaned HTML is sent to `POST /v1/ingest` as `contentHtml`. The server converts it to markdown with the same code as feeds and newsletters (`internal/content`). Saved pages land in the `Chrome` manual source (`src_chrome`, created on first save if missing) and open in the reader. When the article text can't be read (PDFs, the Chrome Web Store, very short pages) the link is saved and opens externally. Saving the same URL again updates the existing item.

## Install

1. Open `chrome://extensions` and turn on **Developer mode**.
2. **Load unpacked** and pick this `chrome-extension` folder.
3. The settings page opens. Enter the server (defaults to `https://elephant-reader-arjun.fly.dev`) and the server's `ELEPHANT_API_TOKEN`, then **Save and connect**.

For local development use `http://localhost:8080` (the Go API, not Vite). Chrome asks for access to any server other than the Fly app. With no token set on the server, leave the token empty.

## Ways to save

| | |
| --- | --- |
| Toolbar button | Popup with **Read later** and **Read now** |
| `Alt+Shift+L` | Read later |
| `Alt+Shift+R` | Read now |
| `Alt+Shift+E` | Open the popup |
| Right-click a page | Read later, Read now in elephant |
| Right-click a link | Read link later (saves the link's text and URL) |

Shortcuts can be changed at `chrome://extensions/shortcuts`. Shortcut and right-click saves show a ✓ (or a red !) on the toolbar icon.

## How it works

- `background.js` is the service worker. It captures the tab, calls the API, and keeps working after the popup closes.
- `extract.js` runs in the tab after `vendor/Readability.js` (Apache 2.0, v0.6.0) and returns title, author, site, description, and the cleaned article HTML. Tracking parameters (`utm_*`, `fbclid`, …) are stripped from the URL. The page's canonical URL is used when it points at the same site.
- `lib/api.js` holds settings and the `/v1` client. Requests use `Authorization: Bearer <token>` and never send cookies. The token is in `chrome.storage.local`, so it is not synced to other Chrome profiles.
- Permissions: `activeTab` and `scripting` read the current tab only when you save it. There is no access to other sites. `storage` keeps settings, and `contextMenus` adds the right-click items. Host access is the elephant server only.
- The popup and settings page use the app's light, warm, and dark tokens and follow the theme saved in elephant's preferences.

No build step. Edit the files and press reload on `chrome://extensions`.
