# Gubu features

Everything Gubu does, by area. The [README](../README.md) has the short version with screenshots.

## First launch

- A welcome window with five short pages: language (Gubu restarts for
  another one and goes on where you were), how you like to work, theme with
  hidden files and network folder sizes, Full Disk Access (optional), and a
  few things good to know. Every choice takes effect at once; Continue
  without touching anything keeps the defaults. Details are behind the ⓘ
  buttons, and the keys shown are those of the layout in use.
- **Finder Style or Commander Style** in one click: Commander Style sets the
  Classic Commander shortcuts and selecting as in Total Commander, with the
  right or the left mouse button marking; each can
  be changed on its own in Settings. Finder Style can take the keys of
  Windows and Linux.
- It comes up by itself only on the very first launch; Help › Welcome to
  Gubu opens it any time.

## Browsing

- Dragging with the middle mouse button moves the file list and the icons
  around, as it moves a zoomed preview.
- Select with the mouse as in Finder: drag from an empty spot (beside a
  name, or below the last file) to draw a selection frame; with ⌘ it toggles
  the files it touches, with ⇧ it adds them. Dragging a name or icon still
  moves the files.
- **Select as in Total Commander** (Settings › Files & Folders › Select
  files; off by default). A cursor, drawn as a frame, moves over the list
  with the arrow keys, Home, End, Page Up and Page Down (⇧ marks on the
  way) or a click, and files stay marked, drawn filled (orange in the Gubu
  theme), in a weaker shade on the inactive side.
  Space marks the file under the cursor, Insert and ⇧↓ / ⇧↑ mark it and move
  on, a right-click or ⌘-click toggles a file, dragging with the right
  button marks every file passed, ⇧-click marks a range, Esc takes all marks
  away. Commands act on the marked files, or on the one under the cursor
  when none is marked; the preview area follows the cursor. Hold the right
  button, or ⌃-click, for the context menu. Quick Look is then on ⌘Y, or F3
  in the Classic Commander shortcuts. It works the same in the list and the
  icon view, where ⇧ with any arrow key marks, and the marks stay when you
  switch between the two.
- Both mouse modes of Total Commander: **right mouse button**, as described
  above, where the left button draws no selection frame but drags files from
  anywhere in their row, or **left mouse button**, as in Windows: a frame drawn with the left
  button marks the files it touches, a plain click takes all marks away,
  ⌘-click and ⇧-click add single files and ranges, and a right-click opens
  the context menu at once. The keys are the same in both.
- Type the first letters of a name to go to that file.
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
  Invert Selection (*) selects everything else; with ⇧ on the numeric
  keypad it inverts the files and leaves folders as they are.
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
- Bigger and smaller list text with ⌘+ / ⌘− / ⌘0, or by pinching on the
  trackpad over a list. The size is the same in every pane and window.
- The icon view shows thumbnails of pictures, PDFs, videos and other
  documents, made by Quick Look as in Finder; files on servers keep their
  type icon.
- Zoom the icon view with ⌥ and the scroll wheel (or a two-finger scroll),
  or by pinching on the trackpad. The size is the same in every pane and
  tab and is kept across launches; while the active pane shows icons,
  ⌘+ / ⌘− / ⌘0 size the icons instead of the list text.
- Sidebar sections: Favorites (import them from Finder in Settings),
  Locations, Cloud Drives, Network and Tags.
- Go ▸ Favorites… (⌃D) opens the favorites as a menu over the active
  pane, as the directory hotlist of Total Commander: each folder shows the
  first letter of its name, which opens it at once. When several share a
  letter, it goes from one to the next and Return opens the one lit. The
  letter of a submenu opens that; the arrow keys work too. Add Current Folder (+) at its end makes the
  folder shown a favorite; when it is one already, Remove Current Folder (-)
  takes it out again. With Commander Style the welcome window offers to
  start with an empty list.
- Configure… (*) at the end of that menu, or Configure Favorites… in the
  menu of a favorite in the sidebar, opens a window for the list: add and
  delete folders, drag them into another order, give them a title of their
  own (the folder keeps its name) or another folder, and group them in
  submenus. A submenu is a group in the sidebar that opens and closes with
  a click. Done takes the changes, Cancel none.
- Go ▸ Locations for Left Side… / Right Side… (⌥F1 / ⌥F2) list the disks,
  shares, iCloud Drive and the saved servers not connected, each with a
  letter, as Total Commander's drive list; the side picked becomes active.
  Go ▸ Folder History… (⌥↓) shows the folders before this one where
  holding Back does, and Top of Disk (⌃\ or ⌃⌘↑) goes to the top folder
  of the disk, share or server shown. Open in Left Side / Right Side
  (⌃⇧← / ⌃⇧→) opens the selected folder, or the one shown, on that side,
  and Disconnect (⌃⇧F) closes the server or share the active side shows.
  View ▸ Sort By has Finder's keys (⌃⌥⌘1 name, 2 kind, 5 date modified,
  6 size).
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
- Disk images, USB drives and network shares in the sidebar have an eject
  button (and Eject in the right-click menu); panes showing them move to
  the home folder first.

## Files

- Open With ▸ Gubu in Finder, a drop on Gubu's Dock icon or `open -a Gubu`
  in a terminal: a folder opens in a tab of the active side, a file is
  selected in its folder and shown in the preview area, which opens for it.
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
- The context menu shows only what applies: comparing for two files or
  folders, Extract for archives, View as Text and Edit for files, Show
  Treemap for a folder, Batch Rename for several items, and New Folder,
  New File and Paste for a right-click on empty space. Paste also shows on
  files and folders while there is something to paste, and puts it into
  the folder shown, next to them. There is always
  some free space below the last file for that, as in Finder, and a
  right-click on the folder's own segment of the path bar offers the same
  three. Open in the other
  pane, a new tab there, Terminal and Finder are gathered under Open In.
  Make Alias is in it, as in Finder.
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
  image or PDF around, and a document in the Quick Look preview.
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
- Network and cloud folders are skipped by default, also where they lie
  inside a local folder: the automatic size of the home folder's Library
  leaves out iCloud Drive, OneDrive and the like. Turn on View ▸ Also in
  Network and Cloud Folders to include them; Calculate Folder Size always
  counts everything.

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
  saved without their passwords: Remember in Sidebar in the Connect dialog
  (on by default) keeps one under Network.
- **SMB** shares, also through Connect to Server (⌘K): macOS mounts the
  share and asks for the password; it then appears under its server in
  Network.
- The sidebar's **Network** section lists each file server once, saved,
  found on the local network or with a share mounted, with its saved and
  mounted shares under it, and the saved SFTP, FTP and WebDAV servers.
  Click a server to choose among its shares, a share to connect or to show
  it; green means connected, eject disconnects. Right-click a saved server
  or share and choose Remove from Sidebar to forget it. Settings can put
  the mounted shares under Locations instead, as in Finder. Hover over the
  Network title for a + that opens Connect to Server.
- Drag a tab onto Favorites to add its folder there, as a folder dragged
  from the list is added; a disk, a mounted share or a cloud drive dragged
  from the sidebar itself is added the same way.
- Cloud drives (iCloud Drive, Dropbox, Google Drive, OneDrive, Box) through
  their desktop sync folders.

## Git

- Status letters (`M`, `A`, `D`, `R`, `?`, `!`) on changed files, a dot on
  folders that contain changes, and branch, ahead/behind and change count in
  the status bar.
- Stage (⌃⌘S), unstage (⇧⌃⌘S), discard and commit (⌥⌘K) from the Git menu.

## Make it yours

- Themes set the list background, alternating rows, selection, Gubu's
  accent, the tabs, and the backgrounds of the window, the preview and the
  sidebar. Built in: Gubu (system lists, the logo's orange, light or dark
  as macOS is), Gubu Light and Gubu Dark (always one of them), System (only
  macOS colors), Crazy, Graphite, Nord, Solarized light and dark. **Make your
  own** in Settings (New…, Edit…): each color is the default, a macOS color
  that follows your accent and light or dark mode, or your own from the
  palette or as a hex code. Changes show live while you edit.
- Settings in five tabs: General, Appearance, Files & Folders, Apps and
  Keyboard. The window takes the height of the tab shown, so it fits small
  screens.
- Keyboard shortcuts: every command in the menu bar can get any key, and
  a second one beside it (Settings ▸ Keyboard, with search by
  name or key). Start from **Gubu Default** (close to Finder, plus F5 copy
  and F6 move), **Classic Commander Windows Style** (F3 view, F4 edit, F5 copy, F6 move,
  F7 new folder, F8 delete, ⌃Q preview, ⌃L folder size, ⌃⇞ / ⌃⇟ up and
  open, ⌃⇧F5 alias, ⌃← / ⌃→ open in the left or right side, F9 terminal,
  ⌃H folder history, ⌃\ or ⌃⌫
  top of the disk, ⇧F8 delete immediately, ⌥F9 or ⌥F6 extract, ⌃N or ⌃F
  connect to a server, ⌃A ⌃C ⌃X ⌃V ⌃Z, all beside the ⌘ keys of the Mac, ⇧Esc minimize, …),
  **Classic Commander Mac Style** (the same with ⌘ for Ctrl: ⌘L, ⌘U, ⌘D, ⌘O;
  ⌃ stays where the Mac needs ⌘, as in ⌃Q) or **Windows and Linux** (F2 rename, Return
  open, ⌦ delete, F5 refresh). These never change: the first key you change
  makes a copy (“Copy of Gubu Default”), asks for its name and uses it (Cancel takes the change back), and
  further changes go straight into it. The original stays in the menu to go
  back to; Save As… makes more layouts. Taking a key that is already
  used offers to move it. In the Classic Commander layouts, and those made from them,
  ⌥ with a digit is the function key of that number, so no fn is needed:
  ⌥5 is F5, ⌥0 is F10, ⌥⇧6 is ⇧F6, and with ⌘ it is the key with ⌥ (⌥⌘7 is
  ⌥F7). Not while text is typed, and not in a terminal. The function keys go
  on working. A menu in the Keyboard settings makes ⌥ with a digit go to the
  tab of that number instead, as in Double Commander (⌥0 the last), or turns
  the digits off.
- Export the layout in use to a file and import it again, on this Mac or
  another one (Import… and Export… beside Save As…). The file is JSON and lists every
  command with its place in the menu and its keys, written as text such as
  `"cmd+shift+n"` or `"F5"`, so it shows what there is to change and can be
  edited by hand; on import, keys that differ from the preset's become your
  own, and the layout is saved under a name and used.
- Next Shortcut Layout (⌃⌥⌘L) goes through the layouts one by one, for a
  laptop keyboard here and one with real F-keys there; a short message
  names the layout and goes away by itself. That key is the same in all
  layouts.
- Command palette (⌘P): type part of any menu command's name, or the
  first letters of its words, and run it with Return. It shows each
  command's keys and lists the commands you ran last first.
- Languages: English by default, with German included. Settings ▸ General ▸ Language
  can follow the system language.
