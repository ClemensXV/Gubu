# Gubu features

Everything Gubu does, by area. The [README](../README.md) has the short version with screenshots.

## Browsing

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
- **Workspaces**: save the tabs of both sides under a name (New Workspace…
  under Workspaces in the sidebar, or Window › Save Tabs as Workspace…)
  and open them again with one click in the sidebar or from Window ›
  Workspaces. The tabs open before stay at the end of the section, unsaved
  and in gray: a click brings them back, the save button next to them
  keeps them under a name. They are gone when Gubu quits. Right-click one to save the current tabs into
  it, rename or delete it.
- Folder history: hold or right-click Back or Forward for the folders in
  that direction, and Go › Recent Folders lists the last 20 folders you
  opened, across tabs and launches.
- Select by Pattern (+) and Deselect by Pattern (−): `*.jpg; IMG_2024*`.
  Invert Selection (*) selects everything else.
- **Treemap.** Select a folder and click the large Show Treemap area in the preview (or
  right-click › Show Treemap): every file and folder becomes a rectangle sized
  by the space it takes. Files are coloured by kind (images, video, audio,
  code and text, documents, archives, 3D models, other), with a legend below
  the map listing the kinds it shows, largest first. The tiles are crisp,
  flat and slightly raised (a thin light edge at the top and left, a dark one
  at the bottom and right); folders are framed and set apart by a little
  space, with their name and size on top, so the nesting reads at a glance.
  Large enough rectangles show name and size, shortened with the extension
  kept; small ones stay unlabelled. The colours follow light and dark mode and keep
  their labels readable. Hover for name, size and share; click an item to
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
  direction). Undo and Redo sit in the toolbar; their tooltips name what
  they would undo or redo.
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
  which sections are shown; Cloud Drives and Network still appear only
  while they have items. The last section shown stays.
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

## Files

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
- Undo and redo for copy, move, rename, trash and new folder, and for the
  blocks copied and the files saved in Compare Files. It is **one history**:
  ⌘Z, the Edit menu and the toolbar always take back the most recent step,
  whatever kind it is and wherever the keyboard is (a text being typed
  keeps its own undo).

## Drag and drop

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

## Transfers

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

## Preview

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
- Safety Net (**experimental, a first idea**, only on the test branch `feature/ai`): switch it on for a folder tab (right-click the tab, or View ›
  Safety Net for This Tab) and every command typed into a Gubu terminal
  can be taken back with ⌘Z, also while Claude Code or a script runs in
  it. Before each Return, Gubu keeps the folder (subfolders included) as an
  APFS clone; a command that changes the folder becomes an undo step named
  after it ("Undo “mv *.jpg Sorted” in Photos"), one that changes nothing
  leaves none. Undo puts the whole folder back, Redo brings the command's
  result back. Protected tabs show a green life buoy before their name; it
  works for tabs in the background too. Snapshots last as long as the
  terminal they were typed in; on low disk space the oldest go first, with a
  note in the status bar. Only for folders on this Mac on APFS with up to
  20 000 items; network, cloud and other file systems are refused with the
  reason.
  **Careful:** Undo puts the *whole* folder back to the moment of that
  Return. Changes made there in the meantime from anywhere else (Gubu
  itself, another terminal, Finder, another app) are lost with it.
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
- Everything else Quick Look can show appears through Quick Look, right in
  the preview area: Word, Excel and PowerPoint files, Pages, Numbers and
  Keynote, OpenDocument, RTF, fonts, e-books and web archives, with their
  kind and size below. Gubu's own views come first; Quick Look takes only
  what they don't show, and only for files on this Mac (files on servers
  keep their usual preview). A file Quick Look knows nothing about keeps the
  "not text" message. The keyboard stays in the file list.
- View as Text (⌥⌘Y) opens the same viewer in its own window. Settings
  choose whether the viewer opens in the preview area or in a window.

## Compare

- **Compare Files** (⌥⇧⌘C, or right-click two files): a side-by-side line
  diff with the changed characters highlighted. It opens in the two preview
  areas, with scrolling kept in sync, or in a window if you prefer that in
  Settings.
- **Copy blocks across**, like a merge tool: each block of differences has
  arrows in the middle between the two files (at the inner edges of the two
  preview areas, in the gap column of the window): → copies the block into
  the right file, ← into the left one. The comparison is recalculated and
  stays where it is scrolled. Changes stay in memory until you save that
  side: a ● before its name shows unsaved changes, and a Save button
  appears next to Reload (or ⌘S with the keyboard in that side). Each
  copied block and each save is a step in Gubu's one undo history (⌘Z,
  ⇧⌘Z): undoing a save writes the earlier text back (after asking, if
  another app changed the file since) and marks the side unsaved again.
  Closing the comparison or comparing other files with unsaved changes
  asks first; blocks that were never saved then leave the history, saves
  stay undoable. Saving replaces the file in
  one step and keeps its permissions, line endings and encoding; a Latin-1
  file that got characters Latin-1 can't store can be saved as UTF-8, and a
  file another app changed in the meantime is only overwritten after
  asking. Read-only files get no working arrows.
- **Compare Folders** (⇧⌘B) compares the selected folders (one selected on
  each side, or two in one pane), or else the folders both panes show,
  recursively. Files with the same size and date are compared byte by byte.
  It can **sync** them: update right, update left, both ways, or mirror in
  either direction. Replaced files and extras removed by a mirror go to the
  Trash, and a confirmation lists what will happen first.

## Archives

- Browse zip, tar (gz, bz2, xz, zst, lz, lzma), 7z, rar, iso, cpio, xar, pkg,
  cab and lha archives like folders, read-only (⌥⌘O or double-click).
- **Extract** submenu: Extract Here, Extract To…, Extract to Other Pane
  (⌥⌘E) and Extract to Other Pane As…. A single top-level item is unpacked
  as is, otherwise into a folder named after the archive. Nothing is ever
  overwritten.
- Compress the selection into a ZIP.

## Folder sizes

- Folder sizes appear in the Size column automatically and are computed in
  the background. Calculate Folder Size (⇧⌘S) does it on demand.
- Network and cloud folders are skipped by default. Turn on View ▸ Also in
  Network and Cloud Folders to include them.

## Search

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

## Remote and cloud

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

## Share with AI (MCP)

**Experimental, a first idea**, only on the test branch `feature/ai`; not in a release.

Gubu is an MCP server, so an AI tool such as Claude Code (for example in one
of Gubu's own terminal tabs) can see what the window shows and steer it.

- **Connect Claude Code once:** Window ▸ Copy Claude Code Setup Command, paste
  it into a terminal and press Return. It adds Gubu for every folder
  (`claude mcp add --scope user --transport http gubu http://127.0.0.1:52480/mcp
  --header "Authorization: Bearer …"`); start or restart Claude Code after.
- **The switch:** the sparkles button at the right of the toolbar, or
  Window ▸ Share with AI. While it is on, the button is lit with an orange
  “AI” beside the symbol. It is off at every launch; while it is off, every
  tool call gets “sharing is off in Gubu” and nothing about the window.
- **What is shared:** only the visible tab of each pane: its folder, the
  selected items (path, kind, size), what the preview shows, and which pane
  is active. Background tabs and a hidden right pane stay out.
- **What the AI can do** (tools): `get_state`, `open_folder`, `select_items`,
  `show_in_preview`, `reveal_item` (in the other pane by default) and
  `refresh`, on the left, right, active or other pane. It cannot rename, move,
  delete or write files through Gubu; it changes files with its own tools.
  A terminal in front below a pane (perhaps the AI's own) stays there: a file
  to preview goes to the other side then.
- **Safety:** the server listens on 127.0.0.1 only, answers only requests
  with Gubu's random token and refuses requests from web pages. Window ▸
  New AI Access Token… makes a new one (copy the setup command again after).
  The server starts the first time sharing is turned on or the command is
  copied, and from then on with Gubu. If port 52480 is taken, Gubu uses the
  next free one and remembers it; copy the setup command again then.

## Git

- Status letters (`M`, `A`, `D`, `R`, `?`, `!`) on changed files, a dot on
  folders that contain changes, and branch, ahead/behind and change count in
  the status bar.
- Stage (⌃⌘S), unstage (⇧⌃⌘S), discard and commit (⌥⌘K) from the Git menu.

## Make it yours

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
