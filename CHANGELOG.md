# Changelog

All notable changes to **SplitBar** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-22

### Added
- **Chrome-Style Multi-Window Split View for macOS**: Arrange 2, 3, or 4 open macOS windows across 9 built-in layouts (`2 Columns`, `2 Rows`, `3 Columns`, `Main Left + 2`, `2 + Main Right`, `Top + 2 Bottom`, `2×2 Grid`, `Main Left + 3`, `4 Columns`).
- **Floating Draggable Split Dividers**: Grab the Chrome-style divider pill between any split windows to resize neighboring panes together in sync, with live `60% │ 40%` ratio badges, magnetic snap to `50%` / `33%` / `25%` (`⇧` free drag), `⌥`-drag unlinking on 2×2 grids, double-click to equalize, and right-click to swap adjacent windows.
- **Live (~30 Hz) & Outline Preview Resize Modes**: Smooth throttled live AX resizing by default, plus an ultra-lightweight `CALayer`-only Outline Preview mode in Settings for heavy Electron/browser apps.
- **Ephemeral Zero-Metal Menu Bar Popover (`⌃⌥Space`)**: Visual wireframe layout cards, interactive draggable mini-preview, quick ratio chips, saveable custom presets (`0600` binary store), auto-populated window slot assigner with inline window picker (zero `NSMenu`), and 8-level Undo (`⌃⌥Z`).
- **Zero-Polling Global Hotkeys**: Carbon `RegisterEventHotKey` bindings (`⌃⌥Space`, `⌃⌥2/3/4`, `⌃⌥←/→/↑/↓`, `⌃⌥=`, `⌃⌥S`, `⌃⌥Z`, `⌃⌥⌫`) using `0.0%` idle CPU.
- **Smart Space & App Visibility**: Event-driven observers hide floating dividers automatically when switching to unrelated apps, full-screen Spaces, or screen lock, and tear down all `AXObserver` hooks on release.
- **`splitbar://` URL Automation & Out-of-Process Update Check**: Automate splits from Shortcuts/Raycast/Terminal and check releases via `/usr/bin/curl` with zero `CFNetwork` loaded in RAM.
- **187 Pure-C Unit Tests & Strict CI Guardrails**: Verifies universal binary (`arm64` + `x86_64`), code signature, strict 11-library `otool -L` allowlist, and binary size cap.
