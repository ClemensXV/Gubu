# Screenshots for the README

All shots are built from the made-up files of `Scripts/make-demo-folder.py`
(default `/Users/Shared/Gubu Demo`), so no personal files or paths show.

| File | What it shows |
|---|---|
| `overview-light`, `overview-dark` | Top of the README (GitHub picks one by the reader's mode): `Aurora` with Git letters and a terminal under it, `Photos` as thumbnails. |
| `preview-light` | `Data/sales-2026.csv` as a table, `3D/Ring.stl` in 3D. |
| `compare-light` | `Compare/settings-old.yaml` against `settings-new.yaml`. |
| `code-dark` | `Aurora/Sources/Aurora` with M and A letters, `Station.swift` with syntax colors, `Archives/Aurora-1.0.zip` as a tree. |
| `treemap-dark` | Treemap of `Data`, its folders with sizes in the other pane. |

One shot per feature, light and dark taking turns; only the top one has
both.

## How they were taken

- A copy of the app under its own identifier (`dev.gubu.shots`), so it has
  its own settings: Cloud Drives and Tags hidden in the sidebar, four saved
  servers with `example` addresses, and two small disk images mounted as
  “Projects SSD” and “Photo Archive”. Personal volumes ejected first.
  Two saved workspaces, “Aurora” and “Photo Sorting”; the overview shots open
  “Aurora” from the sidebar, so the tabs before it show as the unsaved
  entry. Network is moved to the end of the sidebar.
- The terminal runs a demo shell (`SHELL` set for the copy, a `ZDOTDIR`
  whose `.zshrc` sets the prompt to `➜ <folder> %`), so no user or host
  name shows.
- Light shots use a custom theme like Gubu's with a light appearance.
- Window 1352 × 847 points on a Retina display, captured without the
  pointer by `screencapture -l <window id> -o`, then given a soft shadow.
  A server found on the local network by Bonjour was painted out of the
  sidebar, as it cannot be hidden in the app.
