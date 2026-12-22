# Security Policy

## Supported Versions

Security fixes are released on the latest `1.x` version of **SplitBar**.

## Security & Privacy Model

- **Zero Telemetry & Offline First**: SplitBar operates completely locally. The only outbound network request is an optional strict-HTTPS `HEAD` redirect check (`--proto =https --max-redirs 0`) via `/usr/bin/curl` against `https://github.com/mustafasahin0/SplitBar/releases/latest`.
- **Minimal Permissions**: SplitBar requires macOS **Accessibility** permission solely to move and resize application windows via `AXUIElement`. It never requests Screen Recording, Input Monitoring, Camera, Microphone, or Full Disk Access permissions.
- **Hardened File Storage**: Custom layout presets (`~/Library/Application Support/SplitBar/presets.bin`) and single-instance locks are opened with `O_NOFOLLOW` and `0600` private permissions, written atomically via `fsync` + `rename`.
- **Strict URL Scheme Validation**: `splitbar://` commands are strictly allowlisted and bounded in `src/SBEngine.c`.

## Reporting a Vulnerability

Please report suspected security issues privately via GitHub Security Advisories on the repository rather than opening a public issue. Include reproduction steps, macOS version, and SplitBar version.
