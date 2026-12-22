<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="SplitBar App Icon" />
</p>

<h1 align="center">SplitBar</h1>

<p align="center">
  A free, open-source, ultra-lightweight native macOS menu bar Chrome-style split-window manager (<code>⌃⌥Space</code>).<br/>
  Pure Objective-C + C · 12.0 MB idle footprint · 0.0% idle CPU · 400 KB Universal Binary · Zero dependencies.
</p>

<p align="center">
  <a href="https://github.com/mustafasahin0/SplitBar/releases/latest/download/SplitBar-1.0.0-universal.dmg"><strong>Download DMG (Universal · Apple Silicon &amp; Intel)</strong></a>
  &nbsp;·&nbsp;
  <a href="https://mustafasahin0.github.io/SplitBar/"><strong>Live Website &amp; Interactive Demo</strong></a>
  &nbsp;·&nbsp;
  <a href="https://mustafasahin0.github.io/SplitBar/llms.txt"><strong>llms.txt</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/mustafasahin0/SplitBar/actions/workflows/ci.yml"><img src="https://github.com/mustafasahin0/SplitBar/actions/workflows/ci.yml/badge.svg" alt="CI" valign="middle" /></a>
</p>

<p align="center">
  <img src="docs/preview.png" width="840" alt="SplitBar macOS Chrome-style multi-window split screen with draggable blue divider and menu bar popover" />
</p>

---

## Why SplitBar?

Chrome's Split View makes dragging a center handle to resize panes side-by-side effortless — but on macOS it only works inside a single browser window, while full-featured SwiftUI/Electron window managers can burn 80–200+ MB of RAM and run continuous mouse event taps in the background.

**SplitBar** brings that exact **Chrome Split View** experience across **any 2, 3, or 4 macOS windows** in a zero-bloat **Pure Objective-C + C** native menu bar app — sitting right at the native macOS memory and CPU floor:

| Metric (measured on macOS 27.3, ARM64) | SplitBar 1.0.0 | Typical SwiftUI / Electron WM |
| :--- | :---: | :---: |
| **Idle Physical Footprint (`vmmap`)** | **12.0 MB** (`0.1%` RAM) | 80 – 220+ MB |
| **Peak Physical Footprint** | **24.4 MB** (popover open) | 180 – 400+ MB |
| **Idle CPU** | **0.0%** | 1% – 12% (event tap polling) |
| **Universal Binary Size** | **400 KB** (`arm64` + `x86_64`) | 15 – 120 MB |
| **Third-Party Dependencies** | **0** (11 core Apple libraries) | SwiftUI, Sparkle, Electron, etc. |
| **Screen Recording Permission** | **Never Required** | Often requested for previews |

### How It Stays Ultra-Light
- **Zero-Polling Global Shortcuts**: Registers all `⌃⌥` hotkeys via Carbon `RegisterEventHotKey` directly — zero background key polling, zero continuous `CGEventTap` mouse listeners, `0.0%` idle CPU.
- **Zero-Metal, Zero-TextKit Ephemeral UI**: Both the menu bar popover and Chrome-style floating divider strips render directly into CPU `CGBitmapContext` → `CALayer.contents` (bypassing macOS's ~85 MB Metal `drawRect:` / `NSVisualEffectView` pipeline and TextKit/ICU overhead) and deallocate immediately when dismissed (`malloc_zone_pressure_relief`).
- **Sublayer-Only Outline Preview**: Optional Outline Preview drag mode uses lightweight `CALayer` borders + compact label pills (< 250 KB) instead of allocating a full-screen Retina bitmap buffer.
- **Event-Driven Active-Split Lifecycle**: Only attaches `AXObserver` notifications to the 1–4 participating PIDs while a split is active (0.0% idle CPU) and automatically hides floating dividers when switching to unrelated apps, Spaces, or screen lock.
- **No SQLite / CoreData / CFNetwork**: Saves custom layout presets in a compact atomic `0600` binary file (`presets.bin`) and runs optional update checks out-of-process via `/usr/bin/curl`.

---

## Features

- **2, 3 & 4-Window Split Layouts (9 Built-In)**:
  - **2 Windows**: `2 Columns (1 | 2)`, `2 Rows (1 / 2)`
  - **3 Windows**: `3 Columns (1 | 2 | 3)`, `Main Left + 2`, `2 + Main Right`, `Top + 2 Bottom`
  - **4 Windows**: `2×2 Grid` (with 2D center cross handle + `⌥`-drag row unlinking!), `Main Left + 3`, `4 Columns`
- **Chrome-Style Floating Draggable Dividers**: Grab the slim divider pill between any split windows to resize adjacent windows together in sync, with a live `60% │ 40%` floating badge and magnetic snap to `50%`, `33%`, and `25%` (hold `⇧` for free precision).
- **Direct Divider Gestures**:
  - **Drag** — Resize neighboring panes smoothly (`Live ~30 Hz` or `Outline Preview` in Settings)
  - **Double-click** — Snap split ratios immediately back to equal (`50/50`, `33/33/33`, `2×2`)
  - **Right-click** — Swap the two adjacent windows across the divider
- **Interactive Draggable Mini-Preview & Custom Presets**: Drag pane ratios right inside the menu bar popover, pick quick ratio chips (`50/50`, `60/40`, `70/30`, `50/25/25`, etc.), or click **`+ Save`** to store favorite custom arrangements.
- **Smart Window Slot Assigner**: Auto-populates slots `1..N` with the front-to-back windows on your active display; click any slot to reassign via an inline zero-`NSMenu` window picker or click `⇄` to swap.
- **Multi-Monitor & Undo Support**: Works independently on any connected display (respecting menu bar, Dock, and notch) with an 8-level **Undo (`⌃⌥Z`)** stack that restores exact pre-split frames.
- **`splitbar://` URL Automation**: Trigger layouts from Apple Shortcuts, Raycast, Alfred, or Terminal (`splitbar://open`, `splitbar://split/2cols?ratios=65,35`, `splitbar://split/3cols?ratios=50,25,25`, `splitbar://split/main-left`, `splitbar://split/grid`, `splitbar://equalize`, `splitbar://swap`, `splitbar://undo`, `splitbar://release`).

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| **`⌃⌥Space`** | Open / close SplitBar popover |
| **`⌃⌥2`** | Instant 2-window split on active display |
| **`⌃⌥3`** | Instant 3-window split on active display |
| **`⌃⌥4`** | Instant 4-window 2×2 grid on active display |
| **`⌃⌥←` / `⌃⌥→`** | Nudge primary vertical divider left / right by 5% |
| **`⌃⌥↑` / `⌃⌥↓`** | Nudge primary horizontal divider up / down by 5% |
| **`⌃⌥=`** | Equalize active split ratios (`50/50`, `33/33/33`, `2×2`) |
| **`⌃⌥S`** | Rotate / swap windows across active split slots |
| **`⌃⌥Z`** | Undo last split (restore previous window positions & sizes) |
| **`⌃⌥⌫`** | Release active split and dismiss floating dividers |
| **`2` / `3` / `4`** *(popover open)* | Switch between 2, 3, and 4-window layouts |
| **`↵` (Return)** *(popover open)* | Apply / update split |
| **`⌘,`** *(popover open)* | Toggle inline Settings |
| **`Esc`** *(popover open)* | Close picker → Close Settings → Close popover |
| **`⌘Q`** *(popover open)* | Quit SplitBar |

---

## Installation

### Option 1: Homebrew (Recommended for easy updates)
```bash
brew install --cask mustafasahin0/tap/splitbar
```
Update anytime with:
```bash
brew upgrade --cask splitbar
```

### Option 2: Download Release DMG
1. Download [`SplitBar-1.0.0-universal.dmg`](https://github.com/mustafasahin0/SplitBar/releases/latest/download/SplitBar-1.0.0-universal.dmg) from [Releases](https://github.com/mustafasahin0/SplitBar/releases/latest).
2. Open the DMG and drag **SplitBar** into **Applications**.

> **First launch (unsigned open-source build):** Because this free project is ad-hoc signed rather than notarized with a paid Apple Developer account, macOS will ask you to approve it on first launch. Open **System Settings → Privacy & Security** and click **Open Anyway** (or right-click `SplitBar.app` → **Open**). Then grant **Accessibility** permission when prompted so SplitBar can move and resize windows (Screen Recording is never needed).

### Option 3: Build from Source (macOS 13+, Xcode Command Line Tools)
```bash
git clone https://github.com/mustafasahin0/SplitBar.git
cd SplitBar
make install
open /Applications/SplitBar.app
```

Other Make targets:
- `make` — build native architecture `SplitBar.app`
- `make universal` — build Universal Binary (`arm64` + `x86_64`) `SplitBar.app`
- `make test` — run 187 pure-C unit tests (coordinates, all 9 layouts, drag clamping, magnetic snap, 2×2 cross & Alt-unlink, nudging, undo stack, binary preset persistence, URL parser, update checker)
- `make icon` — regenerate `Resources/AppIcon.icns` & `docs/icon.png` from `scripts/make_icon.m`
- `make preview` — regenerate `docs/preview.png` from `scripts/make_preview.m`
- `make dmg` — build `dist/SplitBar-1.0.0-universal.dmg`
- `make clean` — remove build artifacts

---

## Privacy & Security

- **100% Local**: No telemetry, no analytics, no background network activity (only an optional HTTPS `HEAD` redirect check against GitHub Releases via `/usr/bin/curl`).
- **No Screen Recording Permission**: Window Z-order comes from `CGWindowListCopyWindowInfo` and titles/bounds from `AXUIElement`.
- **Private Storage**: Custom presets are written atomically (`O_NOFOLLOW` + `0600` + `fsync` + `rename`) to `~/Library/Application Support/SplitBar/presets.bin`.

## License

MIT — see [LICENSE](LICENSE).
