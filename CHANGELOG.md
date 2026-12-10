# Changelog

The version lives in `appVersion` at the top of `ClaudeUsageWidget.swift`; `build.sh` copies it into the app. Releases are tagged `vX.Y.Z` on GitHub, and the widget checks once a day whether a newer one is out.

## 1.1.3 — 2026-12-10

### New
- A notification when a limit you used up is back after its reset (session, weekly or per-model). The widget fetches right after the reset time, so you don't have to watch the panel; it is remembered across restarts.

## 1.1.2 — 2026-12-10

### Fixed
- The panel could stop opening, by click or ⌃⌥U: a close that never finished left it "shown" but invisible, and every press only closed it again. It now opens again; a press during the closing animation no longer gets lost either.
- Reading the login from the Keychain gives up after 10 s (it could wait forever), and only one refresh runs at a time, so stuck ones no longer pile up.
- A notification that should fire once per window could fire again later (the remembered list was trimmed at random).

### New
- Diagnostics in the macOS unified log: clicks and ⌃⌥U, limit fetches and errors, and moments the app stops responding (see README → Notes).

## 1.1.1 — 2026-12-09

### Changed
- Faster start: what the widget has read from the Claude Code logs is kept on disk, so a launch reads only what was logged since (here 7–9 s → 0.2 s).

### Fixed
- Open at login no longer stays off after another copy's `--uninstall` or a replaced app: the widget remembers the choice and registers again at launch.

## 1.1.0 — 2026-12-09

### New
- **Weekly pace**: a forecast under each ring says whether the limit lasts until its reset or when it runs out (weekly limits use the pace of the last 24 hours), a chart of the week so far against an even pace, a tip and a notification when a weekly limit would run out early. Limit history is kept for 8 days.
- **One-step install**: `install.sh` (build, install to `~/Applications`, start, `--uninstall`) and an install skill for Claude and other AI assistants (`/install-widget`).
- **Open at login** switch in the panel (macOS Login Items), replacing the LaunchAgent; `--open-at-login on|off|status` for scripts.
- **Shortcut** ⌃⌥U opens and closes the panel from anywhere.
- **Updates**: a version number (`--version`), this changelog, and a daily check for a newer release.
- **Demo mode** (`--demo`, `--en`) with made-up data, for screenshots.
- The UI follows the system language until CZ / EN is chosen.

### Changed
- Claude Code logs are read incrementally: after the first scan a refresh reads only new lines (seconds of CPU → a few milliseconds).
- "Session is waiting for you" is sent only after a run of 2 minutes or more, with how long it took.
- When the access token is about to expire or is rejected, the widget lets the Claude Code CLI renew it (`claude auth status`) and tries again.

### Fixed
- Plan limits that can't be fetched no longer look current: the panel dims them, says when they are from and why, and the menu bar shows `42%?`. Clear messages for an ended login, an expired or rejected token, and rate limiting (with a pause before the next try).
- The panel no longer jumps to another place or display when it grows (macOS 26 reports the menu bar icon's window off-screen).
- The README screenshot was missing.

## 1.0.0 — 2026-10-15

First version: menu bar icon with the session limit and working sessions, a Liquid Glass panel with plan limits, Claude Code usage, open sessions with subagents and context, tips, Mac memory, notifications, a desktop card mode and a CZ / EN switch.
