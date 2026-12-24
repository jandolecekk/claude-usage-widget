<div align="center">

# Claude usage widget

**See your Claude plan limits right in the macOS menu bar — no more opening `/usage` to check how much you have left.**

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B%20(Sequoia)-000000?logo=apple&logoColor=white)](#quick-start)
[![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)](ClaudeUsageWidget.swift)
[![Latest release](https://img.shields.io/github/v/release/jandolecekk/claude-usage-widget?label=release)](https://github.com/jandolecekk/claude-usage-widget/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Build](https://github.com/jandolecekk/claude-usage-widget/actions/workflows/build.yml/badge.svg?branch=clean)](https://github.com/jandolecekk/claude-usage-widget/actions/workflows/build.yml)

<img src="docs/screenshot.png" alt="Left, the top of the widget's panel: session and weekly limit rings with their forecasts, and four Claude Code sessions with context bars; one continues an earlier session and says to hand off after this step with a /session-handoff copy button, another has its handoff ready with a Copy the prompt button. Right, the medium desktop card: the same limit rings, Mac memory and the four sessions, the one at 74 % context highlighted" width="720">

<sub>The top of the panel and the desktop card, with demo data (<code>--demo</code>)</sub>

</div>

- **Know before you hit a limit.** Your 5-hour and weekly limits sit in the menu bar and on a desktop card, with a forecast of whether they last until the reset at your current pace, and a notification before you run out.
- **See what Claude Code is doing.** Open sessions with their status and context fill, a nudge to [hand off](#handoffs) or `/compact` before the context runs out, and where this week's tokens went, by project and model.
- **Nothing to set up.** It uses the Claude Code login you already have: no API key, no extra account, nothing to host. [Paste one line into Claude Code](#let-claude-install-it) and it installs itself.

🔒 Everything stays on your Mac. The widget makes two kinds of network request: the plan limits from Anthropic's API and a daily update check on GitHub ([details](#where-the-data-comes-from)).

The menu bar icon shows the current 5-hour session limit in % and the number of Claude Code sessions working right now (or the weekly limit, both, or just the icon: your choice in the settings). Click it, or press **⌃⌥U** anywhere, to open a Liquid Glass panel with the details.

> 🌐 **Languages:** English, Czech, German, French, Spanish, Brazilian Portuguese and Italian. The widget follows your system language when it has it, English otherwise; pick another in the globe menu in the panel header or in Settings → General. **Help translate it:** a language is one JSON file, see [Localizations/README.md](Localizations/README.md).

## Features

- 📊 **Plan limits**: the 5-hour session, the weekly limit and per-model weekly limits, with reset times. Under each ring a forecast says whether that limit lasts until its reset at your current pace or when it runs out (weekly limits use the pace of the last 24 hours); per-model bars warn only when they run out early.
- 📅 **Daily budget**: under the weekly ring (and on each per-model bar) how much of that limit you can use a day so it lasts until the reset, e.g. *≈ 13% a day to last*. In the warning color when the last 24 hours used more.
- 📉 **The week so far**: a small chart of the weekly limit since its reset against an even pace.
- 📈 **Claude Code today and over 7 days**: tokens (including cache), output tokens, replies and sessions, plus a 7-day sparkline.
- 🗂️ **Usage by project and model**: where the tokens of the last 7 days went, per project (the folder Claude Code ran in, worktrees counted with their repository) or per model.
- 🖥️ **Open sessions**: status (working / running a command / waiting), uptime, tokens, RAM, context window fill, cache state, and subagents with their duration, tokens and tool calls. Open a session's folder in Finder or in your terminal.
- 🤝 **Handoffs**: when a session's context fills up, the widget tells you to hand off (with a handoff skill installed) and copies the command for you. It links each handoff to the session that wrote it and the one that picked it up (*Continues …*, *Handed off to …*), and starts the next session from a fresh handoff with one click ([details](#handoffs)).
- 💡 **Tips**: session pace, a weekly limit that runs out within a day, weekly limit ≥ 70 %, context at its first warning (70 % by default), cold cache (idle longer than the cache TTL with a context of 150k+), memory pressure.
- 🧠 **Mac memory**: used / total, app / wired / compressed, swap, pressure, top apps.
- 🔔 **Notifications** when you approach a limit, a used-up limit is back, a weekly limit is about to run out early, a session finishes a longer run, context fills up or memory pressure turns critical. Each kind, the thresholds and quiet hours are set in the settings ([details](#notifications)).
- ⚠️ **Honest about stale data**: when the limits can't be fetched (login ended, token expired, rate limit, offline), the panel dims the last known numbers, says when they are from and why, and the menu bar shows `42%?`. Without a Claude Code login it tells you how to log in, with *Open Terminal* and *Try again* buttons.
- ⌨️ **Shortcut** ⌃⌥U opens and closes the panel from anywhere.
- ⚙️ **Settings** (the gear in the panel header): what the menu bar shows (session %, weekly %, both or just the icon; working sessions on or off, with a live preview), and the panel's sections in your order: drag to rearrange, switch off what you don't need.
- 🚀 **Open at login** with one switch in the settings.
- ⌨️ **Claude Code status line**: `--statusline` puts the model, the context fill and the session and weekly limits under Claude Code's prompt, in the widget's colours, without an extra API call ([setup](#claude-code-status-line)).
- 🪟 **Desktop card**: a compact glass card on the desktop with the plan limits (session and weekly rings with the forecast), your Claude Code sessions (working or waiting, context fill; a session past the first context warning stands out) and Mac memory. Make it as big as you like: what fits is shown, the rest of the sessions as "+N more". Each part can be switched off.

## Quick start

Requires macOS 15 (Sequoia) or newer; on macOS 26 (Tahoe) the desktop card has the Liquid Glass look. Plan limits need [Claude Code](https://claude.com/claude-code) installed and logged in.

### Let Claude install it

Paste this into Claude Code (or another AI assistant that can run commands on your Mac):

> Install the Claude usage widget from https://github.com/jandolecekk/claude-usage-widget by following `.claude/skills/install-widget/SKILL.md` in that repository.

It clones the repo, asks whether to open the widget at login, builds and installs it, fixes what it can and checks that it works. Building needs Apple's Command Line Tools (no full Xcode); if they are missing, it asks you to install them. Already have the repo open in Claude Code? Type `/install-widget`. To update later, ask the same way with *Update* instead of *Install*.

### Build from source

```sh
git clone https://github.com/jandolecekk/claude-usage-widget.git
cd claude-usage-widget
./install.sh --open-at-login
```

`install.sh` checks macOS and the Swift toolchain (missing? `xcode-select --install`; full Xcode is not needed), builds the app, installs it as `~/Applications/ClaudeUsage.app`, removes the LaunchAgent of older versions, checks the Claude Code login and starts the app. Drop `--open-at-login` if you don't want it at login; you can switch it later in the panel's settings (the gear).

| | |
|---|---|
| Update | `git pull && ./install.sh` (settings and Open at login are kept), or ask Claude to update the widget |
| Uninstall | `./install.sh --uninstall` |
| Install elsewhere | `./install.sh --dest ~/Tools` |
| Run from the repo folder | `./build.sh && open ClaudeUsage.app` |

### Or download the app

No developer tools needed. The download runs on macOS 15 or newer and is built for Apple silicon; on an Intel Mac, [build it from source](#build-from-source).

1. From the [latest release](https://github.com/jandolecekk/claude-usage-widget/releases/latest), download `ClaudeUsage-<version>.zip` and double-click it to unzip.
2. Move `ClaudeUsage.app` to `Applications` in your home folder (`~/Applications`; Finder → Go → Home, create the folder if it isn't there).
3. Open it. The first time, macOS blocks it (see below). Once it runs, look for ✳ in the menu bar and the [desktop card](#using-it) on your desktop; *Open at login* is a switch in the settings (the gear in the panel). Not logged in to Claude Code yet? The panel tells you how, with an *Open Terminal* button.

**Why macOS blocks it the first time.** The app is signed, but not notarized by Apple (that needs a paid Apple developer account), so on first launch macOS says it can't verify that the app is free of malware. To open it anyway:

- Click **Done**, open **System Settings → Privacy & Security**, scroll down to *Security*, click **Open Anyway** next to the message about ClaudeUsage and confirm with your password or Touch ID. From then on it opens normally. (Right-click → *Open* used to skip this check; since macOS 15 it no longer does.)
- Or in Terminal, before opening it:

  ```sh
  xattr -dr com.apple.quarantine ~/Applications/ClaudeUsage.app
  ```

  macOS marks every file downloaded from the internet as "quarantined" and checks only marked apps. This removes the mark from this one app, so it opens like an app you built yourself. Only do this for apps you trust.

Want to check the download first? Put the `.sha256` file from the release next to the zip and run `shasum -a 256 -c ClaudeUsage-<version>.zip.sha256` in that folder; it prints `OK`. The zip is built from the tagged source by [a GitHub Actions workflow](.github/workflows/release.yml), so you can see exactly what went into it.

To update, quit the widget, download the new zip and replace the app (macOS may ask once more for the new copy). Settings and *Open at login* are kept.

Quit with the power button in the panel (desktop mode: right-click → *Quit widget*).

> **The icon is missing from the menu bar?** On a MacBook with a notch, macOS may hide it; see [Notes](#notes).

## Using it

- **Panel**: click the ✳ icon or press **⌃⌥U**. Header buttons: refresh, settings, notifications on/off, language (🌐), quit.
- **Reading the weekly limit**: the ring is what you used, the red line under it (if any) is when it runs out at the pace of the last 24 hours, and *≈ 13% a day to last* is what is left divided by the days to the reset (62 % left, 4.6 days → about 13 % a day). It is amber when the last 24 hours used more than that, which is the same pace that makes the forecast say the limit runs out early. In the last day before the reset it says what is left instead, e.g. *62% left until reset*. The desktop card shows it at medium and large size as *≈ 13% a day*.
- **Settings** (the gear, or right-click → *Settings…*):
  - *Menu bar*: the session limit, the weekly limit, both (`27 · 38%`) or just the icon, and the number of working sessions (●2) on or off. The preview above shows what you'll get. Warnings (▲ memory, ⚠︎ limit) show in every mode.
  - *Panel*: the sections under the limit rings, in the order the panel shows them. Drag a row by its ☰ handle to move it (or right-click it → *Move up*, *Move down*, *Move to top*, *Move to bottom*) and switch off what you don't need: week progress, limits per model, Claude Code today, projects and models, tips, sessions, Mac memory. The rings always stay on top.
  - *Notifications*: each kind on or off, the limit warnings, when a finished session counts, quiet hours and a test notification ([details](#notifications)).
  - *Desktop card*: the card on or off, its size (small, medium, large, or whatever you dragged it to) and which parts it shows: plan limits, Claude Code sessions, Mac memory.
  - *General*: the ⌃⌥U shortcut, the terminal for *Open in Terminal* (Terminal, iTerm, Ghostty, Warp or WezTerm, whichever are installed), the update check, open at login, the language (System or any translation).
  - *Default look* (bottom left, shown once you change something) puts the menu bar and the sections back as they were after install.

  <img src="docs/settings.png" alt="The settings page: a menu bar preview with Session / Week / Both / Icon, the panel sections with drag handles and switches, the notifications, the desktop card's size and parts, and the general switches" width="436">
- **Desktop card**: on by default, medium size, all three parts. Drag it where you want it and drag its bottom-right corner to resize it; position and size are remembered. The content follows the size: a small card shows the rings and the top sessions, from 400 pt wide the sessions get their own column, and memory joins when there is room. Right-click it to pick a size (small, medium, large), switch a part on or off, open Activity Monitor or hide the card. Turn it on or off with *Desktop card* at the bottom of *Mac memory* in the panel or in the settings. It shows what the panel already has, so it costs nothing extra.

  <img src="docs/desktop-card.png" alt="The desktop card at medium size: session and weekly limit rings with forecasts and Mac memory on the left, four Claude Code sessions with context bars on the right (one at 74 % highlighted)" width="512">
- **Usage · 7 days**: switch between *Projects* and *Models*. Shares are of all tokens, cache included, like the numbers above it; the five largest are shown, the rest as *other*.
- **Right-click the panel**: refresh, settings, language, turn the ⌃⌥U shortcut off or on, open at login, update check on or off, the version, quit.
- Plan limits refresh every 5 minutes, right after the Mac wakes and when you open the panel (at most once in 45 s), sessions and memory every 10 seconds.

## Claude Code status line

The same numbers can sit under Claude Code's prompt. Add this to `~/.claude/settings.json` (keep the rest of the file; if you already have a `statusLine`, this replaces it):

```json
"statusLine": {
  "type": "command",
  "command": "~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --statusline"
}
```

Claude Code then shows a line like this after each message:

```
Opus 5.6 · ctx 42% · 5h 27% · week 38%
Opus 5.6 · ctx 74% → /session-handoff · 5h 81% ↘ runs out 17:05 · week 75% ↘ runs out Sun 23:00
```

- **Model** and **context fill** come from what Claude Code passes to the command (or the session's transcript when it passes no context size). Blue below the first context warning, amber from it, red from the second (70 % and 85 % by default, the same settings as the panel). Past the first warning it names your handoff skill when one is installed; past the second, without one, `/compact`.
- **5h** and **week** are the plan limits in the panel's colours (amber from 70 %, red from 90 %), with *runs out …* when the current pace uses a limit up before its reset. A per-model weekly limit joins at 70 %.
- **It reads the widget's cache and never calls the API.** The running widget writes `~/Library/Application Support/ClaudeUsage/limits.json` after each fetch (every 5 minutes); the status line only reads that file and takes about 15 ms. So **the widget must be running**: without it the line says `limits ? (start ClaudeUsage)`, and limits older than 15 minutes show dim with their age (`· 31 min old`). A limit whose window has reset since then shows `?`.
- `--no-color` (or the `NO_COLOR` environment variable) prints it without colours. The language follows the widget's language setting.

## More details

<details>
<summary><b>Command-line options</b></summary>

<br>

- `--desktop`: the whole panel as a floating glass card on the desktop instead of the menu bar icon. Drag to move; the position is remembered.
- `--dump`: print what the widget sees to the terminal, for debugging: sessions, Claude Code usage, memory, *Open at login*, the shortcut, each plan limit with its forecast and daily budget (or the error), and the age of the limits cache `--statusline` reads.
- `--statusline`: one line for Claude Code's status line, from the JSON Claude Code pipes in and the limits the running widget cached; `--no-color` for plain text ([details](#claude-code-status-line)).
- `--version`: print the version.
- `--strings [code]`: the English texts the app shows, one a line; with a language code, that language's translation file with `""` where a text is missing ([translating](Localizations/README.md)).
- `--check-translations [folder]`: check the translation files (missing, unused or empty texts, placeholders, plural forms); exits 1 on a problem.
- `--open-at-login on|off|status`: the panel's *Open at login* switch, for scripts. Exits 2 when macOS wants approval in Login Items.
- `--demo`: the panel and the desktop card with made-up data, for screenshots. Nothing is read from your Mac or sent anywhere, and refresh does nothing. Its settings live in their own `com.jandolecek.claude-usage.demo` domain, so the demo never changes the installed app's settings, card position or Login Items entry. Add `--lang <code>` (e.g. `--lang cs`, or `--en`) for a language this run only; the saved one stays.

```sh
~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --dump
```

</details>

<details id="where-the-data-comes-from">
<summary><b>Where the data comes from</b></summary>

<br>

Everything stays on your Mac. The widget makes two kinds of network request: the plan limits call to `api.anthropic.com`, and once a day the update check to GitHub (below), which sends nothing about you or your Mac.

- **Plan limits**: `api.anthropic.com/api/oauth/usage`, the undocumented endpoint that `/usage` in Claude Code uses. The OAuth token is read from the Keychain item `Claude Code-credentials` via `/usr/bin/security`; the widget never stores it.
  - The access token lives about 8 hours and only the Claude Code CLI renews it. When it is about to expire or the API rejects it, the widget runs `claude auth status` in the background (with the desktop app's token removed from the environment) and tries again.
  - The login itself lasts about a month (`loginExpiresAt` in `claude auth status`). After that the panel says so: run `claude` in Terminal and `/login`. The Claude desktop app passes its own token to its sessions and never updates the Keychain item, so using only the desktop app doesn't keep this login alive.
  - On a rate limit (HTTP 429) the widget waits for the time the API asks for (5 minutes if it doesn't say), refresh clicks included, and the panel says when it tries again.
- **Limit history** (for the weekly forecast and chart): `~/Library/Application Support/ClaudeUsage/limit-history.json`, a sample when a value changes or every 30 minutes, 8 days kept.
- **Limits cache** (for `--statusline`): `~/Library/Application Support/ClaudeUsage/limits.json`, the last fetched limits (percents, reset times, forecasts and the plan name; no token), rewritten after each fetch.
- **Usage stats**: local Claude Code logs in `~/.claude/projects/**/*.jsonl`. Each refresh reads only the lines added since the last one. A project is the folder Claude Code was started in (its `cwd` in the log); `<repo>/.claude/worktrees/*` counts as `<repo>`, and when two projects share a folder name the parent folder is added. What has been read is kept in `~/Library/Application Support/ClaudeUsage/log-scan-cache.plist` (the same session ids, models, token counts and project folders as the logs, 7 days), so a launch takes a fraction of a second instead of reading the whole week again; delete the file to start over.
- **Handoffs**: `<session folder>/.claude/handoffs/*.md` of the open sessions (last 7 days). The session transcripts in `~/.claude/projects/` are searched for the file name: the first session that mentions its path wrote it, and the first other session that names it in a prompt or opens it with a tool picked it up (a listing of the folder doesn't count). Each transcript is searched once, then only what was added. A handoff skill is a skill whose folder name contains `handoff`, in `<session folder>/.claude/skills/` or `~/.claude/skills/`.
- **Sessions**: `~/.claude/sessions/<pid>.json` (live PIDs only); subagents from `~/.claude/projects/<cwd>/<session>/subagents/*.jsonl` and `.meta.json`.
- **Context window**: not stored in the logs. When `modelSettings.<model>.autoCompactWindow` is set in `~/.claude/settings.json`, the widget uses it; otherwise it assumes 1M tokens for the 5.x models (auto-compact was observed at 976k) and 200k for Haiku 4.5 and older; see `contextLimit(for:)`. Cache TTL is 1 h when `usage.cache_creation.ephemeral_1h_input_tokens` is present, otherwise 5 min.
- **Memory**: totals computed the way Activity Monitor does (app = internal − purgeable, wired, compressor pages), swap from `vm.swapusage`, pressure from `kern.memorystatus_vm_pressure_level`. Per process it uses `ri_phys_footprint` (Activity Monitor's *Memory* column), grouped by the owning `.app`. Claude Code = every `claude` process plus everything it spawned (MCP servers, shells, dev servers). Root processes can't be read.
- **Updates**: once a day `api.github.com/repos/jandolecekk/claude-usage-widget/releases/latest` (public, no token). When a newer release is out, the panel shows a note with a link to what's new. Turn it off in the settings or the right-click menu.
- **Settings** (language, notifications and their thresholds and quiet hours, shortcut, terminal, update check, menu bar contents, section order and hidden sections, panel position, desktop card): the `com.jandolecek.claude-usage` defaults domain. Limits you used up wait there (`usedUpLimits`) until they are back. `--demo` uses `com.jandolecek.claude-usage.demo` instead.
- **Diagnostics**: `~/Library/Logs/ClaudeUsage/widget.log` and the macOS unified log, subsystem `com.jandolecek.claude-usage` (see [Notes](#notes)); both stay on your Mac.

</details>

<details id="notifications">
<summary><b>Notifications</b></summary>

<br>

- Session or weekly limit at ≥ 80 % and ≥ 95 % (once per reset window; both thresholds can be changed, the second turned off).
- A limit you used up (100 %) is back after its reset: session, weekly or per-model. The widget checks right after the reset time, so it comes within a minute while the Mac is awake.
- A weekly limit would run out within 2 days, before its reset, at the current pace (once per week).
- A session goes from working to waiting after working for at least 2 minutes (1–30 in the settings), with how long it took (short replies you are watching stay quiet).
- Session context at ≥ 70 % and ≥ 85 % (both can be changed; once each, and again after `/compact` or auto-compact shrinks it and it fills up again). With a handoff skill installed it recommends a handoff and has a *Copy /session-handoff* button; otherwise it suggests `/compact` or a new session.
- A session wrote a handoff that no other session has picked up yet, with *Copy the prompt* to continue from it.
- Critical memory pressure (at most once an hour).

Each kind can be turned off in the settings (*Notifications*), all of them with the bell in the panel header. **Quiet hours** (off by default, e.g. 22:00–8:00) hold everything back; a warning that still applies when they end comes then, one-off events (a finished session, a limit that is back) are dropped. *Send a test notification* checks that macOS lets them through; if macOS blocks them, the card says so and *Allow* opens System Settings → Notifications.

</details>

<details id="handoffs">
<summary><b>Handoffs</b></summary>

<br>

A long session slows down and costs more as its context fills up, and auto-compact keeps only a summary. A *handoff* writes down the state of the work (what is done, decisions, next steps, files) so a fresh session can carry on without losing anything. The widget works with any handoff skill that saves to `.claude/handoffs/` in the project, for example [`session-handoff`](https://github.com/softaworks/agent-toolkit/tree/main/skills/session-handoff) from softaworks/agent-toolkit (MIT); put its folder in `~/.claude/skills/`.

1. **Context fills up.** At the first context warning (70 % by default) the session row says *Hand off after this step*, at the second *Time to hand off*, with a button that copies `/session-handoff` (the name of the skill you have). The notification has the same button.
2. **The handoff is written.** While the skill is still filling in its template the row says *Writing the handoff…*; once no placeholders are left and the file has been unchanged for 45 s, it shows *Handoff ready*, and a notification says so. For a session in a terminal, *New session* opens Terminal or iTerm in the same folder with `claude` and a prompt to continue from the handoff (other terminals open in the folder, with the command on the clipboard). For a session in the Claude app, *Copy the prompt* copies it to paste into a new session.
3. **The chain.** The new session shows *Continues “…”* and the old one *Handed off to “…”*, so you can tell which session carries on which. Hover over the line for the handoff's title and file.

Without a handoff skill the widget recommends `/compact` or a new session instead, and the rest stays out of the way.

</details>

<details id="notes">
<summary><b>Notes</b></summary>

<br>

- **The icon is missing from the menu bar?** On a MacBook with a notch, macOS hides status items that don't fit to the right of the notch, without any warning. The widget asks for a slot near the clock (`NSStatusItem Preferred Position ClaudeUsage` in `com.jandolecek.claude-usage`); ⌘-drag the icon to move it. If it is still hidden, make room by turning off other menu bar items (System Settings → Menu Bar) or by shortening wide ones.
- **Several displays**: the panel opens under the icon you clicked and is sized to that screen; it scrolls when it is taller. On macOS 26 the status item's own window reports a position on no screen, so the panel hangs from a small invisible window placed where the icon was clicked; ⌃⌥U opens it where you last clicked the icon.
- **Open at login** points to the app where it is now. Moved or reinstalled it elsewhere? Turn the switch off and on again (or run `./install.sh --open-at-login`). macOS keeps the setting per bundle ID, so `--uninstall` of any copy turns it off for all copies; the widget remembers your choice and puts the login item back the next time it starts.
- **⌃⌥U does nothing?** Another app may own the combination; the settings and the right-click menu then say so.
- **The panel doesn't open or the widget stops responding?** The widget writes what it does to `~/Library/Logs/ClaudeUsage/widget.log`: the screens at start and when they change, each click and ⌃⌥U with the panel's state, where the panel opened and whether it really appeared (if it didn't, it is opened once more under the menu bar), a panel stuck half-closed, every limits fetch or its error, and any moment the app stopped responding for 2 s or more. Read the end of it:

  ```sh
  tail -50 ~/Library/Logs/ClaudeUsage/widget.log
  ```

  The same lines go to the macOS unified log (subsystem `com.jandolecek.claude-usage`), but `log show` often needs a permission that apps and Terminal don't have. No tokens or session names are logged; the file is kept under 1 MB (`widget.log` + `widget.old.log`). If the widget is frozen, `pkill -f ClaudeUsage.app/Contents/MacOS/ClaudeUsage` and `open ~/Applications/ClaudeUsage.app` restart it.

</details>

<details>
<summary><b>Project layout</b></summary>

<br>

| File | What it is |
|---|---|
| `ClaudeUsageWidget.swift` | The whole app (SwiftUI + AppKit), one file |
| `build.sh` | Compiles it with `swiftc` for macOS 15 and newer into an ad-hoc signed `ClaudeUsage.app` (notifications need an app bundle) |
| `install.sh` | Builds, installs to `~/Applications`, starts; `--uninstall` |
| `Localizations/<code>.json` | One translation each (`cs.json`, `de.json`, `fr.json`, `es.json`, `pt-BR.json`, `it.json`), keyed by the English text; how to add one: [Localizations/README.md](Localizations/README.md) |
| `.claude/skills/install-widget/SKILL.md` | Install instructions for Claude and other AI assistants |
| `.github/workflows/build.yml` | CI on every pull request: build, `--version`, the translation check, `--dump`, demo, `install.sh`, skill and a check for personal paths on macOS 26, then `--version`, the translation check, `--dump` and demo of the same build on macOS 15 |
| `.github/workflows/release.yml` | On a release: builds the app (macOS 15+, Apple silicon) and attaches `ClaudeUsage-<version>.zip` and its `.sha256` |
| `.github/workflows/retry-on-missing-runner.yml` | Re-runs a Build or Release run (up to 3 times) when GitHub had no macOS runner for it, so a busy runner pool doesn't fail a build |
| `CHANGELOG.md` | What changed in each version |

`@State` doesn't compile without Xcode (the macro plugin is missing), so UI state lives in `UsageStore`.

</details>

---

⭐ **If the widget helps you, give the repo a star** — it helps other Claude users find it.

## Updates

The panel tells you when a new version is out (checked once a day). Installed from the download? Get the new zip from the [latest release](https://github.com/jandolecekk/claude-usage-widget/releases/latest) and replace the app. Built from source? Run `git pull && ./install.sh` in the repository folder, or ask Claude:

> Update the Claude usage widget from https://github.com/jandolecekk/claude-usage-widget by following `.claude/skills/install-widget/SKILL.md` in that repository.

See [CHANGELOG.md](CHANGELOG.md) for what changed. Releasing a version: bump `appVersion` in `ClaudeUsageWidget.swift`, add it to the changelog, then tag `vX.Y.Z` and publish a GitHub release. The [release workflow](.github/workflows/release.yml) checks that the tag matches `appVersion` and attaches the zip.

## Roadmap

What's planned and where help is welcome lives in the [issues](https://github.com/jandolecekk/claude-usage-widget/issues):

- [Planned features](https://github.com/jandolecekk/claude-usage-widget/issues?q=is%3Aissue+is%3Aopen+label%3Aroadmap): what's coming next.
- [Translations](https://github.com/jandolecekk/claude-usage-widget/issues?q=is%3Aissue+is%3Aopen+label%3Atranslation): new languages and fixes to the current ones ([how to add a language](Localizations/README.md)).
- [Good first issues](https://github.com/jandolecekk/claude-usage-widget/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22): small things to start with.

What's already done is in the [CHANGELOG](CHANGELOG.md) and the [releases](https://github.com/jandolecekk/claude-usage-widget/releases). Found a bug or have an idea? [Open an issue](https://github.com/jandolecekk/claude-usage-widget/issues/new/choose).

## License

[MIT](LICENSE)
