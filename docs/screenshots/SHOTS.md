# Screenshots for the README

All shots are built from the made-up files of `Scripts/make-demo-folder.py`
(default `/Users/Shared/Gubu Demo`), so no personal files or paths show.

| File | What it shows |
|---|---|
| `home-light`, `home-dark` | Top of the README (GitHub picks one by the reader's mode): `Scripts/hippo.py` in a large preview with “python” in the language menu (the only code shown with syntax colours); `Aurora/Sources/Aurora` with M, A and ? letters and a terminal running `git log` and `git status`, about three empty lines under the last prompt. |
| `workspaces-light` | `Data/sales-2026.csv` as a table; `Documents/Workspaces.docx` through Quick Look, explaining workspaces. Preview heights differ per side. |
| `compare-dark` | `Compare/settings-old.yaml` against `settings-new.yaml` after one block was sent to the left: arrows in the middle, ● and Save. The diff itself names folder compare and the sync directions. |
| `models-light` | `Archives/Look right.zip` as a tree, its file names telling about the model on the right, about four empty lines under it; `3D` in icon view with STL thumbnails, `Knot.stl` in 3D in a taller preview. |
| `space-dark` | Treemap of `Data` (files of several kinds, so the colours show), both previews the same height; `Data/What is this.md` rendered, explaining the treemap. |
| `search-light` | Advanced Search for the text “hippo” in `Documents` with Include Spotlight: four PDFs, `Found It.pdf` in the preview. Behind it, with the sidebar hidden, `Hippo Facts.pdf` on the left and a photo on the right. |

Every shot has at least one terminal tab and two top bars with two tabs.
The text in the demo files explains what each picture shows.

## How they were taken

- A copy of the app under its own identifier (`dev.gubu.shots`), so it has
  its own settings: Cloud Drives and Tags hidden in the sidebar, four saved
  servers with `example` addresses, and two small disk images mounted as
  “Projects SSD” and “Photo Archive”. Personal volumes ejected first.
  Two saved workspaces, “Aurora” and “Photo Sorting”. Network is moved to
  the end of the sidebar. The tabs of each shot are written into the copy's
  saved window state before it starts.
- The terminal runs a demo shell (`SHELL` set for the copy, a `ZDOTDIR`
  whose `.zshrc` sets the prompt to `➜ <folder> %`), so no user or host
  name shows.
- Light shots use the Gubu Light theme, dark shots the Gubu theme.
- Window 1352 × 847 points on a Retina display, captured without the
  pointer by `screencapture -l <window id> -o`, then given a soft shadow.
  The search shot puts the separately captured Search window, made
  860 × 640, centered over the main window.
  A server found on the local network by Bonjour was painted out of the
  sidebar, as it cannot be hidden in the app.
