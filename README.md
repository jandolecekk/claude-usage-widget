<div align="center">

# Claude usage widget

**See your Claude plan limits right in the macOS menu bar — no more opening `/usage` to check how much you have left.**

[![macOS 26+](https://img.shields.io/badge/macOS-26%2B%20(Tahoe)-000000?logo=apple&logoColor=white)](#quick-start)
[![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)](ClaudeUsageWidget.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Build](https://github.com/jandolecekk/claude-usage-widget/actions/workflows/build.yml/badge.svg?branch=clean)](https://github.com/jandolecekk/claude-usage-widget/actions/workflows/build.yml)

<img src="docs/screenshot.png" alt="The Claude usage widget panel under its menu bar icon: session and weekly limit rings with forecasts, the week's progress, Claude Code stats, open sessions and Mac memory" width="436">

<sub>The panel with demo data (<code>--demo</code>)</sub>

</div>

A small macOS menu bar app that shows how much of your Claude plan you have used, whether it will last until the reset, what your Claude Code sessions are doing, and how your Mac's memory is holding up.

The menu bar icon shows the current 5-hour session limit in % and the number of Claude Code sessions working right now. Click it, or press **⌃⌥U** anywhere, to open a Liquid Glass panel with the details.

> 🇨🇿 / 🇬🇧 The UI follows your system language: Czech on a Czech system, English otherwise. Switch with the **CZ / EN** button in the panel header (or right-click); the choice is remembered.

## Features

- 📊 **Plan limits**: the 5-hour session, the weekly limit and per-model weekly limits, with reset times. Under each ring a forecast says whether that limit lasts until its reset at your current pace or when it runs out (weekly limits use the pace of the last 24 hours); per-model bars warn only when they run out early.
- 📉 **The week so far**: a small chart of the weekly limit since its reset against an even pace.
- 📈 **Claude Code today and over 7 days**: tokens (including cache), output tokens, replies and sessions, plus a 7-day sparkline.
- 🖥️ **Open sessions**: status (working / running a command / waiting), uptime, tokens, RAM, context window fill, cache state, and subagents with their duration, tokens and tool calls.
- 💡 **Tips**: session pace, a weekly limit that runs out within a day, weekly limit ≥ 70 %, context ≥ 70 %, cold cache (idle longer than the cache TTL with a context of 150k+), memory pressure.
- 🧠 **Mac memory**: used / total, app / wired / compressed, swap, pressure, top apps.
- 🔔 **Notifications** when you approach a limit, a used-up limit is back, a weekly limit is about to run out early, a session finishes a longer run, context fills up or memory pressure turns critical ([details](#notifications)).
- ⚠️ **Honest about stale data**: when the limits can't be fetched (login ended, token expired, rate limit, offline), the panel dims the last known numbers, says when they are from and why, and the menu bar shows `42%?`.
- ⌨️ **Shortcut** ⌃⌥U opens and closes the panel from anywhere.
- 🚀 **Open at login** with one switch in the panel.
- 🪟 **Desktop card**: an optional small glass card for the desktop instead of the menu bar icon.

## Quick start

Requires macOS 26 (Tahoe). Plan limits need [Claude Code](https://claude.com/claude-code) installed and logged in.

**Let Claude install it.** Paste this into Claude Code (or another AI assistant that can run commands on your Mac):

> Install the Claude usage widget from https://github.com/jandolecekk/claude-usage-widget by following `.claude/skills/install-widget/SKILL.md` in that repository.

It clones the repo, asks whether to open the widget at login, builds and installs it, fixes what it can and checks that it works. Already have the repo open in Claude Code? Type `/install-widget`.

**Or do it yourself:**

```sh
git clone https://github.com/jandolecekk/claude-usage-widget.git
cd claude-usage-widget
./install.sh --open-at-login
```

`install.sh` checks macOS and the Swift toolchain (missing? `xcode-select --install`; full Xcode is not needed), builds the app, installs it as `~/Applications/ClaudeUsage.app`, removes the LaunchAgent of older versions, checks the Claude Code login and starts the app. Drop `--open-at-login` if you don't want it at login; you can switch it later at the bottom of the panel.

| | |
|---|---|
| Update | `git pull && ./install.sh` (settings and Open at login are kept), or ask Claude to update the widget |
| Uninstall | `./install.sh --uninstall` |
| Install elsewhere | `./install.sh --dest ~/Tools` |
| Run from the repo folder | `./build.sh && open ClaudeUsage.app` |

Quit with the power button in the panel (desktop mode: right-click → *Quit widget*).

> **The icon is missing from the menu bar?** On a MacBook with a notch, macOS may hide it; see [Notes](#notes).

## Using it

- **Panel**: click the ✳ icon or press **⌃⌥U**. Header buttons: refresh, notifications on/off, CZ / EN, quit.
- **Right-click the panel**: refresh, switch language, turn the ⌃⌥U shortcut off or on, open at login, update check on or off, the version, quit.
- **Bottom of the panel**: the *Memory widget on desktop* and *Open at login* switches.
- Plan limits refresh every 5 minutes, sessions and memory every 10 seconds.

## More details

<details>
<summary><b>Command-line options</b></summary>

<br>

- `--desktop`: a floating glass card on the desktop instead of the menu bar icon. Drag to move; the position is remembered.
- `--dump`: print what the widget sees to the terminal, for debugging: sessions, Claude Code usage, memory, *Open at login*, the shortcut, and each plan limit with its forecast (or the error).
- `--version`: print the version.
- `--open-at-login on|off|status`: the panel's *Open at login* switch, for scripts. Exits 2 when macOS wants approval in Login Items.
- `--demo`: the panel with made-up data, for screenshots. Nothing is read from your Mac or sent anywhere, and refresh does nothing. Add `--en` for English this run only (the saved language stays).

```sh
~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --dump
```

</details>

<details>
<summary><b>Where the data comes from</b></summary>

<br>

Everything stays on your Mac. The widget makes two kinds of network request: the plan limits call to `api.anthropic.com`, and once a day the update check to GitHub (below), which sends nothing about you or your Mac.

- **Plan limits**: `api.anthropic.com/api/oauth/usage`, the undocumented endpoint that `/usage` in Claude Code uses. The OAuth token is read from the Keychain item `Claude Code-credentials` via `/usr/bin/security`; the widget never stores it.
  - The access token lives about 8 hours and only the Claude Code CLI renews it. When it is about to expire or the API rejects it, the widget runs `claude auth status` in the background (with the desktop app's token removed from the environment) and tries again.
  - The login itself lasts about a month (`loginExpiresAt` in `claude auth status`). After that the panel says so: run `claude` in Terminal and `/login`. The Claude desktop app passes its own token to its sessions and never updates the Keychain item, so using only the desktop app doesn't keep this login alive.
  - On a rate limit (HTTP 429) the widget waits for the time the API asks for (5 minutes if it doesn't say), refresh clicks included, and the panel says when it tries again.
- **Limit history** (for the weekly forecast and chart): `~/Library/Application Support/ClaudeUsage/limit-history.json`, a sample when a value changes or every 30 minutes, 8 days kept.
- **Usage stats**: local Claude Code logs in `~/.claude/projects/**/*.jsonl`. Each refresh reads only the lines added since the last one. What has been read is kept in `~/Library/Application Support/ClaudeUsage/log-scan-cache.plist` (the same session ids, models and token counts as the logs, 7 days), so a launch takes a fraction of a second instead of reading the whole week again; delete the file to start over.
- **Sessions**: `~/.claude/sessions/<pid>.json` (live PIDs only); subagents from `~/.claude/projects/<cwd>/<session>/subagents/*.jsonl` and `.meta.json`.
- **Context window**: not stored in the logs. The widget assumes 1M tokens for the 5.x Opus / Fable / Sonnet models (auto-compact was observed at 976k) and 200k for Haiku; see `contextLimit(for:)`. Cache TTL is 1 h when `usage.cache_creation.ephemeral_1h_input_tokens` is present, otherwise 5 min.
- **Memory**: totals computed the way Activity Monitor does (app = internal − purgeable, wired, compressor pages), swap from `vm.swapusage`, pressure from `kern.memorystatus_vm_pressure_level`. Per process it uses `ri_phys_footprint` (Activity Monitor's *Memory* column), grouped by the owning `.app`. Claude Code = every `claude` process plus everything it spawned (MCP servers, shells, dev servers). Root processes can't be read.
- **Updates**: once a day `api.github.com/repos/jandolecekk/claude-usage-widget/releases/latest` (public, no token). When a newer release is out, the panel shows a note with a link to what's new. Turn it off in the right-click menu.
- **Settings** (language, notifications, shortcut, update check, panel position, desktop card): the `com.jandolecek.claude-usage` defaults domain. Limits you used up wait there (`usedUpLimits`) until they are back.
- **Diagnostics**: the macOS unified log, subsystem `com.jandolecek.claude-usage` (see [Notes](#notes)); it stays on your Mac like any other app's log.

</details>

<details id="notifications">
<summary><b>Notifications</b></summary>

<br>

- Session or weekly limit at ≥ 80 % and ≥ 95 % (once per reset window).
- A limit you used up (100 %) is back after its reset: session, weekly or per-model. The widget checks right after the reset time, so it comes within a minute while the Mac is awake.
- A weekly limit would run out within 2 days, before its reset, at the current pace (once per week).
- A session goes from working to waiting after working for at least 2 minutes, with how long it took (short replies you are watching stay quiet).
- Session context at ≥ 80 % and ≥ 90 % (once per session).
- Critical memory pressure (at most once an hour).

Turn them off with the bell in the panel header.

</details>

<details id="notes">
<summary><b>Notes</b></summary>

<br>

- **The icon is missing from the menu bar?** On a MacBook with a notch, macOS hides status items that don't fit to the right of the notch, without any warning. The widget asks for a slot near the clock (`NSStatusItem Preferred Position ClaudeUsage` in `com.jandolecek.claude-usage`); ⌘-drag the icon to move it. If it is still hidden, make room by turning off other menu bar items (System Settings → Menu Bar) or by shortening wide ones.
- **Several displays**: the panel opens under the icon you clicked and is sized to that screen; it scrolls when it is taller. On macOS 26 the status item's own window reports a position on no screen, so the panel hangs from a small invisible window placed where the icon was clicked; ⌃⌥U opens it where you last clicked the icon.
- **Open at login** points to the app where it is now. Moved or reinstalled it elsewhere? Turn the switch off and on again (or run `./install.sh --open-at-login`). macOS keeps the setting per bundle ID, so `--uninstall` of any copy turns it off for all copies; the widget remembers your choice and puts the login item back the next time it starts.
- **⌃⌥U does nothing?** Another app may own the combination; the right-click menu then says so.
- **The panel doesn't open or the widget stops responding?** The widget logs what it does to the macOS unified log: each click and ⌃⌥U with the panel's state, a panel that was stuck half-closed and got reopened, every limits fetch or its error, and any moment the app stopped responding for 2 s or more. Read the last two hours (use `/usr/bin/log`: in zsh, `log` is a different built-in command):

  ```sh
  /usr/bin/log show --last 2h --info --predicate 'subsystem == "com.jandolecek.claude-usage"'
  ```

  No tokens or session names are logged. If the widget is frozen, `pkill -f ClaudeUsage.app/Contents/MacOS/ClaudeUsage` and `open ~/Applications/ClaudeUsage.app` restart it.

</details>

<details>
<summary><b>Project layout</b></summary>

<br>

| File | What it is |
|---|---|
| `ClaudeUsageWidget.swift` | The whole app (SwiftUI + AppKit), one file |
| `build.sh` | Compiles it with `swiftc` into an ad-hoc signed `ClaudeUsage.app` (notifications need an app bundle) |
| `install.sh` | Builds, installs to `~/Applications`, starts; `--uninstall` |
| `.claude/skills/install-widget/SKILL.md` | Install instructions for Claude and other AI assistants |
| `.github/workflows/build.yml` | CI on every pull request: build, `--version`, `--dump`, demo, `install.sh`, skill and a check for personal paths |
| `CHANGELOG.md` | What changed in each version |

`@State` doesn't compile without Xcode (the macro plugin is missing), so UI state lives in `UsageStore`.

</details>

---

⭐ **If the widget helps you, give the repo a star** — it helps other Claude users find it.

## Updates

The panel tells you when a new version is out (checked once a day). To update, run `git pull && ./install.sh` in the repository folder, or ask Claude:

> Update the Claude usage widget from https://github.com/jandolecekk/claude-usage-widget by following `.claude/skills/install-widget/SKILL.md` in that repository.

See [CHANGELOG.md](CHANGELOG.md) for what changed. Releasing a version: bump `appVersion` in `ClaudeUsageWidget.swift`, add it to the changelog, then tag `vX.Y.Z` and publish a GitHub release.

## License

[MIT](LICENSE)
