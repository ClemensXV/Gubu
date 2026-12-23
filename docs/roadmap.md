# Roadmap

Status legend: ✅ done · 🚧 in progress · ⬜ planned

## M0 — Scaffold ✅

- [x] SwiftPM package (`GubuCore`, `GubuUI`, `GubuApp`, `Gubu`)
- [x] AppKit application bootstrap
- [x] Main window: sidebar + two panes, split view, toolbar
- [x] Menu bar
- [x] `.app` bundle script, ad-hoc signing
- [x] Dependency-free self-test runner

## M1 — Browser ✅

- [x] Directory listing with metadata
- [x] Sortable columns (name, size, kind, modified), folders first
- [x] Navigation: double-click, back/forward/up/home, path bar, sidebar
- [x] Hidden files toggle
- [x] Live refresh (FSEvents, debounced, off the main thread)
- [x] Window state + favorites persistence
- [x] Tabs per pane (new/close/switch, restored on launch)
- [x] Mounted volumes in the sidebar
- [x] Grouping (kind/name)
- [x] Remember per-folder view settings

## M2 — Operations ✅

- [x] Copy / move between panes (menu) and drag & drop into a pane
- [x] Basic conflict resolution (`replace`, `skip`, `keepBoth`)
- [x] Transfer engine: plan, progress events, per-item policies
- [x] Clipboard: copy, cut, paste (file URLs on the pasteboard, cut moves on paste)
- [x] Conflict dialog with "apply to all" (asked per item, with a checkbox)
- [x] Undo / redo (trash restore, move back, rename back, new folder)
- [x] Activity window with progress and logs
- [x] Cancellation without partial files (staging name + atomic rename)
- [x] Cross-volume move via temporary name (rename, else copy + delete)
- [x] `copyfile(3)` for metadata fidelity (permissions, times, ACLs, xattrs)

## M3 — Comfort ✅

- [x] Quick Look panel and preview (Space, ⌘Y)
- [x] Get Info / inspector (⌘I, multi-selection)
- [x] Open With (menu bar and context menu)
- [x] Search in current folder (live name filter, ⌘F)
- [x] Advanced search (recursive, content, type/extension filters, preview, results tab)
- [x] Create ZIP archive (single item or selection)
- [x] Icon view (`NSCollectionView`)
- [x] Settings window (General, Activity, About)
- [x] Keyboard shortcut customization (recorder, conflict check, defaults)
- [x] Shortcut presets (Gubu Default, two for Classic Commander, Windows and Linux), two keys per command

## M4 — Stabilization 🚧

- [x] Unit/integration tests (dependency-free runner; XCTest when Xcode is available)
- [x] 100k-file performance target: under a second from opening the folder to the drawn list (about 0.65 s, measured in the app by `Scripts/ui-test.sh`)
- [x] Copy matrix across volumes (`Scripts/volume-test.sh`) and tests of the running app (`Scripts/ui-test.sh`)
- [x] Permission error dialogs (Full Disk Access shortcut)
- [x] Release build, icon, versioning (0.1.0)
- [x] Universal app for Apple silicon and Intel (`make-app.sh --universal`), macOS 14 or newer
- [ ] Test the cloud drives. Dropbox, Google Drive, OneDrive, Box and
      iCloud Drive show up through their sync folders, but none of them
      has been tried with a real account yet: listing, the cloud marks,
      Download Now / Remove Download, copying in and out.
- [x] First public release on GitHub (0.2.0)
- [x] Apple Developer Program, Developer ID signing + notarization
      (0.3.0): downloads open without the Gatekeeper warning
- [ ] TestFlight / Mac App Store: these require the App Sandbox, which
      limits a file manager with a built-in terminal; the notarized
      download outside the store does not need it.

## Post-MVP — Remote and advanced ⬜

- [x] SFTP / FTP providers
  - [x] Connection sheet for SFTP, FTP and FTPS (password or SSH agent)
  - [x] Browse, navigate, refresh and show the remote URL
  - [x] Download files and folders to the local pane
  - [x] Upload files and folders to the remote pane
  - [x] New folder, rename and permanent delete on remote panes
  - [x] Remembered server bookmarks (Go ▸ Servers, no passwords)
  - [x] Remote listing parser (UNIX `ls -l` output from SFTP and FTP)
  - [x] SSH key-file picker for SFTP
  - [x] Live FTPS verification against test.rebex.net (TLS 1.2 fallback for session resumption)
- [x] WebDAV (PROPFIND listing; GET/PUT/MKCOL/MOVE/COPY/DELETE)
- [ ] S3 / Backblaze B2
- [x] Cloud drives via installed desktop sync folders (iCloud, Dropbox, Drive, OneDrive, Box)
  - [ ] Native OAuth providers for machines without the desktop clients
- [x] Merge folders on copy and move (any depth, Keep Newer for files on both sides)
- [x] Folder compare and sync (update left/right, both ways, mirror; replaced files and extras go to the Trash)
- [x] Archive browsing (zip, tar.*, 7z, rar, iso, cpio, xar, pkg, cab, lha; read-only tabs)
- [x] Git status and actions (badges, stage/unstage, discard, commit)
- [x] Batch rename (template tokens, find/replace, numbering, preview)
- [x] Themes (System, Graphite, Nord, Solarized light/dark)

## Gubu — on top of OpenLift ✅

- [x] Rename to Hippo, hippo icon, accent from the logo (now orange #F98110, the sticker logo)
- [x] Rename to Gubu (from *ngubu*, hippo in Lingala): app, bundle ID dev.gubu.Gubu, modules, repository
- [x] Localization (English default, German, Settings ▸ Language with System option)
- [x] Tooltips everywhere; list text size (⌘+ / ⌘− / ⌘0)
- [x] Import Finder favorites; Network sidebar section; SMB shares (⇧⌘K)
- [x] Rounded rows and tabs, gray selection in the inactive pane
- [x] Cut / Copy / Paste on text in the path field
- [x] Preview area under each pane: text with line numbers, Markdown,
      archive contents; per-side switch in the status bar; linked dividers
- [x] Text viewer window (View as Text, ⌥⌘Y); placement setting
- [x] Compare Files: side-by-side diff with changed characters highlighted,
      in the preview areas or a window; context-menu entry
- [x] Show Hidden Files as one global switch with an eye button
- [x] Automatic folder sizes (off by default for network and cloud folders)
- [x] Folder sync in Compare Folders
- [x] Extract submenu: Here, To…, to Other Pane, to Other Pane As…
- [x] Finder tags: tag menu, custom tags, tag dots, sidebar Tags section
- [x] Drag and drop with Finder's rules (⌥ copy, ⌘ move, ⌥⌘ alias,
      move on one disk, copy across disks); drop onto folders
- [x] Drag tabs to the other side and reorder them
- [x] Fixed local signing certificate so macOS keeps granted permissions

## To build next 🔨

Decided on 2026-12-18; not started.

- [x] Compare Files: send changes across, block by block. Each changed
      block gets an arrow to copy it from left to right or from right to
      left, as in a merge tool, with undo and a save for each side.
- [x] Sidebar: drop files on a folder in the sidebar to move or copy them
      there, with Finder's rules (⌥ copies, ⌘ moves, move on one disk,
      copy across disks). Today the sidebar only takes folders, as new
      favorites, and files on a tag.
- [x] Sidebar: collapse and expand a section (Favorites, Locations, …),
      remembered across launches. Today every section is always open.
- [x] Sidebar: right-click a section title (the top level: Favorites,
      Locations, Cloud Drives, Network, Tags, Workspaces) for a menu with
      a checkmark per section, to choose which sections are shown.
- [x] Sidebar: a Recents entry as in Finder, listing the files used
      last.
- [x] Welcome window on the first launch (Help › Welcome to Gubu): language,
      Finder or Commander Style in one click, theme, Full Disk Access as an
      optional step, and a few tricks. Decided on 2026-12-22.
- [ ] Point to Full Disk Access once more when macOS asks for a folder for
      the first time.
- [ ] Branch view (⌃B, as in Total Commander): every file of the folder
      and all its subfolders in one flat list, with the subfolder's path
      beside each, to copy or move them all at once. ⌃B again goes back.
      A warning comes first for very large folder trees. Decided on
      2026-12-19, after the other Total Commander keys.
- [ ] Trash in the sidebar, complete, as in Finder: empty the Trash, put
      items back where they came from, and delete single items for good.
      Showing it under Locations is already built (needs Full Disk Access)
      but hidden behind `SidebarViewController.trashFeatureEnabled` until
      the rest is there. Decided on 2026-12-22. Estimated 1–2 days, in
      five parts (the first three give a usable Trash):
      1. Context menu inside the Trash: Put Back, Delete Immediately…,
         Empty Trash instead of Move to Trash (today the Trash shows the
         normal menu, with a pointless Move to Trash). Small.
      2. Empty Trash: with Full Disk Access Gubu deletes the contents of
         `~/.Trash` itself, after a confirmation that says it is final.
         (Finder's AppleScript `empty trash` would need Automation
         permission instead.) Small.
      3. Put Back for items Gubu trashed: Gubu already keeps the original
         place for undo; store it beside the Trash (original path per
         trashed name) so it survives a relaunch. Undoable. Small.
      4. Put Back for items Finder trashed: Finder keeps the original
         folder and name in the `.DS_Store` of `~/.Trash` (records `ptbL`
         and `ptbN`). The format is undocumented but well known; read it,
         never write it. Medium, the riskiest part.
      5. The Trash of other volumes (`/Volumes/X/.Trashes/<uid>`), shown
         merged with the home Trash as Finder does. Medium.
      Problems to solve:
      - Full Disk Access: without it Gubu cannot even list the Trash, so
        every part depends on the user granting it in System Settings,
        and Gubu must say so clearly when it is missing.
      - Finder's Put Back data is private and undocumented: Apple can
        change the `.DS_Store` format with any macOS update, and items
        trashed before Gubu ran may have no record at all. Put Back must
        fail gracefully (offer a folder to move the item to).
      - No official API: macOS offers `trashItem` to move into the Trash,
        but nothing to put back or empty. Everything beyond that is Gubu's
        own code on the files.
      - Name clashes: an item in the Trash is often renamed (`a.txt
        04-38-48-576.txt`); Put Back must restore the original name and
        handle a file of that name that exists again at the old place.
      - The original folder may be gone, or on a volume that is not
        mounted; Put Back then has to ask where to put the item.
      - Emptying is final and cannot be undone; locked files and items
        in use need a clear message instead of a silent failure.
      - iCloud Drive keeps its own "Recently Deleted", separate from the
        Trash; Finder shows those items in the Trash, Gubu would not.

## Ideas 💡

Not planned yet; to be designed before any work starts.

- AI assistant. Decide first:
  - Scope: per-file context actions (summarize, ask about a file, compare)
    vs. a command field or chat that moves, renames or sorts files.
  - Model: Claude API with the user's own key, a local model on the Mac, or both.
  - Safety: every change shown as a plan to confirm first, and undoable.
  - Placement: side panel, command field (⌘K style) or context menu only.
  - Privacy: what it may read (selection only vs. whole folder), especially
    with a cloud model.
  - Prior art: Windows Explorer AI actions / Copilot, Google Drive with Gemini,
    Cmdr (macOS), Nextcloud Assistant.

- Feature ideas, collected 2026-12-18. None of these is decided; each is
  to be looked at before any work starts.
  - Archives beyond ZIP: pack as 7z or tar.gz and the like, with a
    password where the format has one. Today Compress makes a ZIP only,
    and archives open read-only.
  - Symbolic links: make one from the selection (Make Alias exists).
  - Saved searches: keep an Advanced Search under a name and open it again,
    for example from the sidebar.
  - S3 and Backblaze B2 as servers.
  - Cloud services without their desktop client: sign in to Dropbox,
    Google Drive, OneDrive or Box from Gubu itself (OAuth).
  - Command palette: also list what the menus only fill in when they
    open, that is saved servers, workspaces, recent folders, Open With
    and tags.

- Gubu as an MCP server for Claude Code? Claude Code running in a
  terminal tab could then ask Gubu which folder is open and what is
  selected, and tell it to show a file in the preview or a folder on the
  other side, with both panes' folders open to it. Note: what Claude
  Code changes is not in Gubu's Undo.

- F-keys without fn while Gubu is in front, as an option, above all for the
  Commander layout. Looks possible (checked 2026-12-23, nothing tried yet):
  - Without a Touch Bar: macOS cannot be told that fn is held, but the
    setting "Use F1, F2, etc. keys as standard function keys" can be
    switched while it runs (`kIOHIDFKeyModeKey` with
    `IOHIDSetCFTypeParameter`). Fluor (MIT) does this per app. Gubu would
    turn it on when it comes to the front and put the old value back when
    another app does, and when it quits.
  - It holds for the whole Mac, so after a crash it would stay on: check at
    the next launch. With it on, brightness and volume need fn while Gubu
    is in front. Try on Apple silicon and with external keyboards, and
    whether it needs a permission.
  - With a Touch Bar: Gubu can show its own F1 to F12 there (`NSTouchBar`),
    as buttons that run the layout's commands. macOS can also show the real
    ones for chosen apps (System Settings › Keyboard › Touch Bar Settings ›
    Function Keys); pointing there may be enough. Needs a Mac with a Touch
    Bar to test.
  - Exists today: ⌥ with a digit in Classic Commander.

- Gubu button in the bottom-left corner: clicking the hippo icon opens a
  menu with the special features (Compare Files, Compare Folders, preview
  on/off). Unsure whether it is needed.

## Open questions ❓

- **Folder sizes and protected folders.** Automatic folder sizes walk every
  subfolder, so opening a folder like Pictures makes macOS ask for access to
  the Photos library (and similar prompts can come for Mail, Messages and
  other protected places). Declining is harmless: only that size stays empty.
  Option: skip privacy-protected areas (the Photos library, `~/Library`
  containers, …) when sizing automatically, and size them only on an explicit
  Calculate Folder Size. Undecided whether that is wanted.

## Engineering notes

- The `FileProvider` boundary is the contract that keeps remote support from
  touching the browser.
- Operations must never run synchronously on the main actor.
- Every destructive operation needs an inverse recorded for undo.
- Prefer small, reviewable commits; each milestone should build and pass
  `swift run GubuSelfTest`.
