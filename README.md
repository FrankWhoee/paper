# paper

A minimalist writing app for macOS and iPhone. Just your text and a cursor.

![The editor: nothing on screen but the text](docs/screenshots/editor.png)

- Monospace (or Times New Roman: View menu on the Mac, Settings → Paper on the phone), spacious, nothing on screen but the words. Light or dark follows the system unless you pick one (View → Appearance on the Mac, Settings → Paper on the phone)
- Write in Markdown (tables included); it stays plain text until you ask to see it rendered
- Focus mode fades everything except the sentence you're writing
- Every document is a plain `.md` file in `~/Documents/Paper`
- Paste or drop an image and it's saved in `~/Documents/Paper/images`, with a `![](images/…)` line; ⌘E shows it. Paths to other images on your Mac work too
- Syncs with Paper on your iPhone directly, device to device: no server, no account

## A look around

| | |
|---|---|
| ![Focus mode in dark: only the current sentence is lit](docs/screenshots/focus.png) | ![The rendered view, with a table](docs/screenshots/preview.png) |
| **Focus mode** (⌘.) fades everything but the sentence you're on | **⌘E** renders the Markdown, tables included |
| ![The document list, newest first](docs/screenshots/list.png) | ![Find, with the match boxed](docs/screenshots/find.png) |
| **⌘O** lists your documents; type to filter or start a new one | **⌘F** finds in the document, with a count of matches |
| ![The editor in Times New Roman](docs/screenshots/serif.png) | <img src="docs/screenshots/phone.png" alt="Paper on the iPhone" width="200"> |
| Monospace by default, or Times New Roman | The same editor on the iPhone, synced with the Mac |

## Build

Requires macOS 11+ and the Xcode Command Line Tools (`xcode-select --install`).

```sh
./build.sh --install     # builds and copies Paper.app to /Applications
```

Or `./build.sh` and open `build/Paper.app`.

## Keys

| Key   | Action                                 |
|-------|----------------------------------------|
| ⌘O    | documents — type to filter, ↑↓, Enter  |
| ⌘N    | new document                           |
| ⌘.    | focus mode                             |
| ⌘E    | render markdown (Esc or type to return)|
| ⌘F    | find (Enter / ⌘G next, ⇧⌘G previous, Esc back to the text) |
| ⌘;    | spell check on/off (on by default; Canadian English, or US under Edit → Spelling) |
| ⌘S    | save now (it also saves as you type)   |
| ⇧⌘P   | publish to your website (see Publish below) |
| ⌘/    | show shortcuts                         |
| ⌘⌫    | in the document list: delete (press twice; goes to Trash) |

In the document list, typing a name that doesn't exist and pressing Enter starts a new document with that title.

**File → Show Documents Folder** opens `~/Documents/Paper` in Finder. Any `.md` file you drop there shows up in the list.

## Publish

To put a document on your website, add a hidden line anywhere in it (the
bottom keeps it out of the title; the rendered view never shows it):

```
<!-- publish: how_to_get_skinny -->
```

Then **File → Publish to Site** (or ⇧⌘P) saves and writes the text, minus that
line, to `essays/how_to_get_skinny.md.js` in your website folder (the Markdown
as a script, so the page also opens straight from disk), and copies the
pictures it shows into the site's `images/` folder. The first time, it asks for
the website folder (the one with `essays/` in it); **File → Choose Website
Folder…** changes it. Names are letters, digits, `-` and `_`.

To end the essay with a "Keep reading" card for another one, add a second line:

```
<!-- next: what_beauty_feels_like -->
```

The card takes that essay's title (from its Paper document, or from the site if
it's already published) and its cover from the site's `essayAssets/` folder
(`what_beauty_feels_like.jpg` or `what_beauty_feels_like_cover.jpg`). Nothing is
committed or pushed: that's still up to you. Publishing is Mac only.

## iPhone

Open `ios/Paper.xcodeproj` in Xcode, choose your iPhone as the run destination,
pick your Apple ID under *Signing & Capabilities → Team*, and press Run. With a
free Apple ID the app has to be reinstalled from Xcode every 7 days; a paid
developer account makes that a year.

On the phone there are no keys, so:

| Gesture | Action |
|---|---|
| swipe right | documents (swipe left to go back) |
| swipe left | render markdown (swipe right to go back) |
| two-finger tap | focus mode |

A hardware keyboard gets the same ⌘ shortcuts as the Mac.

## Sync

The Mac is the source of truth; phones sync with it directly.

1. On the Mac: **File → Pair iPhone…** shows a 6-digit code for two minutes.
2. Open Paper on the iPhone; it asks for the code. That's it.

After that, whenever Paper is open on the phone and the Mac is awake with Paper
running, they sync within a second or two, and edits stream across while both
are open. Nearby, they find each other on their own (same Wi-Fi, or Apple's
peer-to-peer Wi-Fi when there's no shared network). From farther away, put the
Mac's address on a network you share, such as its ZeroTier IP, in
**Settings → Paper → Mac address**.

The bottom of the documents list says how sync is doing: on the phone, whether
it's connected to the Mac or when it last synced; on the Mac, which phones are
connected or when each last synced.

If a document was changed on both sides since the last sync, both versions are
kept: the Mac's keeps the document and the phone's becomes a new one titled
"… (from iPhone)". Nothing is overwritten.

Connections are encrypted (TLS with a key only your devices share). iOS doesn't
let apps sync in the background, so the phone catches up whenever you open it.

## Layout

```
web/index.html     the editor, shared by both apps (also runs in a plain browser, saving to localStorage)
app/main.swift     Mac shell: window, menus, file storage, sync hub
app/Publish.swift  File → Publish to Site
shared/Sync.swift  documents on disk, pairing and sync (Mac and iPhone)
ios/               iPhone/iPad app (Xcode project)
tests/run.sh       sync tests over loopback
tests/publish.sh   publish tests
build.sh
```
