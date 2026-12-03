# Midgar for macOS

A quiet, private place to write and read your own books — the macOS edition of
[Midgar](https://github.com/StudioCrimson-dev/Midgar), built natively in
Swift and SwiftUI. It runs natively on Apple Silicon and Intel Macs, no
emulation or compatibility layers.

Organise long-form writing into books and chapters, write in Markdown with
inline pictures, and read it back in a clean, book-like view. Everything stays
on your Mac. There are no accounts, no sync and no network connections.

> **Works with the Windows and Arch Linux versions.** All three apps share the
> same library format, so backups (`.midgar`) and Markdown exports (`.zip`)
> move freely between macOS, Windows and Linux in every direction.

---

## Install

1. Download `Midgar-<version>.dmg` from the repository's **Releases** page (or,
   for test builds, **Actions** → the latest successful **Build** run →
   **Artifacts**).
2. Open the `.dmg` and drag **Midgar** into **Applications**.
3. Open it the first time as described below.

Requirements: macOS 13 Ventura or newer, on Apple Silicon or Intel.

### Opening Midgar the first time

Midgar isn't signed with an Apple Developer ID yet, so macOS's Gatekeeper
blocks the first launch with a message such as *"Midgar" cannot be opened
because Apple cannot check it for malicious software*. You only need to
approve it once; after that it opens normally.

**macOS 14 Sonoma and earlier — right-click to open:**

1. In **Finder**, open **Applications**.
2. **Right-click** (or Control-click) **Midgar** and choose **Open**.
3. In the dialog that appears, click **Open** again.

**macOS 15 Sequoia and newer** — Apple removed the right-click shortcut, so
use System Settings instead:

1. Double-click **Midgar**. When macOS refuses to open it, click **Done**
   (or **OK**).
2. Open **System Settings → Privacy & Security** and scroll down to the
   **Security** section.
3. Next to *"Midgar" was blocked to protect your Mac*, click **Open Anyway**,
   then confirm with your password or Touch ID.

<!-- When Midgar is signed and notarised with a Developer ID, this whole
     "Opening Midgar the first time" section can be removed. -->

## Updating

Midgar never checks for updates by itself (it makes no network connections),
so updating is a quick manual step. Your library is never touched by an
update — it lives in `~/Library/Application Support/Midgar`, separate from the
app.

1. Quit Midgar (`⌘Q`) — it will ask to save any unsaved chapter.
2. Download the newest `Midgar-<version>.dmg` from the **Releases** page and
   open it.
3. Drag **Midgar** into **Applications** and choose **Replace** when asked.
4. Open the new version the way you opened the first one (see
   [Opening Midgar the first time](#opening-midgar-the-first-time)). Because
   Midgar isn't signed with a Developer ID yet, macOS asks you to approve each
   new version once.

To check which version you have, choose **Midgar → About Midgar** in the menu
bar.

**Get notified about new versions:** on the repository page click
**Watch → Custom → Releases**. GitHub will then email you when a new release
is published.

**Optional — before a big update**, make a backup with *File → Back Up
Library…* (`⇧⌘B`). Midgar also keeps a daily snapshot automatically.

## Features

- **Library** — your books in the sidebar with their covers. Drag to reorder.
  Books without a cover get a typographic one.
- **Books & chapters** — a chapter column beside the reader; drag to reorder.
  **Information chapters** (notes, glossaries, worldbuilding) are tagged
  `INFO`, left out of the numbering and counted separately.
- **Reader** — typeset reading view with previous / next chapter, adjustable
  text size, serif or sans-serif text, light and dark mode following macOS,
  and your system accent colour.
- **Editor** — Markdown with a formatting toolbar and *Format* menu,
  **Write / Preview**, spell-checking, undo, word and character counts, and an
  unsaved-changes guard (switching chapters or quitting always asks).
- **PDFs** — *Import PDFs into Book…* (`⌥⇧⌘I`) adds each PDF as its own
  chapter, tagged `PDF`. The file is stored byte-for-byte inside the
  library — never converted — and opens in a viewer built on PDFKit (the
  engine behind Preview): continuous scrolling, page thumbnails and outline,
  zoom and fit, find, text selection, working links and password-protected
  files. Midgar remembers the page and zoom you left each PDF at.
  *Save a Copy…* gives you back the original file; *Open in Another App*
  hands it to Preview or your default PDF app. PDFs can also be inserted into
  any chapter from the editor; they appear as a card with a preview of the
  first page, and clicking it opens the PDF in its own window.
- **Pictures** — paste, drag-and-drop or insert. Large photos are downscaled;
  HEIC photos from iPhone are converted so other Midgar apps can show them.
- **Search** — the search field at the top of the sidebar searches book
  titles, descriptions, chapter titles and chapter text.
- **Import / export** — import `.md` files as chapters (select their pictures
  too); export a book or the whole library as a Markdown zip and import it
  back; full-library backup and restore.

## Keyboard shortcuts

| Shortcut     | Action                          |
|--------------|---------------------------------|
| `⌘N`         | New book                        |
| `⇧⌘N`        | New chapter                     |
| `⌘E`         | Edit chapter                    |
| `⌥⌘↑` / `⌥⌘↓`| Previous / next chapter         |
| `⌃⌘↑` / `⌃⌘↓`| Move chapter up / down          |
| `⌥⌘D`        | Edit book details               |
| `⌥⌘I`        | Import Markdown into the book   |
| `⌥⇧⌘I`       | Import PDFs into the book       |
| `⇧⌘B`        | Back up library                 |
| `⌥⌘F`        | Search the library              |
| `⌘+` / `⌘-` / `⌘0` | Reader text size          |
| `⌘S`         | Save chapter                    |
| `⎋`          | Close the editor                |
| `⇧⌘P`        | Toggle Write / Preview          |
| `⌘B` / `⌘I`  | Bold / italic                   |
| `⌘K`         | Insert link                     |
| `⇧⌘I`        | Insert pictures or PDFs         |
| `⌥⌘1` / `⌥⌘2`| Heading / subheading            |
| `⌘'`         | Quote                           |

## Your data

```
~/Library/Application Support/Midgar/library.db    your whole library (one SQLite file)
~/Library/Application Support/Midgar/snapshots/    automatic daily snapshots (last 7)
~/Library/Application Support/Midgar/safety/       copies made before a restore
```

(*File → Show Library in Finder* opens that folder.)

- **Crash-safe:** every change is a transaction (write-ahead log, full sync),
  so a crash or power cut can't leave a half-saved chapter.
- **Private:** the folder and database are readable only by your user account.
- **Backups:** *File → Back Up Library…* (`⇧⌘B`) writes a single `.midgar`
  file — copy it to an external drive, your NAS or your own cloud storage.
  Midgar never uploads anything. *Restore from Backup…* checks the file is
  intact and saves a safety copy of your current library first. Don't copy
  `library.db` by hand while Midgar is running. Time Machine backups of the
  folder also work.
- Set the `MIDGAR_DATA_DIR` environment variable to keep the library
  somewhere else.

## Privacy

- No network code, telemetry or update checks.
- The reader is a WebKit view with JavaScript disabled, a non-persistent data
  store, a content rule that blocks every web request, and a strict
  Content-Security-Policy. Pictures come from the local library through the
  app itself.
- **Remote images are never loaded**; `![](https://…)` shows a note instead.
- Links open in your browser only when you click them.
- Raw HTML in Markdown is shown as text, never rendered.

## Building

```
Sources/MidgarCore/     storage, Markdown renderer, zip, import/export (cross-platform Swift)
Sources/Midgar/         the SwiftUI app
Tests/MidgarCoreTests/  XCTest suite, including Arch Linux interop fixtures
packaging/              Info.plist and the app icon
scripts/make-app.sh     builds Midgar.app (universal), the .dmg and a .zip
.github/workflows/      CI: core tests on Linux, app build + walk-through on macOS
```

On a Mac with Xcode 15 or newer:

```bash
swift test                      # core tests
swift run Midgar                # run the app from source
scripts/make-app.sh 2.0.0       # build dist/Midgar.app, .dmg and .zip
```

The core library and its tests also build on Linux (`swift test`).

## License

Midgar is free software, licensed under the **GNU General Public License,
version 3 or (at your option) any later version** (GPL-3.0-or-later).

```
Copyright (C) 2026 Studio Crimson

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with
this program (see `LICENSE`). If not, see <https://www.gnu.org/licenses/>.

The name "Midgar" and the Midgar icon identify the official apps. If you
distribute a modified version, please give it a different name and icon so
people can tell it apart from the original.
```
