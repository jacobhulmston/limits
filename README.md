# Limits

A small macOS menu bar app that shows what's left of your AI usage limits across
**Claude**, **Codex**, **Cursor** and **Gemini**: one compact block per account in the menu bar,
and a dropdown with every limit, when it resets, and a pace marker.

- **Bars show what's left** and drain towards empty. The pace tick marks how much
  *should* be left if usage were spread evenly across the window; dropping below it
  means you're running ahead of pace.
- **Colour only when it matters.** In the menu bar a 5-hour session bar is green while
  it's running on pace. Any bar turns orange once usage is more than 20 points ahead
  of pace, and red past 50. Everything else stays plain, like other menu bar icons.
- **How many sessions your week lasts**, learned from your own usage, and whether a
  Codex limit reset is worth saving or should be used before it expires.
- **No setup.** It reuses the sign-ins already on your Mac:
  - Claude: Claude Code's keychain item (`Claude Code-credentials`). When the CLI is
    idle and the token has expired, Limits refreshes it once and writes it back so
    Claude Code stays signed in.
  - Codex: `~/.codex/auth.json` from `codex login`.
  - Cursor: the Cursor app's local state. Cursor 3.3x encrypts its tokens with
    Electron `safeStorage`; Limits decrypts them with the "Cursor Safe Storage"
    keychain key (macOS asks once; choose *Always Allow*).
  - Gemini: the Antigravity agent's Google sign-in (keychain item `gemini`), as saved
    when you sign in to Gemini in T3 Code. The token lasts an hour and the agent
    refreshes it while you use Gemini; Limits doesn't refresh it, so between uses the
    last reading stays on screen. Google only returns quota to requests that identify
    as Antigravity, so Limits does that for this one call.
- Refreshes every 5 minutes and whenever the dropdown opens (⌘R to force).

These are the providers' internal usage endpoints, not public APIs, so they can change.

## Install

Limits isn't notarised, so build it yourself (it's quick). You need macOS 14+ and
Xcode or the Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/jacobhulmston/limits
cd limits
./scripts/build-app.sh --install
```

It appears in the menu bar with whichever of Claude Code, Codex, Cursor and Gemini (via T3 Code) you're
signed into on that Mac. On first launch macOS asks whether Limits may read
"Claude Code-credentials", "Cursor Safe Storage" and "gemini" from the keychain: choose
*Always Allow*. Turn on *Open at login* from the dropdown.

## Build

The build is universal (Apple silicon and Intel).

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

## Credits

The Codex endpoint and window handling were adapted from
[CodexBar](https://github.com/steipete/CodexBar) (MIT).

## Licence

MIT. See [LICENSE](LICENSE).
