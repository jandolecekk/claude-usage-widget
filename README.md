<div align="center">

# Claude usage widget

**See your Claude plan limits right in the macOS menu bar — no more opening `/usage` to check how much you have left.**

[![macOS 26+](https://img.shields.io/badge/macOS-26%2B%20(Tahoe)-000000?logo=apple&logoColor=white)](#quick-start)
[![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)](ClaudeUsageWidget.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

<img src="docs/screenshot.png" alt="Claude usage widget: the menu bar icon and the Liquid Glass panel" width="420">

</div>

A small macOS menu bar app that shows how much of your Claude plan you have used, what your Claude Code sessions are doing, and how your Mac's memory is holding up.

The menu bar icon shows the current 5-hour session limit in % and the number of Claude Code sessions that are working right now. Click it to open a Liquid Glass panel with the details.

> 🇨🇿 / 🇬🇧 The UI follows your system language: Czech on a Czech system, English otherwise. Switch with the **CZ / EN** button in the panel header (or right-click); the choice is remembered.

## Features

- 📊 **Plan limits**: the 5-hour session, the weekly limit and per-model weekly limits, with reset times and a forecast of when you hit them at your current pace (weekly: the pace of the last 24 h), plus a chart of the week so far against an even pace.
- 📈 **Claude Code today and over 7 days**: tokens (including cache), output tokens, replies and sessions, plus a 7-day sparkline.
- 🖥️ **Open sessions**: status (working / running a command / waiting), uptime, tokens, RAM, context window fill, cache state, and subagents with their duration, tokens and tool calls.
- 💡 **Tips**: pace against the session and weekly limits, weekly limit ≥ 70 %, context ≥ 70 %, cold cache (idle longer than the cache TTL with a context of 150k+), memory pressure.
- 🧠 **Mac memory**: used / total, app / wired / compressed, swap, pressure, top apps.
- 🔔 **Notifications** when you approach a limit, a session starts waiting for you, context fills up or memory pressure turns critical ([details](#notifications)).
- ⌨️ **Shortcut** ⌃⌥U opens and closes the panel from anywhere (turn it off in the right-click menu).
- 🪟 **Desktop card**: an optional small glass card for the desktop instead of the menu bar icon.

## Quick start

Requires macOS 26 (Tahoe). Plan limits need a Claude Code login.

**Let Claude install it.** Paste this into Claude Code (or another AI assistant that can run commands on your Mac):

> Install the Claude usage widget from https://github.com/jandolecekk/claude-usage-widget by following `.claude/skills/install-widget/SKILL.md` in that repository.

It clones the repo, asks whether to open the widget at login, builds and installs it, fixes what it can and checks that it works. Already have the repo open in Claude Code? Type `/install-widget`.

**Or do it yourself:**

```sh
git clone https://github.com/jandolecekk/claude-usage-widget.git
cd claude-usage-widget
./install.sh --open-at-login
```

`install.sh` checks macOS and the Swift toolchain (missing? `xcode-select --install`; full Xcode is not needed), builds the app, installs it as `~/Applications/ClaudeUsage.app` and starts it. Drop `--open-at-login` if you don't want it at login; you can switch it later at the bottom of the panel. Update with `git pull && ./install.sh`, remove with `./install.sh --uninstall`. Prefer to run it from the repo folder? `./build.sh && open ClaudeUsage.app`.

Quit with the power button in the panel (desktop mode: right-click → *Quit widget*).

> **The icon is missing from the menu bar?** On a MacBook with a notch, macOS may hide it; see [Notes](#notes).

## More details

<details>
<summary><b>Other modes: <code>--desktop</code> and <code>--dump</code></b></summary>

<br>

- `--desktop`: a floating glass card on the desktop instead of the menu bar icon. Drag to move; the position is remembered.
- `--dump`: print what the widget sees (sessions, usage, memory, plan limits or the error) to the terminal, for debugging.

```sh
ClaudeUsage.app/Contents/MacOS/ClaudeUsage --desktop
ClaudeUsage.app/Contents/MacOS/ClaudeUsage --dump
```

</details>

<details>
<summary><b>Where the data comes from</b></summary>

<br>

- **Plan limits**: `api.anthropic.com/api/oauth/usage`, the undocumented endpoint that `/usage` in Claude Code uses. The OAuth token is read from the Keychain item `Claude Code-credentials` via `/usr/bin/security`. The widget never stores the token. The access token lives about 8 hours and only the CLI renews it, so when it is about to expire or the API rejects it, the widget runs `claude auth status` in the background (with the desktop app's env token removed) and tries again. The login itself lasts about a month (`loginExpiresAt` in `claude auth status`); after that the panel says so: run `claude` in Terminal and `/login`. The desktop app passes its own token to its sessions and never updates the Keychain item, so it doesn't keep this login alive. When limits can't be fetched, the panel dims the last known numbers and shows when they are from, and the menu bar shows `42%?`.
- **Limit history** (for the weekly forecast and chart): `~/Library/Application Support/ClaudeUsage/limit-history.json`, 8 days.
- **Usage stats**: local Claude Code logs in `~/.claude/projects/**/*.jsonl`. The first scan reads the last 7 days of logs (can take a few seconds); after that each refresh reads only the lines added since.
- **Sessions**: `~/.claude/sessions/<pid>.json` (live PIDs only); subagents from `~/.claude/projects/<cwd>/<session>/subagents/*.jsonl` and `.meta.json`.
- **Context window**: not stored in the logs. The widget assumes 1M tokens for the 5.x Opus / Fable / Sonnet models (auto-compact was observed at 976k) and 200k for Haiku; see `contextLimit(for:)`. Cache TTL is 1 h when `usage.cache_creation.ephemeral_1h_input_tokens` is present, otherwise 5 min.
- **Memory**: totals computed the way Activity Monitor does (app = internal − purgeable, wired, compressor pages), swap from `vm.swapusage`, pressure from `kern.memorystatus_vm_pressure_level`. Per process it uses `ri_phys_footprint` (Activity Monitor's *Memory* column), grouped by the owning `.app`. Claude Code = every `claude` process plus everything it spawned (MCP servers, shells, dev servers). Root processes can't be read.

Plan limits refresh every 5 minutes; sessions and memory every 10 seconds. Refresh manually with the arrow button or right-click → *Refresh*.

</details>

<details id="notifications">
<summary><b>Notifications</b></summary>

<br>

- Session or weekly limit at ≥ 80 % and ≥ 95 % (once per reset window).
- A weekly limit would run out within 2 days, before its reset, at the current pace (once per week).
- A session goes from working to waiting after working for at least 2 minutes (short replies you are watching stay quiet).
- Session context at ≥ 80 % and ≥ 90 % (once per session).
- Critical memory pressure (at most once an hour).

Turn them off with the bell in the panel header.

</details>

<details id="notes">
<summary><b>Notes</b></summary>

<br>

- **The icon is missing from the menu bar?** On a MacBook with a notch, macOS hides status items that don't fit to the right of the notch, without any warning. The widget asks for a slot near the clock (`NSStatusItem Preferred Position ClaudeUsage` in `com.jandolecek.claude-usage`); ⌘-drag the icon to move it. If it is still hidden, make room by turning off other menu bar items (System Settings → Menu Bar) or by shortening wide ones.
- The panel scrolls when it is taller than the screen the menu bar icon is on (with several displays it is sized to that screen, not to the one with the active window).
- `@State` doesn't compile without Xcode (the macro plugin is missing), so UI state lives in `UsageStore`.

</details>

---

⭐ **If the widget helps you, give the repo a star** — it helps other Claude users find it.

## License

[MIT](LICENSE)
