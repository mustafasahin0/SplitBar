## Summary

<!-- Briefly describe what changed and why. -->

## Guardrail Checklist

- [ ] Pure Objective-C + C only (no Swift, SwiftUI, Electron, TextKit, `NSMenu`, `NSVisualEffectView`, `CFNetwork`, or third-party dependencies)
- [ ] `make test` passes cleanly
- [ ] `make universal` compiles cleanly under `-Wall -Wextra -Werror`
- [ ] `otool -L SplitBar.app/Contents/MacOS/SplitBar` links only the 11 allowed core Apple libraries
- [ ] Universal binary stays within the `<= 460 KB` guardrail and idle CPU remains `0.0%`
