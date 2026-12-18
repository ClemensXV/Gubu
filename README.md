<p align="center"><img src="Resources/icon-1024.png" alt="Gubu app icon: a blue hippo" width="160"></p>

# Gubu

**A dual-pane file manager for the Mac that moves files around without getting in the way.**

Two panes, tabs on both sides, a preview and a terminal under each one, and
drag and drop that behaves like Finder's. Gubu is a native AppKit app written in Swift,
built on macOS's own frameworks, so it starts fast, stays fast with 100,000
files in a folder, and feels at home on macOS.

The name comes from *ngubu*, the hippo in Lingala, spoken in Kinshasa. Gubu
was called Hippo before.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/home-dark.png">
  <img src="docs/screenshots/home-light.png" alt="Gubu with two panes: a Python script with syntax colors in a large preview on the left, a Git project with status letters and a terminal running git status on the right">
</picture>

## Why Gubu

- **Two panes, done right.** Copy, move and compare between the sides with
  one keystroke. Tabs can be dragged to the other side or reordered.
- **A preview under every pane.** Text with line numbers, rendered Markdown,
  images, video, PDFs, CSV tables, JSON, 3D models, the contents of an
  archive, or two files compared line by line, right where you are, without opening a window.
- **A terminal built in.** Open a shell in the pane's folder as a tab next to
  the preview (⇧⌘T). It keeps running while the area is closed, and files
  dropped on it type in their paths.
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

## A closer look

**Tables, Word files and workspaces.** A CSV file as a table on the left.
On the right, a Word file, shown with Quick Look, explains workspaces: save
the tabs of both sides under a name and bring them back with one click.
Each side's preview has its own height.

<img src="docs/screenshots/workspaces-light.png" alt="A CSV file shown as a table on the left, a Word document about workspaces in the preview on the right">

**Compare files and folders.** Two files side by side, the changed lines and
characters highlighted, scrolling in sync. The arrows between them send a
block across, and Save writes it; Undo takes it back. Folders compare too,
and sync left to right, right to left, both ways or as a mirror.

<img src="docs/screenshots/compare-dark.png" alt="Two YAML files compared side by side with changes in red and green, arrows between them and a Save button after one block was sent across">

**Archives and 3D.** A ZIP's contents as a tree, without unpacking it. 3D
models get real thumbnails, and the preview shows them in 3D: drag to turn,
⌥-scroll to zoom.

<img src="docs/screenshots/models-light.png" alt="The contents of a ZIP archive as a tree on the left, STL models as thumbnails and a knot in 3D on the right">

**Where the space went.** Folder sizes in the Size column, and a treemap of
any folder, coloured by kind of file: click a rectangle to show that file
in the other pane. Markdown shows rendered.

<img src="docs/screenshots/space-dark.png" alt="A treemap of a data folder on the left, a rendered Markdown file explaining it on the right">

**Advanced Search.** By name, extension and text inside files, PDFs and
Word files included with Spotlight, in subfolders and hidden files, with a
preview of each hit and the results open as a tab.

<img src="docs/screenshots/search-light.png" alt="The Advanced Search window with PDFs containing the word hippo and a preview of one, in front of the main window with PDFs on the left and a photo on the right">

## Install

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

To build Gubu from source, see [Building](docs/building.md).

## More

- [All features](docs/features.md), area by area
- [Keyboard shortcuts](docs/keyboard-shortcuts.md)
- [Building, tests and translations](docs/building.md)
- [Roadmap](docs/roadmap.md)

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

## Privacy

Gubu sends nothing anywhere: no telemetry, no analytics, no update check,
no account. It only connects to the servers you add yourself.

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
