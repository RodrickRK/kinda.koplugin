# Kinda

A Kindle-like home screen, library, reading toolbar, settings and control centre for [KOReader](https://koreader.rocks).
Kinda is a plain KOReader plugin: no patches, no other plugins needed.

| Home | Library | Reading toolbar | Aa |
|---|---|---|---|
| ![Home](screenshots/home.png) | ![Library](screenshots/library.png) | ![Toolbar](screenshots/toolbar.png) | ![Aa sheet](screenshots/aa-sheet.png) |

## What it adds

- **Home screen.** It opens when KOReader starts and when you close a book.
  - Clock, battery and a search box.
  - **Your library:** your current book plus your two most recent.
  - **Up next:** your *To Be Read* collection, followed by unread books.
  - **New in your library:** the five newest books.
  - Tap a cover to open the book. Long-press a cover for KOReader's book menu.
- **Bottom bar.** Home | current book cover | Library, on both Home and the Library. The cover sticks out above the bar. Tap it to carry on reading.
- **Library**, which is KOReader's file browser restyled:
  - The same clock row and search box as Home. ⋮ opens a Kindle-style menu: Settings, Collections, Reading history, Select books, New folder, Go to top folder, Folder shortcuts, a random book and More options… (KOReader's folder menu).
  - **ALL | READING | FINISHED** quick filters.
  - **FILTER** by status (Unread, Reading, On hold, Finished).
  - **SORT** by title, author, series, recently read, date added or file name, with a reverse option.
  - A scrollbar and page number replace the arrow buttons. Tap the bar to jump, or swipe to turn pages.
- **Reading toolbar.** Tap the middle or top of a page to open it.
  - **Top:** ‹ Home, **Aa**, Go To, Pages, Search, Bookmark and ⋮ (Settings).
  - **Bottom:** chapter, page and %, time left in the chapter (from KOReader's reading statistics, or pages left), and a page slider with a tick at each chapter.
  - Tap the page or press Back to close it.
- **Aa**, in four tabs:
  - **Themes:** save the current look (font, size, spacing, margins, boldness) under a name and switch between looks.
  - **Font:** every font shown in its own typeface, size A− / A+, boldness.
  - **Layout:** line spacing, margins, left or justified text.
  - **More:** hyphenation, publisher fonts, publisher styles.
  - Changes are saved per book.
- **Go To.** A contents list with your current chapter in bold and marked in the margin. **Page…** jumps to a page number.
- **Store.** The cart next to the search box (on Home and in the Library, also in the Library ⋮ menu) opens a Kindle-style store over the free book catalogues KOReader knows (OPDS): Standard Ebooks, Project Gutenberg, Internet Archive and others, plus any you add.
  - Tap the catalogue name (e.g. **Standard Ebooks ▾**) to switch catalogue, add one, or edit one (address, username, password). The list is the same one KOReader's OPDS browser uses.
  - A row of covers, sections to browse, and search where the catalogue allows it.
  - Long lists have **Filter ▾**: find in the list by title or author, sort by title or author, and the catalogue's own filters where it has them. Tap **Page 1 of N** to jump to a page.
  - Covers are saved on the device and catalogue pages are kept for 6 hours, so the Store opens quickly after the first visit (covers in `koreader/cache/kinda-store`).
  - A book page with cover, description and **Download** (EPUB first; **Other formats** for the rest). Books are saved to a **Store** folder in your Library. Then **Read now** or **Add to Up next**.
  - Other plugins can add their own sources to the Store; see [Store sources for plugin authors](#store-sources-for-plugin-authors).
- **One layout for every book.** Like a Kindle, every book opens with the same font, size, line spacing, margins and boldness. Change a book's layout and that book keeps your changes. **Aa → Layout → Use for all books** makes the current layout the one every book uses, and **Reset** puts a changed book back on it. Publisher page margins are ignored so pages match from book to book. Turn it off under Settings → Appearance.
- **Book menu.** Hold a book (on Home, in the Library or in Up next) for a Kindle-style menu: Read, Add to / Remove from Up next, Mark as finished, Add to collection, About this book, Delete, and More options… for KOReader's full file menu.
- **Same-size covers.** In the Library every cover fills the same book-shaped tile (the overflow is cropped), like a Kindle, instead of wide and narrow covers showing at different sizes.
- **All your books in one list.** The Library's ALL, READING and FINISHED show every book, including books inside folders such as the Store folder, without folder tiles. Turn it off under Settings → Appearance (Library shows all books) to get folders back.
- **Up next list.** UP NEXT and "+N MORE" on Home open a list of every book up next, with covers.
- **Plugin store.** If the [App Store plugin](https://github.com/omer-faruq/appstore.koplugin) is installed, **Plugin store** appears in Settings and the Library ⋮ menu, for finding and updating plugins. Kinda only opens it; it's a separate plugin.
- **Page browser.** Swipe up from the bottom of a page (or tap Pages in the toolbar) for a 3×3 grid of page thumbnails.
- **Control centre.** Swipe down from the top edge, in a book, on Home or in the Library: Wi-Fi, Dark mode, Rotate, Refresh (clears ghosting), Sync (when Progress sync is set up) and Settings. On Android the Wi-Fi button opens Android's Wi-Fi settings, because KOReader can't switch Wi-Fi itself there.
- **Settings.** A flat list instead of KOReader's tabbed menu: Wi-Fi and Sync, Appearance, Screen, Reading, Library, Search and Lookup, Tools, Device, and **All settings** (KOReader's original menu). Inner pages use switches, ✓ and ›. The search button finds any setting by name. Every entry is KOReader's own setting.
- **Lock screen** (Kobo, Kindle, PocketBook): time, date and a short quote over KOReader's sleep screen, in black or white depending on the image behind. On Android the system draws the sleep screen, so it never appears there. **Preview lock screen** shows what it looks like on any device. *Only the preview has been tested; the real sleep screen has not been tried on a Kobo or Kindle yet.*
- **Page turns.** Tapping just above the status bar turns the page: forward on the right, back on the far left.

Every part can be switched off under **Settings → Appearance** (KOReader restarts to apply). **Interface size** (Standard, Large, Extra large) makes the toolbar, Aa sheet, Settings, control centre and menus bigger or smaller.

## Install

1. Download `kinda.koplugin` (or the release zip and unzip it).
2. Copy the `kinda.koplugin` folder into KOReader's `plugins` folder:
   - Android: `koreader/plugins/` on internal storage
   - Kobo: `.adds/koreader/plugins/`
   - Kindle: `koreader/plugins/`
   - PocketBook: `applications/koreader/plugins/`
3. Restart KOReader.

Tested on KOReader 2026.07 (Android, F-Droid build) on a 6" black-and-white e-ink tablet, 758×1024.

### Updating

KOReader doesn't update plugins itself, so Kinda has its own check: **Settings → Appearance → Check for updates**. It looks at the latest release on GitHub and, if there's a newer one, downloads and installs it after asking you. Then restart KOReader (on Android, close and reopen it). It only connects when you tap it.

You can also update by hand: replace the `kinda.koplugin` folder with the new one and restart KOReader. Your Kinda settings and themes are kept either way, because they're stored in KOReader's settings, not in the plugin folder.

*For maintainers:* each GitHub release needs a tag like `v2.1.0` and a `.zip` asset whose top folder is `kinda.koplugin/`.

### Using ZenOS or another UI plugin?

Plugins that replace KOReader's home screen, navbar or reader menus (for example ZenOS or SimpleUI) clash with Kinda. Disable them first under **Tools → More tools → Plugin management**, then restart.

## Store sources for plugin authors

Any KOReader plugin can appear in Kinda's Store catalogue switcher. Kinda doesn't need to be loaded first: add your source to a global list, and the Store picks it up when it opens.

```lua
KindaStoreSources = KindaStoreSources or {}
table.insert(KindaStoreSources, {
    id = "myplugin",              -- unique
    title = "My Source",          -- shown in the switcher
    browse = function(ref) end,   -- ref is nil for the front page
    search = function(query) end, -- optional
    download = function(book, dir) end,
})
```

`browse(ref)` and `search(query)` return a page, or `nil` and an error message:

```lua
{
    title = "Newest",
    items = {
        { title = "Fiction", ref = "…" },                 -- a folder: browse(ref) opens it
        { title = "Emma", author = "Jane Austen",         -- a book
          summary = "…", cover_url = "https://…",
          book = { … } },                                 -- whatever download() needs
    },
    next = "…",                                           -- optional: ref of the next page
}
```

`download(book, dir)` saves the book into `dir` (a folder in the Library) and returns its path, or `nil` and an error message. Calls run on KOReader's UI thread while the Store shows "Loading…". For covers to load, add `fetch = function(url) return image_bytes end`.

The full description is at the top of `kinda/store/sources.lua`.

## Notes

- **Portrait only:** Home and the bottom bar are designed for portrait. In landscape you get the normal Library and reader, with the filter row and toolbar still available.
- **Covers:** come from KOReader's CoverBrowser plugin (on by default). Books without a cover show their title instead.
- **KOReader's main menu:** Settings → All settings.
- **Corners:** taps in the very corners of a page go to KOReader's corner gestures, if you've set any.
- **Inspiration:** the Settings page, control centre, Aa tabs and page browser follow ideas from [kindleui.koplugin](https://github.com/hhoangg/kindleui.koplugin). Kinda contains none of its code.
- **Undo:** to get KOReader's original look back, turn the features off under **Tools → Kinda**, or delete the `kinda.koplugin` folder.

## Licence

Kinda is released under the [PolyForm Noncommercial License 1.0.0](LICENSE). You may use, change and share it for any **non-commercial** purpose. Commercial use is not allowed.

KOReader itself is licensed under AGPL-3.0, which is a different licence. Kinda is a separate plugin that doesn't include any KOReader code. If you redistribute Kinda together with KOReader, check that what you are doing fits both licences.

Kinda is an independent project. It is not affiliated with, endorsed by, or connected to Amazon or Kindle. "Kindle" is a trademark of Amazon.com, Inc. or its affiliates and is used here only to describe the style.
