# Limits

A small macOS menu bar app that shows what's left of your AI usage limits across
**Claude**, **Codex** and **Cursor**: one compact block per account in the menu bar,
and a dropdown with every limit, when it resets, and a pace marker.

- **Bars show what's left** and drain towards empty. The pace tick marks how much
  *should* be left if usage were spread evenly across the window; dropping below it
  means you're running ahead of pace.
- **No setup.** It reuses the sign-ins already on your Mac:
  - Claude: Claude Code's keychain item (`Claude Code-credentials`). When the CLI is
    idle and the token has expired, Limits refreshes it once and writes it back so
    Claude Code stays signed in.
  - Codex: `~/.codex/auth.json` from `codex login`.
  - Cursor: the Cursor app's local state. Cursor 3.3x encrypts its tokens with
    Electron `safeStorage`; Limits decrypts them with the "Cursor Safe Storage"
    keychain key (macOS asks once; choose *Always Allow*).
- Refreshes every 5 minutes and whenever the dropdown opens (⌘R to force).

These are the providers' internal usage endpoints, not public APIs, so they can change.

## Build

Requires macOS 14+ and Xcode / Swift 5.10+.

```sh
./scripts/build-app.sh            # builds build/Limits.app
./scripts/build-app.sh --install  # also copies to /Applications and launches it
```

## Development

```sh
build/Limits.app/Contents/MacOS/Limits --demo                       # sample data
build/Limits.app/Contents/MacOS/Limits --demo --snapshot /tmp/shots # render PNGs and quit
```

`--snapshot` renders the dropdown and the menu bar strip in light and dark mode,
which is handy for reviewing design changes without screen recording access.

## Layout

```
Sources/Limits/
  LimitsApp.swift        MenuBarExtra entry point
  UsageStore.swift       Polling + per-provider status
  Model.swift            Windows, pace, provider IDs and logos
  Providers/             Claude, Codex, Cursor fetchers
  Views/                 Menu bar label and dropdown
Resources/               Provider logo masks
scripts/build-app.sh     Bundles the binary into Limits.app
```
