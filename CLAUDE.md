# Paper — handoff notes

Paper is a minimalist writing app for macOS, with an iPhone/iPad companion that syncs peer to peer. The user (Frank) wants it **spacious and minimal** — on screen there is only the text being written and a cursor. Keep it that way: no toolbars, status bars, word counts, or visible chrome unless he asks.

## Where things stand

The Swift shell builds cleanly (`./build.sh`, Swift 6.1 / `-swift-version 5`, no warnings) and was tested by hand on 2026-11-25 against every item under "Verify" below: all pass. The only compile fix needed was wrapping the top-level entry point in `MainActor.assumeIsolated`.

On 2026-12-02 an iOS app and peer-to-peer sync were added (see "Sync" below). They were tested with the loopback harness (`tests/run.sh`, all passing) and end to end between a test copy of the Mac app and the iOS Simulator: pairing, sync both ways, live edits, the gestures. They have **not** been tested on a real iPhone, over Apple's peer-to-peer Wi-Fi, or over ZeroTier.

Repo: `git@github.com:FrankWhoee/paper.git`, branch `main`. `build/` is gitignored. `./build.sh --install` copies the app to /Applications.

## Requirements (from the user)

- Spacious, minimal interface: just the text and a cursor.
- Accepts Markdown but **does not render it while writing**; rendering happens only on request (⌘E).
- Monospace font, with Times New Roman as an option (Mac: View → Times New Roman; iPhone: Settings → Paper → Font). `body.serif` swaps `--font` and bumps the size; the native side calls `window.paperSetFont(name)`, and the iPhone re-applies its Settings value on every activation.
- Focus mode: highlights the current sentence and fades all other text.
- Performant.
- Save and write multiple articles/essays; browse them easily but simply.
- Its own standalone app, separate from the browser.
- An iOS app that syncs with the Mac with no backend: peer to peer when nearby, and over ZeroTier from afar, with the Mac as the source of truth.

## Architecture

```
web/index.html     The entire editor UI — HTML/CSS/JS in one file, no dependencies, no build step. Shared by both apps.
app/main.swift     Mac shell: NSWindow + WKWebView, menus, file storage bridge, sync hub.
desktop/           Windows/Linux shell in Go (webview_go: WebView2 / WebKitGTK). See "Windows and Linux" below.
.github/workflows/build.yml  CI: builds Mac (universal), Windows and Linux (x86_64 + arm64) on every push; a v* tag publishes a release.
app/Publish.swift  File → Publish to Site (Mac only): marker parsing, writing essays/<name>.md, copying images. Foundation only.
app/Info.plist     Bundle metadata (id com.frankwhoee.paper, min macOS 11).
shared/Sync.swift  DocStore (the .md files), SyncHub (Mac), SyncPeer (iPhone), wire protocol. Compiled into both apps.
ios/               Paper.xcodeproj (hand-written, no generator) + Paper/AppDelegate.swift, Info.plist, Settings.bundle, Assets.xcassets.
tests/             synctest.swift + run.sh: a hub and two peers in one process over loopback.
build.sh           swiftc → build/Paper.app; --install copies to /Applications.
```

Why this shape: a thin Swift wrapper over the system WebKit gives a small (few MB), fast-launching native app without Electron. Keep it dependency-free.

### Storage

- Documents are plain `.md` files in `~/Documents/Paper/`. The id is the filename stem (`YYYY-MM-DD-HHMMSS`, set at creation and never renamed). Titles are derived from the first non-empty line (a leading `#`, `>` or `-` is stripped).
- JS talks to Swift through `window.webkit.messageHandlers.paper.postMessage({op, ...})`, which returns a Promise (`WKScriptMessageHandlerWithReply`). Ops: `list`, `read`, `write`, `trash`, `getPref`, `setPref` (plus `addImage`, `syncStatus`, and `publish` on the Mac). Prefs live in `UserDefaults` under `pref.<key>`; the current keys are `site` (Mac: the website folder for Publish), `last` (the last open doc id), `focus`, `spell`, `spelling` (Mac: `en_CA` or `en_US`), `font` (`mono` or `serif`) and `appearance` (`system`, `light` or `dark`). Appearance is applied natively (`NSApp.appearance` on the Mac, the window's `overrideUserInterfaceStyle` on the iPhone) and the page's `prefers-color-scheme` CSS follows it.
- When `index.html` is opened in a plain browser (no bridge), it falls back to `localStorage` with the same API. This is handy for quick UI iteration: just open the file in a browser.
- macOS "smart dashes" are off: the Mac sets `WebAutomaticDashSubstitutionEnabled` to false at launch (Frank asked; `--` turning into — broke `<!--` marker lines). On the iPhone, the keyboard's Smart Punctuation setting still applies.
- Autosave runs 500ms after typing stops, and also on window blur, before unload, and on quit (`applicationShouldTerminate` awaits `window.paperFlush()` through `callAsyncJavaScript`).
- **Images** live in `images/` inside the documents folder. Pasting or dropping an image in the editor sends it to native (`addImage` op, base64), which saves it as `<cleaned-up original name>-<6 random hex>.<ext>` and returns `images/…`; the page inserts `![](images/…)` on its own line (a drop goes after the line under the pointer). Image files are never changed after they're added. The rendered view loads any non-web image path through the `paper-img://f/<encoded path>` URL scheme (`ImageScheme` in each app, `DocStore.imageFile`): relative to the documents folder, or, on the Mac only, absolute. In a plain browser, images are kept in localStorage as data URLs. Max 32 MB each.
- If you leave a document while it's empty, it is trashed. In the app, a trashed document goes to the macOS Trash.
- On iOS, documents are `.md` files in the app's Documents folder (visible in the Files app); deleted ones move to `Application Support/Trash`. The bridge ops are the same.
- `PAPER_HOME=/some/dir` (Mac, for testing) puts documents in `$PAPER_HOME/docs`, sync state in `$PAPER_HOME/sync.json`, and prefs in a separate defaults suite, so a test run never touches the real ones. Adding `PAPER_PAIR=1` starts pairing at launch and prints the code to stderr. Run a *copy* of the app with a different bundle id so the window position isn't shared either.

### Publish (`app/Publish.swift`, Mac only)

- Added 2026-12-10 so Frank's essays reach his website (`~/Projects/FrankWhoee.github.io`) without copy-pasting. A document opts in with a line of its own: `<!-- publish: <name> -->` (names `[A-Za-z0-9_-]+`, so nothing can land outside `essays/`).
- File → Publish to Site (no key equivalent) asks the page for `window.paperCurrent()` after `paperFlush()`; ⇧⌘P in the page flushes and sends the `publish` op. Both end in `AppDelegate.publish(id)`, which toasts the result.
- It writes the text minus marker lines (LF, one trailing newline) as a script, `<site>/essays/<name>.md.js` (`window.essayMarkdown = <JSON string>;`, `Publish.script`). There's no `.md` copy: the page loads the script with a `<script>` tag so it also works opened from disk (file:// blocks fetch). It copies each `images/…` the text shows into `<site>/images/`, skipping ones already there (images never change once added). Image paths stay `images/…`; the site's `js/essay.js` rewrites them to `../images/` and, for `essays/<name>.html`, loads `<name>.md.js`. The toast also mentions missing pictures and a missing `essays/<name>.html` page.
- `<!-- next: <name> -->` adds `window.essayNext = {name, title, cover}` (or `null`) to the script for the page's Keep reading card. Title: the Paper document marked `publish: <name>`, else the site's `essays/<name>.md.js`. Cover: `<site>/essayAssets/<name>.*` or `<name>_cover.*` (jpg/jpeg/png/webp/gif, any case), as `../essayAssets/…`. Problems (no such essay, no cover, no page) go in the toast; an unknown essay means no card.
- The site folder is the pref `site` (a path), chosen with an NSOpenPanel on first publish or File → Choose Website Folder…; it must contain `essays/`.
- Lines that are only an HTML comment are skipped by the rendered view (`RE.comment`) and by titles (`titleOf`, `docTitle`).
- On the iPhone ⇧⌘P toasts "publish from the Mac" (no `publish` op there).
- Tests: `tests/publish.sh` (unit tests in `$TMPDIR`; with `~/Documents/Paper <site>` it also re-publishes the real essays into a temp folder and compares with the site's `.md.js` files). Run it outside the sandbox: `atomically:` writes go through a system temp folder.

### Sync (`shared/Sync.swift`)

- **Topology:** the Mac is a hub and the source of truth; phones only talk to the Mac. The Mac listens on TCP 47913 (any port if taken) and advertises `_paper._tcp` over Bonjour with `includePeerToPeer` (AWDL works with no shared Wi-Fi).
- **Security:** TLS 1.2 with a pre-shared key, cipher `TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256` (verified to work in Network.framework). The ECDHE part means a recorded pairing session can't be brute-forced offline. One random 32-byte key per Mac, kept in `~/Library/Application Support/Paper/sync.json` (0600) with the Mac's id.
- **Pairing:** File → Pair iPhone… (a menu item with no key equivalent) opens a second listener for 2 minutes on TCP 47914, advertised as `_paper-pair._tcp`, keyed by SHA-256 of the 6-digit code; the code is shown in a toast. The phone finds it by Bonjour, or by probing 47914 at the Mac address from Settings (the ZeroTier path), asks for the code (`window.paperAskCode`), and receives the long-term key, the Mac's id, name and IP addresses. Five wrong codes end pairing. Don't re-set `NWListener.service` after the listener starts: it fails with `ServiceNotRunning`.
- **Protocol:** 4-byte big-endian length + JSON. Phone → Mac: `hello`/`manifest` (Mac flushes its editor and replies with `{id: hash}` for every doc plus its addresses), `get`, `put {id, base, text}`, `del {id, base}`. Mac → phone: `poke` (something changed; sync again). The manifest also lists `images` (file names); after the documents, the phone `getimg`s the ones it lacks and `putimg`s the ones the Mac lacks (base64). Images are never deleted by sync. The hash is the first 16 bytes of SHA-256, hex.
- **Reconcile (on the phone):** per doc, L = local hash, R = Mac hash, B = hash at last sync (`bases` in the phone's `sync.json`). L == R: done. R == B: push (or delete) ours. L == B: pull (or delete) theirs. Both changed: a delete loses to an edit; two edits keep both, with the Mac's text keeping the id and ours saved as a new doc whose first line gets " (from iPhone)". The Mac applies `put`/`del` only if its current hash equals `base` (compare-and-swap), so a race becomes a conflict, never a lost edit.
- **When:** the phone syncs on becoming active, 1s after each local save, and on `poke`. Going to the background it pushes once inside a background task, then disconnects. The Mac pokes phones 0.4s after its own editor saves. Each side calls `window.paperExternal(ids)` so the editor reloads a document changed elsewhere (only if it has no unsaved typing).
- **Addresses tried by the phone:** Bonjour results whose TXT `id` matches the paired Mac, the Settings "Mac address" (`syncHost`, `host` or `host:port`), and the addresses the Mac last reported. The first TLS connection to come up wins.
- **Status:** the documents list shows one faint line at its foot (`#syncst`, hidden while a toast shows). The page asks with the `syncStatus` bridge op when the list opens, and native pushes changes with `window.paperSync(status)`. Mac: `SyncHub.status()` lists up to 3 devices by name with connected/last-seen (`seen` in the Mac's `sync.json`). Phone: `SyncPeer.status()` gives paired, Mac name, `state` (connecting / connected / syncing / offline / rejected / stopped; "offline" once the first connection round has failed; "rejected" when the Mac answers the handshake with a bad-MAC alert, i.e. the phone holds another Mac's key, and the phone then looks for pairing again) and `lastSync` (the phone's `sync.json`).
- **Tests:** `tests/run.sh` (needs local ports and Bonjour, so run it outside a sandbox) covers pairing, edits both ways, deletes, conflict copies, delete vs edit, offline edits, a wrong code, a 400k document, the status reports and images both ways. It copies `synctest.swift` to a `main.swift` before compiling, since newer Swift allows top-level code only there.

### Windows and Linux (`desktop/`)

- Added 2026-12-10. `main.go` + `store.go` reimplement the bridge ops (`list`, `read`, `write`, `trash`, `addImage`, `getPref`, `setPref`; `syncStatus` returns null) with the same on-disk layout: `<Documents>/Paper/*.md` (Linux reads `XDG_DOCUMENTS_DIR`), `images/`, prefs as JSON in the user config dir (`Paper/prefs.json`). `PAPER_HOME` works as on the Mac. No sync, no Publish, no menus (so no font/appearance choice yet).
- The page is served from `http://127.0.0.1:<random port>/<random token>/` by an in-process server, which also serves images at `img/<encoded path>` (the page uses `window.paperImgBase` instead of `paper-img://`). `index.html` is embedded with `go:embed`; `desktop/build.sh` copies it from `web/` first (the copy is gitignored).
- A script injected before the page (`shim` in main.go) sets `window.paperBridge` (the page prefers it over WebKit's handler), opens http/mailto links with the system browser and stops all other navigation, and defines `paperClosing()` (flush, then quit).
- Closing the window: `native_linux.c` catches GTK `delete-event`, `native_windows.c` subclasses the HWND for `WM_CLOSE`; both call `closeRequested()`, which runs `paperClosing()` and quits after 3s regardless. Linux also turns on WebKitGTK spell checking (`en_CA`, or `en_US` from the `spelling` pref); Windows spell check is WebView2's own. Trash: freedesktop Trash on Linux, Recycle Bin (`SHFileOperationW`) on Windows.
- webview_go asks pkg-config for `webkit2gtk-4.0`; `desktop/build.sh` aliases it to 4.1 when only 4.1 exists. CI builds Linux on Ubuntu 22.04 for an older glibc.
- It also builds and runs on a Mac (`native_darwin.go`, no close hook) for testing: `PAPER_HOME=… PAPER_TEST_JS='…' build/paper` runs a script after load, with `paperLog(s)` printing to stderr and `paperNative(msg)` the bridge; end it with `window.paperClosing()`.
- Icons (the "paper," logo, made 2026-12-18): Windows links `desktop/icons/paper.ico` into the .exe as resource 32512 (IDI_APPLICATION, which webview loads for its window class), compiled by `windres` in `desktop/build.sh`; Linux sets the window icon from the embedded `icons/paper.png` and `install.sh` installs `linux/paper.png` into the hicolor theme (`Icon=paper`). The Mac uses `app/AppIcon.icns`, the iPhone `ios/Paper/Assets.xcassets/AppIcon.appiconset`.
- Not yet run on real Windows or Linux by hand, only built by CI.

### iOS app (`ios/`)

- The same `index.html` in a WKWebView. Status bar and home indicator hidden; `contentInsetAdjustmentBehavior = .never` and the page pads with `env(safe-area-inset-*)`.
- The keyboard's form bar (∧ ∨ ✓) is removed by giving WKWebView's content view a runtime subclass whose `inputAccessoryView` is nil (`hideKeyboardBar`).
- Settings.bundle: "Mac address" (`syncHost`) and "Forget this Mac" (`syncForget`, applied on next activation).
- Touch (in `index.html`, only when the device has touch): swipes move along documents ← editor → rendered view (swipe right in the editor → documents, swipe left → rendered view; the opposite swipe goes back), two-finger tap → focus mode (iOS may send `touchcancel` instead of `touchend` for it). Below 700px wide the column is the full width minus 22px margins and the font is 16px (smaller makes iOS zoom on focus). `keepCaretInView` uses `visualViewport` so the keyboard doesn't hide the caret.
- Debug builds log sync events with `NSLog("paper-sync …")`; read them with `xcrun simctl spawn <device> log stream --predicate 'eventMessage CONTAINS "paper-sync"'`.
- In the Simulator, resolving a Bonjour service sometimes hangs and a relaunched app may get no browse results; set `syncHost` to 127.0.0.1 (`xcrun simctl spawn <device> defaults write com.frankwhoee.paper syncHost 127.0.0.1`) to test through the address path.

### Editor rendering (the performance-sensitive part)

- A transparent `<textarea id="ed">` (only its caret is visible) sits exactly on top of `<div id="mirror">`, which draws the text. Both must keep **identical font, line-height, wrapping and padding**, or the caret drifts. The `#mirror, #ed` CSS rule is shared on purpose.
- The mirror has **one `div.l` per hard line**. On input, `syncLines()` diffs the old and new lines by common prefix/suffix and rebuilds only the changed lines. Only the caret's line is split into spans (`.dim` / `.cur` / `#caret`), and the previous caret line is restored from `el._t`. Benchmark: 52 keystrokes on a 275k-character document took ~250ms total, about 5ms per keystroke. Don't regress to re-rendering the whole document per keystroke.
- Focus mode is CSS only: `body.focus .dim { color: var(--dim) }`. With focus on, it also uses typewriter scrolling (caret kept at ~42% of the viewport height) and a larger top padding.
- Sentence detection is `sentenceRange(line, col)`. It works within a line; a sentence ends at `.`, `!`, `?` or `…` (plus any closing quotes/brackets) followed by whitespace. Decimals like `3.14` don't break a sentence.

### Views and keys (handled in JS)

| Key | Action |
|---|---|
| ⌘O | document list (type to filter titles, ↑/↓, Enter opens; Enter on a non-matching query creates a document titled with it; Esc goes back), with the sync status in faint text at the bottom |
| ⌘N | new document |
| ⌘. | toggle focus mode (persisted) |
| ⌘E | toggle rendered Markdown view, opened at the place being read: the caret's line if it's on screen, else the line a third of the way down (rendered blocks carry `data-l`, their source line). Esc, or typing any character, returns to editing: to exactly where you were, or, if you scrolled the rendered view, to the text that was a third of the way down it |
| ⌘I | word count and stats toast (words, characters, sentences, paragraphs, reading time; with a selection, its word count) |
| ⌘F | find in the document: a faint field at the foot of the window (the only UI that isn't text; Frank asked for it). Case-insensitive, "n of m" beside it, the current match boxed (`#hit`, positioned from the mirror's text like the caret). Enter / ⌘G next, ⇧Enter / ⇧⌘G previous; Esc returns to the text with the match selected. A short selection becomes the query. ⌘G with the field closed reopens it at the next match |
| ⌘; | spell check on/off (pref `spell`, on unless `0`; iPhone: Settings → Paper → Spell Check, re-applied on activation via `window.paperSetSpell`). Misspellings get WebKit's own underline, drawn by the transparent textarea, so it lines up with the mirror. No autocorrect (`autocorrect="off"`). Spelling is Canadian English unless Edit → Spelling → US English is chosen on the Mac (`applySpelling` sets `NSSpellChecker.shared` to `en_CA` or `en`, with automatic language detection off, then `window.paperRecheck()`). On the iPhone the spelling follows the keyboard's language; iOS gives the page no say. The Mac sets the `WebContinuousSpellCheckingEnabled` default at launch, since WKWebView checks nothing otherwise. WebKit only checks text typed since focus, so `recheck()` flips `spellcheck` off and, a frame later, on with a blur/focus whenever a document opens or spell check is turned on; that checks the whole document |
| ⌘S | flush the save now |
| ⇧⌘P | publish the open document to the website (see Publish) |
| ⌘/ | shortcut hint toast |
| ⌘⌫ | in the list: delete the selected document (press twice to confirm) |

**Important:** don't add these as `NSMenu` key equivalents in Swift. Menu key equivalents swallow the keystroke before WebKit sees it. The Swift menu only defines standard items plus Paper → Restart Paper (quits, saving as usual, then a small shell waits for the process to exit and `open`s the same bundle, so a newly installed build takes over; under PAPER_HOME it passes that along with `open --env`) (Quit, Hide, Close, Undo/Redo/Cut/Copy/Paste/Select All, Full Screen, Minimize). The Edit menu has to exist for copy/paste/undo to work in WKWebView.

The Markdown renderer is a small hand-written one in `index.html` (`markdown()` / `inline()`): headings, emphasis, code, fenced blocks, lists, task lists, quotes, links, images, hr and GitHub-style tables (header row, `|---|:--:|` delimiter row with alignment, rows until a blank line or a line without `|`; `\|` is a literal pipe and pipes in `code` don't split cells; wide tables scroll sideways). Rows fenced in pipes (`| a | b |`) need no delimiter row: two or more with the same cell count make a header-less table. A table with an image in it (`.pics`) spreads its columns evenly, centres everything and drops the rules, for pictures side by side with captions in the row below. It escapes HTML, and `javascript:`/`data:` URLs (other than images) are neutralised. Links in the rendered view open in the default browser via `decidePolicyFor`.

## Likely problems when you first build

- **Swift concurrency / SDK signature mismatches.** `AppDelegate` is `@MainActor`, and `build.sh` passes `-swift-version 5`. With newer SDKs the `WKScriptMessageHandlerWithReply` method may need `replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void`, and `decidePolicyFor`'s handler may need `@MainActor @Sendable`. Match whatever the compiler asks for.
- `callAsyncJavaScript(_:arguments:in:in:completionHandler:)` needs macOS 11+. The function body returns `true` so the result isn't nil.
- `web.setValue(false, forKey: "drawsBackground")` is private KVC. If it crashes, remove it, or use `web.underPageBackgroundColor` (macOS 12+).
- The first launch triggers the macOS "access Documents folder" prompt. That's expected.

## Verify

- The window opens with no visible chrome other than the transparent titlebar, and the colours follow light/dark mode.
- Typing shows the caret exactly where the text is, including on soft-wrapped lines and after emoji or CJK text. If it misaligns, check that the font metrics of the textarea and mirror are identical.
- ⌘Z/⇧⌘Z, copy/paste and ⌘A work in the editor. Tab inserts 4 spaces and undo still works afterwards.
- ⌘. fades everything except the current sentence, and moving the caret moves the highlight.
- ⌘E renders the Markdown; Esc returns to the same scroll position.
- ⌘O lists documents newest first, filtering works, and the files appear in `~/Documents/Paper`.
- Quitting right after typing doesn't lose text.
- Pasting a very long document (around 100k+ characters) keeps typing smooth.
- Sync: File → Pair iPhone… shows a code; the phone asks for it; documents appear on both sides; an edit on either side shows up on the other within a couple of seconds; editing the same document on both while apart produces a "(from iPhone)" copy.

## Conventions

- Keep `web/index.html` a single self-contained file: no frameworks, no CDN, no build step. It runs in four shells (Mac, iPhone, Windows/Linux, plain browser), so test bridge changes against `desktop/` too.
- The visual language is monospace, a warm off-white or near-black background, low-contrast faint UI text, and transient toasts instead of persistent UI.
- Ask Frank before adding visible UI elements.
