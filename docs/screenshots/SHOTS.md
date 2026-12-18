# Screenshots for the README

Built from the sample files of `Scripts/make-demo-folder.py`
(default `/Users/Shared/Gubu Demo`), so no personal files or paths show.

## Setup before shooting

- Run `Scripts/make-demo-folder.py`; start Gubu with the Gubu theme,
  English, sidebar with Favorites and Locations only (no personal favorites,
  no network servers, no workspaces with private names).
- Window about 1600 × 1000 points, on a Retina display (PNG at 2×).
- Each shot in light and in dark mode: `name-light.png`, `name-dark.png`.
  The README picks one with `<picture>` and `prefers-color-scheme`.
- Window only, with its shadow (`screencapture -l <window id>`), then
  shrink to at most 2400 px wide with `sips -Z 2400`.

## Shots

| File | Where in the README | What it shows |
|---|---|---|
| `hero` | top, instead of the ASCII sketch | Left: `Aurora` with Git letters, `README.md` selected, rendered Markdown in the preview. Right: `Photos` in icon view, one photo in the preview. Two tabs on the left. |
| `preview` | Why Gubu › A preview under every pane | Left: `Data/sales-2026.csv` as a table. Right: `3D/Ring.stl` turned a little. |
| `compare` | Why Gubu › compare / Compare section | `Compare/settings-old.yaml` and `settings-new.yaml` side by side. |
| `git` | Why Gubu › Knows Git | `Aurora/Sources/Aurora` with M, A and ? letters, branch and changes in the status bar, `Station.swift` with syntax colors in the preview. |
| `treemap` | Folder sizes | Treemap of the demo folder, sizes in the Size column of the other pane. |
| `archive` | Archives | `Archives/Aurora-1.0.zip` as a tree in the preview. |
| `drag` (GIF, optional) | Finder-grade drag and drop | Files dragged from left to right, the orange folder highlight and the copy badge. |

## README markup

```html
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/hero-dark.png">
  <img src="docs/screenshots/hero-light.png" alt="Gubu with two panes: a Git project with rendered Markdown on the left, photos in icon view on the right">
</picture>
```

Also on GitHub: a short description, topics (`macos`, `file-manager`,
`dual-pane`, `swift`, `appkit`, `finder-alternative`), and a social preview
image (1280 × 640) that has to be uploaded by hand in the repository
settings.
