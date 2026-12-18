<p align="center"><img src="Resources/icon-1024.png" alt="Gubu app icon: a blue hippo" width="160"></p>

# Gubu

**A dual-pane file manager for the Mac that moves files around without getting in the way.**

Two panes, tabs on both sides, a preview under each one, and drag and drop
that behaves like Finder's. Gubu is a native AppKit app written in Swift,
built on macOS's own frameworks, so it starts fast, stays fast with 100,000
files in a folder, and feels at home on macOS.

The name comes from *ngubu*, the hippo in Lingala, spoken in Kinshasa. Gubu
was called Hippo before.

```
┌ Sidebar ─┬ Left pane ─────────────────┬ Right pane ────────────────┐
│ Favorites│ [tab] [tab] [tab]        + │ [tab]                    + │
│ Locations│ Macintosh HD › Users › …   │ Home › Projects › …        │
│ Cloud    │ Name        Size   Kind    │ Name        Size   Kind    │
│ Network  │ ▸ src       1,2 MB Folder  │   .git      915 KB Folder  │
│ Tags     │   main.swift 4 KB  Swift   │ M README.md 2 KB   Markdown│
│          ├────────────────────────────┼────────────────────────────┤
│          │ Preview: text, Markdown,   │ … or Compare Files, side   │
│          │ archive listing …          │ by side, in sync           │
└──────────┴────────────────────────────┴────────────────────────────┘
```

## Why Gubu

- **Two panes, done right.** Copy, move and compare between the sides with
  one keystroke. Tabs can be dragged to the other side or reordered.
- **A preview under every pane.** Text with line numbers, rendered Markdown,
  images, video, PDFs, CSV tables, JSON, 3D models, the contents of an
  archive, or two files compared line by line, right where you are, without opening a window.
- **Finder-grade drag and drop.** Drop onto a folder, use ⌥ to copy, ⌘ to
  move, ⌥⌘ to make an alias. Moves stay moves on one disk, and copies
  happen across disks.
- **Sizes for real.** Folder sizes show up in the Size column on their own,
  while network and cloud folders are left alone unless you ask.
- **Talks to your servers.** SFTP, FTP/FTPS, WebDAV and SMB, plus the cloud
  folders of iCloud Drive, Dropbox, Google Drive, OneDrive and Box.
- **Knows Git.** Status letters on every file, branch and ahead/behind in the
  status bar, and stage, unstage, discard and commit from the menu.
- **Never loses a byte.** Transfers write to a hidden staging name and rename
  into place, deletes go to the Trash, and almost everything can be undone.

## Features

### Browsing

- Dragging with the middle mouse button moves the file list and the icons
  around, as it moves a zoomed preview.
- Select with the mouse as in Finder: drag from an empty spot (beside a
  name, or below the last file) to draw a selection frame; with ⌘ it toggles
  the files it touches, with ⇧ it adds them. Dragging a name or icon still
  moves the files.
- Two panes with a sidebar, a clickable path bar and a status bar per side
  (`1 of 15 selected (91 bytes), 28,75 GB available`).
- Open a folder elsewhere with a key held, wherever you open it (a
  double-click in the list or the icons, a sidebar folder, a folder of the
  path bar, Back, Forward and Enclosing Folder, a folder in search results):
  ⌘ opens it in a new tab in the other pane, as a ⌘-click in a browser does:
  the list you clicked in stays, the folder opens beside it. ⌥ opens it in
  the other pane's current tab, ⌥⌘ in a new tab on this side. From the
  keyboard, ⌘↩, ⌥↩ and ⌥⌘↩ do the same, unless the shortcut layout gives the
  key to a command (⌥↩ is Get Info in the Commander and Windows layouts).
  Files open as always. In Single Pane mode ⌥ opens here and ⌘ a new tab
  here. Settings › General lets you pick where each of the three keys
  opens a folder, or that it does nothing special.
- Single Pane (⌘\ or the toolbar button next to New Folder) hides the right
  pane; it keeps its folder and tabs, and the divider returns where it was.
- Tabs on each side: drag a tab to the other side or reorder it within its
  bar. Drop files on a tab to move or copy them into that tab's
  folder (same rules as any drop); resting on a tab opens it. While you drag,
  the + at the end of each tab bar widens into a New Tab area: drop a folder
  there to open it as a new tab on that side (a file opens in its folder). The folders of the
  path bar take drops the same way. A side that loses its last tab opens a fresh one in your home folder.
  Tabs come back after a relaunch; a folder that is gone opens its nearest
  existing parent.
- **Workspaces**: save the tabs of both sides under a name (Window › Save
  Tabs as Workspace…) and open them again with one click in the sidebar or
  from Window › Workspaces. Right-click one to save the current tabs into
  it, rename or delete it.
- Folder history: hold or right-click Back or Forward for the folders in
  that direction, and Go › Recent Folders lists the last 20 folders you
  opened, across tabs and launches.
- Select by Pattern (+) and Deselect by Pattern (−): `*.jpg; IMG_2024*`.
  Invert Selection (*) selects everything else.
- **Treemap.** Select a folder and click the large Show Treemap area in the preview (or
  right-click › Show Treemap): every file and folder becomes a rectangle sized
  by the space it takes. Hover for name, size and share; click an item to
  open its folder in the other pane with it selected. Each map has a tab of
  its own there, reused by its later clicks; once you navigate in that tab
  yourself it is yours, and the next click opens a new one. ⌘-click always
  opens a new tab. (The click waits a short pause,
  so a double-click does not do it too); double-click a folder
  to zoom in. Zooming in or out selects that folder in the pane too, and
  selecting a folder that is in the map zooms the map there. The folder is only scanned on request, then kept until Reload.
- List view with sortable columns (name, size, kind, date modified). Right-click
  a column header to show more (date created, date added, tags, permissions)
  or to reset the columns, folders first,
  grouping by kind or name, and an icon view (⌘1 / ⌘2, or the list/icons
  switch at the right end of each path bar).
- Each folder remembers its sort order, grouping and list/icon choice. Each
  tab remembers where the cursor was in every folder it visited.
- Each path bar starts with Back, Forward and Enclosing Folder for its own
  side (hold or right-click Back or Forward for the folders in that
  direction). Undo and Redo of file operations sit in the toolbar; their
  tooltips name what they would undo or redo.
- One global **Show Hidden Files** switch (⇧⌘.) with an eye button in the
  toolbar that follows it.
- Live refresh through FSEvents, rounded rows, an orange accent on the active
  pane, and a gray selection in the inactive one.
- Bigger and smaller list text with ⌘+ / ⌘− / ⌘0.
- The icon view shows thumbnails of pictures, PDFs, videos and other
  documents, made by Quick Look as in Finder; files on servers keep their
  type icon.
- Zoom the icon view with ⌥ and the scroll wheel (or a two-finger scroll),
  or by pinching on the trackpad. The size is the same in every pane and
  tab and is kept across launches; while the active pane shows icons,
  ⌘+ / ⌘− / ⌘0 size the icons instead of the list text.
- The Trash can show under Locations (Settings, off by default: macOS only
  lets Gubu see into it with Full Disk Access).
- Sidebar sections: Favorites (import them from Finder in Settings),
  Locations, Cloud Drives, Network and Tags.
- Recents at the top of Favorites lists the 200 files you used last
  (found through Spotlight as Finder finds them), latest change first, in
  a results tab that each click fills afresh. Remove from Sidebar hides it;
  the menu of a section title shows it again.
- A click on a section's title (or the arrow beside it under the mouse)
  collapses or expands the section; Gubu remembers it for the next launch.
- Right-click a section's title (or empty space in the sidebar) to choose
  which sections are shown; Cloud Drives, Network and Workspaces still
  appear only while they have items. The last section shown stays.
- Drop files on a folder in the sidebar (a favorite, a disk, a cloud
  drive) to move or copy them there by Finder's rules: they move on the
  same disk and are copied to another one, ⌥ copies, ⌘ moves. Dropped on
  the Trash they go to the Trash. Dropped between favorites, a folder is
  added as a favorite.
- iCloud Drive and OneDrive: files that are only in the cloud have a small
  cloud mark; Download Now and Remove Download (File menu or right-click)
  fetch them or free the space, as in Finder.
- Disk images, USB drives and network shares in Locations have an eject
  button (and Eject in the right-click menu); panes showing them move to
  the home folder first.

### Files

- New folder, rename, duplicate, move to Trash (with confirmation), reveal in
  Finder, open in Terminal, Open With, Get Info and Quick Look.
- Delete Immediately (⌥⌘⌫, or the third button when Move to Trash asks)
  deletes past the Trash; it is final and not undone.
- Share… (File menu or right-click) sends the selected files with AirDrop,
  Mail, Messages and the other services of the Mac.
- Get Info calculates a file's MD5, SHA-1, SHA-256 or SHA-512 checksum on
  request and says whether it matches a checksum you copied.
- Terminal: Open in Terminal (⌃⌘T) opens the selected or current folder, and
  Run in Terminal runs a selected script (shell, Python, Ruby, Node, … or any
  executable file) from its folder, after showing the command. Choose the
  terminal in Settings: Terminal, iTerm (optionally in a new tab), Ghostty,
  Warp, kitty, WezTerm or Alacritty, whichever are installed.
- Cut, copy and paste, compatible with Finder's clipboard. In the path field
  ⌘C / ⌘V / ⌘X work on the text.
- In the context menu, ⌥ turns Open With into Always Open With (the file
  opens with that application from then on), Copy into Copy Path and Move to
  Trash into Delete Immediately.
- Copy Path and Get Info act on the folder shown when nothing is selected
  (a right-click on empty space).
- Copy Path from any item or path-bar segment, one path per line for several
  items.
- Edit in an external editor (⌘E): TextEdit by default, any app in Settings.
- Batch rename with templates (`{name}`, `{ext}`, `{n}`, `{date}`),
  find/replace, numbering and a live preview. Swaps and case-only renames are
  safe.
- **Finder tags**: tag and untag from the File menu or the context menu, add
  your own tags, and list every file with a tag from the sidebar (Spotlight).
  Gubu uses the same tag storage as Finder, so tags show up in both.
- Undo and redo for copy, move, rename, trash and new folder.

### Drag and drop

Gubu follows Finder's rules:

| While dragging | Result |
|---|---|
| no key, same disk | move |
| no key, other disk | copy |
| ⌥ Option | copy |
| ⌘ Command | move, even to another disk |
| ⌥⌘ Option-Command | make an alias (“Name alias”) |

The cursor badge shows what will happen. Drop onto a folder row or icon and
it lights up orange, and the files go into it. Drop anywhere else and they go
into the pane's current folder. A folder can't be dropped into itself.

### Transfers

- Copy (⌃⌘C) and move (⌃⌘M) to the other pane, or drag and drop.
- Transfers are planned first (targets, conflicts, total size), then run with
  progress and can be cancelled with Esc. The status line of the pane shows
  the item, percentage, items and bytes done, the speed and the time left. Conflicts ask per item with
  “apply to all”.
- A folder dropped onto a folder of the same name can be **merged**: the
  contents go together at every depth, and files that exist on both sides are
  asked about once (Keep Newer, Replace All, Keep Both, Skip). After a merging
  move the emptied source folders are removed, and ⌘Z puts everything back.
- Files are written under a staging name and renamed into place, so a
  cancelled transfer never leaves half a file. Metadata is kept with
  `copyfile(3)`.
- Cancelling a move asks whether to **undo it**: everything goes back where
  it was, including files it replaced, or to keep what has moved, naming the
  last item. The item that was moving at that moment stays in its old place.
- Files replaced by a transfer go to the Trash under their own name, not
  away for good (on volumes without a Trash they are deleted).
- The Activity window (⌥⌘A) shows running transfers and a session log.

### Preview

- A preview area at the bottom of each pane, switched per side from the
  status bar (⇧⌘P). Drag the handle between the panes to resize both
  previews at once.
- Terminals next to the preview: the + in the bottom tab row, or View › Add
  Terminal (⇧⌘T). Each opens your login shell in the
  pane's folder as a tab to the right of "Preview", which always stays first.
  The status-bar button (⇧⌘P) opens and closes the whole bottom area;
  terminals keep running while it is closed. Close a terminal with its X,
  drag it to the other side's bottom area, or drop files and folders on it
  to type in their paths.
- The preview header offers Reload and Open in Window only while it shows a
  file or a treemap.
- Text files with line numbers, wrap on/off, and a word/line/character count.
  Markdown is rendered.
- Images (JPEG, PNG, HEIC, GIF, TIFF, WebP, RAW, …) scaled to fit, with
  pixel size and type; GIFs animate.
- 3D models (STL, OBJ, PLY, USDZ) you can turn with the mouse, with their
  size in millimetres and the triangle count, handy for 3D printing. In
  light mode they sit on a mid gray, so a light model stays visible.
- SVG drawings, sharp at any size.
- Audio and video in every format macOS plays, with duration and size.
- PDFs as scrollable pages, with the page count.
- CSV and other delimited files as a table: semicolon, comma, tab or pipe
  is detected by itself, quoted fields stay intact, numbers align right.
- JSON and XML indented and colored, in the file's own order.
- Zoom into images, SVG, PDFs, video and 3D models with ⌥ and the scroll
  wheel or a pinch; Reload goes back to the full view. PDFs also zoom with
  ⌘+ / ⌘- once clicked, and ⌘0 or a double-click fits the width again.
  Drag with the middle mouse button (press the wheel) to move a zoomed
  image or PDF around.
- Code with syntax colors in about 190 languages, picked from the file name
  or chosen from a menu, as in a code editor.
- Archives show their contents as a tree with sizes, dates and totals.
- View as Text (⌥⌘Y) opens the same viewer in its own window. Settings
  choose whether the viewer opens in the preview area or in a window.

### Compare

- **Compare Files** (⌥⇧⌘C, or right-click two files): a side-by-side line
  diff with the changed characters highlighted. It opens in the two preview
  areas, with scrolling kept in sync, or in a window if you prefer that in
  Settings.
- **Compare Folders** (⇧⌘B) compares the selected folders (one selected on
  each side, or two in one pane), or else the folders both panes show,
  recursively. Files with the same size and date are compared byte by byte.
  It can **sync** them: update right, update left, both ways, or mirror in
  either direction. Replaced files and extras removed by a mirror go to the
  Trash, and a confirmation lists what will happen first.

### Archives

- Browse zip, tar (gz, bz2, xz, zst, lz, lzma), 7z, rar, iso, cpio, xar, pkg,
  cab and lha archives like folders, read-only (⌥⌘O or double-click).
- **Extract** submenu: Extract Here, Extract To…, Extract to Other Pane
  (⌥⌘E) and Extract to Other Pane As…. A single top-level item is unpacked
  as is, otherwise into a folder named after the archive. Nothing is ever
  overwritten.
- Compress the selection into a ZIP.

### Folder sizes

- Folder sizes appear in the Size column automatically and are computed in
  the background. Calculate Folder Size (⇧⌘S) does it on demand.
- Network and cloud folders are skipped by default. Turn on View ▸ Also in
  Network and Cloud Folders to include them.

### Search

- Live filter of the current folder (⌘F, or a click on the magnifier in the
  path row; a second click closes it); "Aa" beside the field matches upper
  and lower case exactly.
- Advanced search (⇧⌘F, or the Advanced Search… link right of the search
  bar, a magnifier symbol in a narrow pane):
  subfolders, hidden files, files/folders, extension, text-in-file and Match
  case, with the same preview as the panes (images, PDF, media, tables,
  formatted text, archives); it keeps these options for the next search. Results can open as a tab. Text search
  reads plain-text files itself; tick **Include Spotlight** to also find
  PDFs, Word, Pages and other documents Spotlight has indexed (every word
  must occur; network and SFTP drives are usually not indexed).

### Remote and cloud

- **SFTP** (password, SSH agent or key file), **FTP/FTPS** and
  **WebDAV/WebDAVS** (⌘K): browse, new folder, rename and delete. Files go
  between a server and this Mac as between local folders: drag them (⌘
  moves), ⌃⌘C / ⌃⌘M to the other pane, or ⌘C / ⌘X and ⌘V. Servers can be
  saved without their passwords.
- **SMB** shares, also through Connect to Server (⌘K): macOS mounts the
  share and asks for the password; it then appears under Locations.
- The sidebar's **Network** section lists saved servers (all protocols) and
  servers found on the local network. A saved server is green while
  connected; click it to connect or to show it, eject to disconnect.
- Cloud drives (iCloud Drive, Dropbox, Google Drive, OneDrive, Box) through
  their desktop sync folders.

### Git

- Status letters (`M`, `A`, `D`, `R`, `?`, `!`) on changed files, a dot on
  folders that contain changes, and branch, ahead/behind and change count in
  the status bar.
- Stage (⌃⌘S), unstage (⇧⌃⌘S), discard and commit (⌥⌘K) from the Git menu.

### Make it yours

- Themes set the list background, alternating rows, selection, Gubu's
  accent, the tabs, and the backgrounds of the window, the preview and the
  sidebar. Built in: Gubu (system lists, the logo's orange), System (only
  macOS colors), Crazy, Graphite, Nord, Solarized light and dark. **Make your
  own** in Settings (New…, Edit…): each color is the default, a macOS color
  that follows your accent and light or dark mode, or your own from the
  palette or as a hex code. Changes show live while you edit.
- Keyboard shortcuts: every command in the menu bar can get any key, and
  a second one beside it (Settings ▸ Keyboard Shortcuts, with search by
  name or key). Start from **Gubu Default** (close to Finder, plus F5 copy
  and F6 move), **Classic Commander** (F3 view, F4 edit, F5 copy, F6 move,
  F7 new folder, F8 delete, …) or **Windows and Linux** (F2 rename, Return
  open, ⌦ delete, F5 refresh) and save your own layouts under a name;
  changes go straight into the layout in use. Taking a key that is already
  used offers to move it.
- Next Shortcut Layout (⌃⌥⌘L) goes through the layouts one by one, for a
  laptop keyboard here and one with real F-keys there; a short message
  names the layout and goes away by itself. That key is the same in all
  layouts.
- Command palette (⌘P): type part of any menu command's name, or the
  first letters of its words, and run it with Return. It shows each
  command's keys and lists the commands you ran last first.
- Languages: English by default, with German included. Settings ▸ Language
  can follow the system language.

## Install and build

### Download

Gubu runs on **macOS 14 Sonoma or newer**, on Apple silicon and Intel Macs
(one universal app). Download `Gubu.zip` from the
[Releases](../../releases) page, unzip it and move Gubu to Applications.

Gubu is not notarized by Apple (that needs a paid developer account), so
macOS blocks the first start. Clicking the warning away is not enough. Do
this once:

1. Open Gubu. macOS says it can't check it; click **Done** (not Move to Trash).
2. Open System Settings › Privacy & Security and scroll down to Security.
   There is a line about Gubu: click **Open Anyway**.
3. Confirm with your password or Touch ID, then click **Open Anyway** once more.

After that Gubu starts normally, also after updates installed the same way.
On macOS 14 Sonoma a right-click on Gubu › Open does the same; from macOS 15
Sequoia on that no longer works.

If you are at home in Terminal, this does the same in one step (it removes
the "downloaded from the internet" mark from the app):

```bash
xattr -dr com.apple.quarantine /Applications/Gubu.app
```

Only do this for an app you trust and got from this repository's Releases
page.

### Build it yourself

Requirements: a Swift 6.3 toolchain. The Command Line Tools are enough; Xcode
is not needed.

```sh
./Scripts/make-app.sh release      # builds build/Gubu.app for this Mac
./Scripts/make-app.sh release --universal   # one app for Apple silicon and Intel
ditto build/Gubu.app /Applications/Gubu.app
open /Applications/Gubu.app
```

For a quick debug run: `./Scripts/make-app.sh debug && open build/Gubu.app`,
or `swift run Gubu`.

### Signing (keeps macOS permissions across builds)

`make-app.sh` signs with a certificate named **Gubu Local Signing** when the
keychain has one, and ad-hoc otherwise. An ad-hoc signature changes with every
build, so macOS forgets the folder access it granted and asks again. To create
the certificate once, open Keychain Access ▸ Certificate Assistant ▸
Create a Certificate…, enter the name `Gubu Local Signing`, and choose the
certificate type **Code Signing**. The first build after that may ask for
keychain access; choose “Always Allow”.

`GUBU_SIGN_IDENTITY` picks another identity, and `GUBU_SIGN_IDENTITY=-`
forces ad-hoc signing.

### Icon

The icon is `Resources/Gubu.icns`, made from `Resources/gubu-logo.png` (the logo in full size, 1024 px): the sticker is cut out and placed on an anthracite body in the macOS icon shape.
After changing the logo, run `./Scripts/make-icon.sh`.

## Tests

```sh
swift run -c release GubuSelfTest
```

A dependency-free runner with over 950 checks, from sorting and transfers to
archives, folder sync, Finder tags and the drag-and-drop rules. It also
checks that the fast listing of large folders says exactly what the plain
one says, on a test folder and on real folders of the Mac.

```sh
./Scripts/volume-test.sh
```

Copy and move across volume borders, as a grid: every source volume against
every destination (the internal disk and small disk images with APFS,
case-sensitive APFS, HFS+, exFAT and FAT32, made for the run without
administrator rights). Each pair is tried with a whole tree, undo, conflicts,
merging, links, odd names, names that differ only in case, cancelling and a
destination that is too small. Takes about two minutes.

```sh
./Scripts/ui-test.sh
```

Tests of the running app: it is started in a test mode (no Dock icon, no
focus taken, its own settings and saved windows) and steered from outside,
with no Accessibility or Automation permission. Checks what the window shows
after opening, sorting, filtering, selecting, copying and moving to the other
pane, undo, tabs and changes made by other apps, and measures the promise of
the spec: a folder of 100 000 files is drawn in under a second
(`--only performance`, `--only interface`, `--verbose`).

## Keyboard shortcuts

The defaults of the layout Gubu Default, as close to Finder as a two-pane
manager allows. Every one can be changed in Settings ▸ Keyboard Shortcuts,
where the layouts Classic Commander and Windows and Linux are too.

| Action | Shortcut |
|---|---|
| New Tab / Close Tab | ⌘T / ⌘W |
| Open in New Tab in Other Pane | ⌥⌘T |
| Next / Previous Tab | ⌃⇥ / ⌃⇧⇥ |
| Switch Pane Focus | Tab / ⇧Tab |
| Cut / Copy / Paste / Move Item Here | ⌘X / ⌘C / ⌘V / ⌥⌘V |
| Copy / Move to Other Pane | ⌃⌘C or F5 / ⌃⌘M or F6 |
| New Folder (named in place) / with Selection | ⇧⌘N / ⌃⌘N |
| New File (an empty .txt, named in place) | ⌥⌘N |
| Make Alias | ⌃⌘A |
| Rename in place (or click a selected name again) / Batch Rename | ↩ / ⌥⌘R |
| Duplicate | ⌘D |
| Open / Edit | ⌘O or ⌘↓ / ⌘E |
| Open folder in a new tab in the other pane / the other pane / a new tab here | ⌘↩ / ⌥↩ / ⌥⌘↩, or double-click with ⌘ / ⌥ / ⌥⌘ |
| Move to Trash / Delete Immediately / Empty Trash | ⌘⌫ / ⌥⌘⌫ / ⇧⌘⌫ |
| Reveal in Finder | ⇧⌘R |
| Open in Terminal / Run in Terminal | ⌃⌘T / — |
| Back / Forward / Enclosing Folder | ⌘[ / ⌘] / ⌘↑ |
| Select / Deselect by Pattern | + / − (in the file list) |
| Invert Selection | ⌃⌘I, or * in the file list |
| Home / Go to Folder | ⇧⌘H / ⇧⌘G |
| Desktop / Documents / Downloads | ⇧⌘D / ⇧⌘O / ⌥⌘L |
| Applications / Utilities / iCloud Drive | ⇧⌘A / ⇧⌘U / ⇧⌘I |
| Refresh | ⌘R |
| Quick Look / View as Text | Space or ⌘Y / ⌥⌘Y |
| Get Info | ⌘I |
| Show Preview Area / Add Terminal | ⇧⌘P / ⇧⌘T |
| Compare Files / Compare Folders | ⌥⇧⌘C / ⇧⌘B |
| Calculate Folder Size | ⇧⌘S |
| Open Archive / Extract to Other Pane | ⌥⌘O / ⌥⌘E |
| Find in Folder / Advanced Search | ⌘F / ⇧⌘F |
| Connect to Server (SFTP, FTP, WebDAV, SMB) | ⌘K |
| Git Commit / Stage / Unstage | ⌥⌘K / ⌃⌘S / ⇧⌃⌘S |
| as List / as Icons | ⌘1 / ⌘2 |
| Bigger / Smaller / Actual Text Size (icon size in the icon view) | ⌘+ / ⌘− / ⌘0 |
| Zoom the icon view | ⌥ + scroll wheel, or pinch |
| Show Hidden Files | ⇧⌘. |
| Show Sidebar / Single Pane / Swap Panes | ⌥⌘S / ⌘\ / ⇧⌘X |
| Activity | ⌥⌘A |
| Cancel a running transfer | Esc |
| Command Palette | ⌘P |
| Next Shortcut Layout | ⌃⌥⌘L |
| Settings | ⌘, |

## Adding a language

All visible text goes through `NSLocalizedString`, with the English text as
the key. To add a language:

1. Copy `Resources/de.lproj` to `Resources/<code>.lproj` (for example `fr.lproj`).
2. Translate the right-hand side of every line, keeping `%@` / `%ld` placeholders.
3. Add `<code>` to `CFBundleLocalizations` in `Resources/Info.plist`.

The language then shows up in Settings ▸ Language. No code changes are needed.

## Under the hood

Swift and AppKit, with two third-party packages: Highlightr (with
highlight.js) for syntax colors in the preview, and SwiftTerm for the
terminals. `GubuCore` holds the model
and all file logic, `GubuUI` the AppKit views, and `GubuApp` the window and
menus. Anything slow runs in the background, and destructive operations go
to the Trash or can be undone. The roadmap and open ideas are in
[`docs/roadmap.md`](docs/roadmap.md).

## Thanks to OpenLift ❤️

Gubu is built on **OpenLift**, an MIT-licensed dual-pane file manager for
macOS by the OpenLift contributors. The two panes, the transfer engine with
undo, the remote connections, Git, search, batch rename and much more come
from their work, and Gubu would not exist without it. Thank you!

Like OpenLift, Gubu is an independent, clean-room implementation. It
contains no decompiled code, resources, icons, localizations or branding
from any commercial product.

## Ideas and feature requests

Missing something, or found a bug? Gubu is under active development, and
both are welcome as [GitHub issues](https://github.com/ClemensXV/Gubu/issues/new/choose):
a form for bug reports asks for the few things needed to find the cause, and
one for feature requests asks what you would like to do.

## Use at your own risk

Gubu moves, copies, syncs and deletes files. It is careful (staging names,
the Trash, undo), but it is provided as is, without any warranty, and the
authors are not liable for lost or damaged data. Keep backups, for example
with Time Machine, and try new features such as folder sync on copies first.
The full terms are in the license.

## Built with AI

Much of Gubu's code and documentation was written with the help of AI,
using Claude Code by Anthropic, and reviewed and tested by people. Please
report anything that looks wrong.

## License

Gubu is © 2026 Clemens Schmiegel and licensed under the
[PolyForm Shield License 1.0.0](https://polyformproject.org/licenses/shield/1.0.0),
see [`LICENSE`](LICENSE): you may use, change and share it for any purpose,
at home or at work, except to provide a product that competes with Gubu,
such as selling Gubu or a file manager built from it. For that, open an
issue to ask. The code that comes from OpenLift stays under its MIT
License, whose text and copyright notice are kept in `LICENSE` and in the
app. Other third-party code keeps its own license too: Highlightr (MIT),
highlight.js (BSD 3-Clause) and SwiftTerm (MIT). All of them are reproduced in
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md), which also ships inside
the app.
