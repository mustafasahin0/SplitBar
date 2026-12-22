# AGENTS.md — SplitBar

Guide for coding agents and contributors working on **SplitBar** — an ultra-lightweight native macOS menu bar Chrome-style split-window manager (`⌃⌥Space`) written in **Pure Objective-C + C**.

---

## Non-Negotiable Engineering Guardrails

- **Pure Objective-C + C only** (`clang`, `-Oz -flto -fvisibility=hidden -Wall -Wextra -Werror -Wno-unused-parameter -fobjc-arc -mmacosx-version-min=13.0`, `LSUIElement = true`).
- **Forbidden**: Swift, SwiftUI, Electron, CoreData / SwiftData / SQLite, `NSURLSession` / `CFNetwork`, `NSTextField` / `NSTextView` / TextKit, `NSVisualEffectView`, `NSMenu`, Screen Recording APIs (`ScreenCaptureKit` / `CGWindowListCreateImage`), Sparkle / XPC helpers, third-party dependencies, Dock icons, or active polling timers / `CGEventTap` hooks when idle.
- **Allowed linked libraries only** (`otool -L` CI guardrail — 11 system libraries): `AppKit`, `ApplicationServices`, `Carbon`, `CoreFoundation`, `CoreGraphics`, `CoreText`, `Foundation`, `QuartzCore`, `ServiceManagement`, `libobjc.A`, `libSystem.B`.
- **Targets & CI Caps**: Universal binary (`arm64` + `x86_64`) **≤ 460 KB** (`~400 KB` on Clang 21), **`0.0%` idle CPU**, **`~12.0 MB` idle physical footprint** (`~24.4 MB` peak with popover open, zero Metal/AGX pipeline).

---

## Architecture Invariants (Do Not Regress)

1. **Zero-polling global hotkeys**: Register all `⌃⌥` shortcuts (`⌃⌥Space`, `⌃⌥2/3/4`, `⌃⌥←/→/↑/↓`, `⌃⌥=`, `⌃⌥S`, `⌃⌥Z`, `⌃⌥⌫`) via Carbon `RegisterEventHotKey` in `src/SBHotKey.m` — zero polling, zero event taps, `0.0%` idle CPU.
2. **Event-driven window management (zero Screen Recording)**: Enumerate on-screen Z-order via `CGWindowListCopyWindowInfo` (no Screen Recording needed), fetch window titles and manipulate bounds via `AXUIElement` in `src/SBWindowManager.m`, temporarily clear `AXEnhancedUserInterface` only when set, and attach `AXObserver` strictly to the 1–4 active split PIDs (torn down immediately on release).
3. **Zero-Metal floating Chrome-style dividers & sublayer outline preview**: Render thin `12 pt` divider panels and the drag-only ratio badge pill via CPU `CGBitmapContext` → `CALayer.contents` in `src/SBDividerOverlay.m` (never override `NSView.drawRect:` or use `NSVisualEffectView`). Implement Outline Preview mode via lightweight `CALayer` borders + tiny label pills (never allocate full-screen bitmaps). Show dividers ONLY when a split participant app or SplitBar is frontmost on the current Space, and call `malloc_zone_pressure_relief(NULL, 0)` on drag end and split release.
4. **Ephemeral zero-Metal, zero-TextKit popover + inline window picker**: Lazily allocate and immediately destroy `SBKeyPanel`/`SBPopoverView` on open/close, rasterize 16×16 app icons strictly inside an ephemeral dictionary purged in `dealloc`, never use `NSMenu`, and trim heap pages on close.
5. **Pure-C deterministic testability**: Keep all coordinate transforms, 2/3/4-pane split geometry across all 9 layouts, exact integer gap rounding, drag clamping, magnetic snap, keyboard nudging, undo stack, `0600` atomic custom preset binary persistence, `splitbar://` URL parser, and out-of-process `/usr/bin/curl` update check inside `src/SBEngine.c` with zero framework dependencies so `make test` runs fast and deterministically.
6. **Never prompt for Accessibility at launch**: Only prompt `AXIsProcessTrustedWithOptions` when the user clicks the in-popover Grant Accessibility banner/button or triggers a split action.

---

## Verification Commands

```bash
make test
make icon && make universal
codesign --verify --deep --strict SplitBar.app
stat -f%z SplitBar.app/Contents/MacOS/SplitBar
otool -L SplitBar.app/Contents/MacOS/SplitBar
```

For live footprint profiling on a settled process:
```bash
ps -axo pid,pcpu,pmem,rss,comm | grep SplitBar
vmmap -summary <pid> | head -n 40
```

---

## Release & Documentation Checklist

1. Bump version in `Makefile` (`VERSION`), `Info.plist` (`CFBundleShortVersionString` / `CFBundleVersion`), and download/version references in `README.md`, `docs/index.html`, and `docs/llms.txt`.
2. Add a matching `## [X.Y.Z] - YYYY-MM-DD` section at the top of `CHANGELOG.md` (auto-published by `.github/workflows/release.yml`).
3. Keep unsigned open-source installation docs using standard macOS **System Settings → Privacy & Security → Open Anyway** (never recommend `--no-quarantine` or `xattr` commands).
4. Keep the interactive web demo in `docs/index.html` and `docs/preview.png` (`scripts/make_preview.m`) aligned with real app behavior, then tag and push (`git tag -a vX.Y.Z -m "SplitBar vX.Y.Z" && git push origin main vX.Y.Z`).
