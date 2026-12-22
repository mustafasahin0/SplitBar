# Contributing to SplitBar

Thank you for helping keep **SplitBar** fast, reliable, and ultra-lightweight!

## Engineering Guardrails

Before opening a pull request, read [`AGENTS.md`](AGENTS.md) and verify every guardrail:

- **Pure Objective-C + C only** (`-Oz -flto -fvisibility=hidden -Wall -Wextra -Werror -Wno-unused-parameter -mmacosx-version-min=13.0`, `-fobjc-arc`).
- **No Swift, SwiftUI, Electron, TextKit (`NSTextField`/`NSTextView`), `NSVisualEffectView`, `NSMenu`, `CFNetwork`/`NSURLSession`, Screen Recording APIs, or third-party dependencies.**
- **Zero idle CPU (`0.0%`)** — never add polling timers or idle `CGEventTap` hooks.
- **Zero Metal GPU pipeline** — render ephemeral popovers and floating divider strips directly via CPU `CGBitmapContext` → `CALayer.contents` and call `malloc_zone_pressure_relief(NULL, 0)` on dismissal.

## Local Verification

```bash
make test
make icon && make universal
codesign --verify --deep --strict SplitBar.app
stat -f%z SplitBar.app/Contents/MacOS/SplitBar
otool -L SplitBar.app/Contents/MacOS/SplitBar
```

## Pull Requests

1. Keep pure-C layout geometry, coordinate conversion, persistence, and URL logic inside `src/SBEngine.c` with matching unit tests in `tests/test_splitbar.m`.
2. Ensure CI passes all checks (`make universal`, `make test`, binary size cap, and strict 11-library `otool -L` allowlist).
3. Update `README.md`, `CHANGELOG.md`, and `docs/index.html` if user-facing behavior changes.
