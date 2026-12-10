# Stoneworks PDF Viewer

A PDF reader for Android and Windows, built with Flutter and PDFium (via [`pdfrx`](https://pub.dev/packages/pdfrx)).

## Download

Get the latest version from [Releases](../../releases/latest):

- **Windows:** download `stoneworks-pdf-viewer-windows-x64.zip`, unzip it anywhere and run `stoneworks_pdf_viewer.exe`. To open PDFs with it by default: Settings → Opening PDFs → **Make default**.
- **Android:** download `stoneworks-pdf-viewer-android.apk` on your phone and open it (allow installing from your browser or file manager when asked).

## Features

| Feature | How it works |
|---|---|
| Original colors | The "Original" theme shows pages exactly as a browser or other PDF app would; the app around them follows the device's light/dark mode. |
| True dark mode / AMOLED / sepia | Each page is recolored per pixel: white becomes the background color, black becomes the text color. Hues are kept, so red text and blue links stay red and blue. |
| Original image colors | The positions of images on each page are read through PDFium and those areas are not recolored. A page that is one big image (a scan) is recolored like text. |
| Custom text and background colors | "Stoneworks" (navy page, cream text) is the default; two editable custom themes with presets, RGB sliders and a hex field. |
| Match device theme | Optional: pick one theme for light mode and one for dark mode; pages switch when the phone or PC does. |
| Images on recolored pages | Art keeps its colors. Cut-out art with transparency is placed on the recolored page as it is, so no white is left around or inside it. For art without transparency, white boxes and anti-aliased white edges around cut-out art are removed, and labels next to pictures are recolored like other text. |
| Open with | Windows: listed in Explorer's "Open with"; a second file opens as a tab and brings the window to the front. Android: listed in other apps' "Open with". Opened files are added to the library as links. |
| Changed files | Opening a PDF that is already in the library opens that book instead of adding it again. If the content is different (the file was edited, or it is a newer download with the same name), the app asks whether to update the book, keeping progress and bookmarks. **Don't ask again** remembers the answer; change it in Settings → Opening PDFs. |
| Page number | In the toolbar (click it to go to a page), and in a corner in full screen. |
| Fit page / fit width | Toolbar button, Ctrl+0 / Ctrl+2. |
| One or two pages | Toolbar button (⋮ menu on phones) or Ctrl+T shows two pages side by side. **First page on its own** (Page colors & cropping) pairs pages like a printed book: 1, 2–3, 4–5. |
| Rotate | Toolbar button or ⋮ menu, Ctrl+R / Ctrl+Shift+R. Remembered per book. |
| Library order | Hold a book and drag it (grid or list); the library switches to "My order". The ⋮ button (or right-click) opens the book menu. |
| Custom covers | Book menu → Change cover: an image (copied into the app's data folder) or any page of the PDF. |
| Automatic margin cropping | White borders are detected per page from a small render, then trimmed. |
| Collapsible chapter tree | Contents panel with expand/collapse; the current chapter is highlighted. |
| Internal hyperlinks | Links jump inside the document; web links open in the browser. |
| Back / forward navigation | Every jump (link, chapter, bookmark, search, go-to-page) is recorded. Alt+←/→, Backspace, mouse back/forward buttons, or the Android back gesture. |
| Full-text search | Results list with context, highlights on the page, next/previous. **Search all books** looks through every book in the library at once. |
| Copy text (PC) | Drag with the left mouse button to select text, also across pages, or double-click a word. Copy with Ctrl+C or right-click → **Copy**. Drag with the middle mouse button to move the page. |
| Reading progress | The exact scroll position is saved per book and restored on open. |
| Bookmarks | Per-book bookmarks you can rename, shown as a ribbon on the page. |
| Multiple tabs | Like a browser. Open tabs come back when you restart the app. |

### Library

- By default the library **stores links to your files, not copies of them**. Every entry remembers the file path and a fingerprint of its content (size plus a hash of the start and end of the file).
- If a file is moved or renamed, the entry is marked **Missing**. It is re-linked, keeping progress and bookmarks, when:
  - you open or add the file from its new location,
  - a watched folder scan finds it,
  - you use **Search folder** or **Locate file…**.
- **Libraries**: separate libraries, each with its own books and bookshelves. Switch with the title menu, or choose **All libraries** to filter and search across all of them.
- **Bookshelves**: the start page shows your bookshelves mixed with the books that are on no shelf. Hold a book and drag it onto a shelf; hold a shelf to move it. A shelf's cover shows its first books' covers, or an image you choose.
- Filters (Bookshelves / All / your bookshelves / Reading / Not started / Finished / Missing): hold a chip and drag it to reorder.
- Select several books to put them on a bookshelf, move them to another library, mark them finished, or remove them.
- Pinch (or Ctrl + mouse wheel) to change how many books fit in a row.
- PC: drag PDFs or folders from Explorer into the window to add them (drop them on a shelf to put them there); while reading, dropped files open as tabs.
- **Watched folders** (Settings): new PDFs are added and moved files are re-linked at startup.
- **Keep PDFs in the app** (Settings, off by default): added PDFs are copied into the app's own storage, so books keep working when the originals are moved or deleted. Removing such a book deletes only the app's copy.
- **Search inside books**: the 🔍 button with lines in the library toolbar (or **Search all books** in a book's Search tab) finds a word or phrase in every book, grouped by book with the page and context; tap a match to open the book right there. Each book's text is read once and kept, compressed, in the app's data folder, so later searches are instant. With **Prepare books for searching** on (Settings), new books are read in the background while the app is open. Big jobs ask first, can be stopped, and books over 5000 pages are skipped. **Settings → Search index** shows the space used and can clear it.
- On first start (and after an update that adds new options) the app asks which colors to read in, and whether to turn on search preparation and **Keep PDFs in the app**.
- **Library packages**: export a library, a bookshelf, or selected books as one `.stoneworks.zip` file with the PDFs (optional) and their reading data: progress, bookmarks, bookshelves and covers. Save it, or share it on Android. **Import library package…** on another device adds the books. Books it already has get the newer progress and any new bookmarks.

## Running

```sh
flutter run -d windows        # PC
flutter run -d <your-phone>   # Android, with USB debugging on
```

Builds:

```sh
flutter build windows --release          # build/windows/x64/runner/Release/
flutter build apk --release --split-per-abi   # smaller APKs in build/app/outputs/flutter-apk/
```

On Android, the app asks for **All files access**. It needs real file paths to link to your PDFs without copying them, because the system file picker only hands back temporary copies.

## Keyboard (PC)

| Keys | Action |
|---|---|
| Ctrl+F, F3 / Shift+F3 | Search, next/previous match |
| Alt+← / Alt+→, Backspace | Back / forward |
| Ctrl+C, Esc | Copy / clear the selected text |
| Ctrl+G | Go to page |
| Ctrl+B | Toggle bookmark |
| Ctrl+T | One page / two pages side by side |
| Ctrl+R / Ctrl+Shift+R | Rotate right / left |
| Ctrl + mouse wheel, Ctrl+= / Ctrl+-, Ctrl+0 | Zoom, fit width |
| Space / PgDn, PgUp, Home / End | Scroll |
| Ctrl+Tab, Ctrl+W, F11 | Switch tab, close tab, full screen |

On touch screens: pinch to zoom, double-tap to zoom, tap the left or right edge to scroll by a screen, tap the middle to hide the toolbars.

## Code map

- `lib/library_store.dart`: library, fingerprints, import, re-linking
- `lib/pdf/page_render.dart`: rendering, recoloring, margin detection
- `lib/pdf/cutouts.dart`: art with transparency, rendered as its own layer
- `lib/pdf/image_regions.dart`: image positions read from PDFium on its worker thread
- `lib/library_search.dart`, `lib/pdf/page_text.dart`: search inside all books and its text index
- `lib/reader/reader_controller.dart`: layout, zoom, history, search, bookmarks, progress
- `lib/reader/pdf_view.dart`: the scrolling page view, links and highlights
- `lib/reader/text_selection.dart`: selecting text with the mouse
- `lib/library/library_screen.dart`, `lib/reader/reader_screen.dart`: UI

Library data is saved as JSON in the app's data folder (shown in Settings).

## Testing without touching your library

Set `STONEWORKS_DATA_DIR` to a folder before starting the app. It then uses that folder for its library and settings, and runs as a separate window: it doesn't pass files to an already-open window or change the "Open with" registration. Set `STONEWORKS_PORT` as well (any free port) to test handing files to an open window.

## Licence

Copyright (c) 2026 Kamen Aleksandrov.

Licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE.md): you may use, change and share this app for any **noncommercial** purpose, as long as you keep the copyright notice. Commercial use (for example selling it or building it into a paid product) needs my permission.

Third-party components keep their own licences (PDFium, pdfrx and the other packages listed in `pubspec.yaml`).
