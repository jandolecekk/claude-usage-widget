---
name: install-widget
description: Install, update or uninstall the Claude usage menu bar widget on this Mac (build from source, put it in ~/Applications, start it, optionally open it at login, check the Claude Code login). Use when someone asks to install, set up, update, upgrade, reinstall or remove the Claude usage widget, or the widget says a new version is available.
---

# Install the Claude usage widget

You are setting up a small macOS menu bar app that shows Claude plan limits, Claude Code sessions and Mac memory. Everything runs locally; nothing needs `sudo`.

This skill builds the app from source, which keeps updates to `git pull && ./install.sh`. Each GitHub release also has a ready-built `ClaudeUsage-<version>.zip` for people who don't want developer tools; it is meant to be downloaded and opened by the user (README → *Or download the app*), so offer it only where a step below says so.

## 1. Get the code

- If the current folder has `install.sh` and `ClaudeUsageWidget.swift`, you are in the repository: run `git pull --ff-only` to update it.
- Otherwise clone it: `git clone https://github.com/jandolecekk/claude-usage-widget.git ~/claude-usage-widget` and work in that folder. If that folder already exists, `git pull --ff-only` in it instead.
- If `git` doesn't run (macOS offers to install the command line developer tools, or it prints `No developer tools were found` or `xcrun: error: invalid active developer path`), the Mac has no working developer tools yet. The build needs them too: ask the user to run `xcode-select --install` and finish the dialog it opens (you can't click it for them), then clone again. If they'd rather not, see the `The Swift toolchain is missing` row in step 4.

## 2. Ask one question

Ask the user whether the widget should open at login (recommended: yes). Don't ask anything else unless a step below fails.

## 3. Run the installer

```sh
./install.sh --open-at-login   # or ./install.sh if they said no
```

It checks macOS and Swift, builds, quits any running copy of the widget (also one started from a repository folder or with `--demo`), installs `~/Applications/ClaudeUsage.app` (replacing an older copy and keeping Open at login on if it was), removes an old LaunchAgent, turns on Open at login, checks the Claude Code login and starts the app. The `Installed …` line names the version. Lines start with ✓ (done), ! (needs the user) or ✗ (stopped).

## 4. If something fails

| Output | What to do |
|---|---|
| `macOS 15 (Sequoia) or newer is needed` | Stop. Tell the user the widget needs macOS 15 or newer; nothing was installed. |
| `The Swift toolchain is missing` | Ask the user to run `xcode-select --install` and finish the dialog it opens (you can't click it for them), then run `./install.sh` again. If they'd rather not install the tools, point them to the zip on https://github.com/jandolecekk/claude-usage-widget/releases/latest and the README's *Download the app* steps (Apple silicon only; macOS asks once to allow it in Privacy & Security). |
| `Build failed` | Run `./build.sh` to see the compiler error and report it; don't edit the source to make it build. |
| The widget runs but its panel doesn't open, or it stops responding | Read its log with `tail -80 ~/Library/Logs/ClaudeUsage/widget.log` and report what it says (stalls, a stuck panel, a panel that did not appear, fetch errors, screen changes). Versions before 1.2.0 log only to the unified log: `/usr/bin/log show --last 2h --info --predicate 'subsystem == "com.jandolecek.claude-usage"'`, which may fail with "Operation not permitted". Restart it with `pkill -f ClaudeUsage.app/Contents/MacOS/ClaudeUsage && open ~/Applications/ClaudeUsage.app`. |
| `needs approval in System Settings → Login Items` | Tell the user to allow **ClaudeUsage** in System Settings → General → Login Items. |
| `No Claude Code login found` / `Claude Code isn't installed` | The widget runs, but plan limits need Claude Code: install it, run `claude` in Terminal and `/login`. |

## 5. Check that it works

```sh
~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --version
~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --dump
```

`--version` prints `Claude usage widget X.Y.Z`. In the dump expect `limit session …%` lines (plan limits), a `today … tok` line, `7 days by project:` and `7 days by model:` lines, `open at login: on` if it was turned on, and `latest release X.Y.Z: up to date`. A `limits ERROR:` line says what is missing (usually the Claude Code login). Also check it is running: `pgrep -fl ClaudeUsage.app`.

Then tell the user, briefly:
- the ✳ icon with the session limit in % is in the menu bar; click it for the panel;
- on a MacBook with a notch macOS can hide the icon when the menu bar is full: ⌘-drag icons or remove some in System Settings → Menu Bar;
- the language follows the system when the widget has it, else English; the globe menu in the panel header (or Settings → General) picks another;
- a glass card on the desktop shows the limits, sessions and memory: drag it anywhere, drag its bottom-right corner to resize it, right-click it for a size preset, to switch parts or to hide it (settings → *Desktop card*);
- the gear in the panel header opens the settings: what the menu bar shows (session %, weekly %, both or just the icon), the panel's sections (drag into any order, switch off), which notifications to get (with quiet hours and a test button) and the terminal for *Open in Terminal*.

## Claude Code status line (only when the user asks)

The widget can also feed Claude Code's status line (`--statusline`: model, context fill, session and weekly limits). Don't offer it during an install and don't change any settings unasked; set it up only when the user asks for it.

1. Read `~/.claude/settings.json`. If it already has a `statusLine`, show it and ask before replacing it.
2. Add (or replace) only this key, keeping everything else in the file as it is:
   ```json
   "statusLine": { "type": "command", "command": "~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --statusline" }
   ```
3. Check it: `echo '{"model":{"display_name":"Opus 5.6"},"context_window":{"used_percentage":42}}' | ~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --statusline --no-color` prints a line like `Opus 5.6 · ctx 42% · 5h 27% · week 38%`. `limits ? (start ClaudeUsage)` means the widget isn't running or hasn't fetched yet (version 1.8.0 or newer writes the cache the line reads).
4. Tell the user it shows after their next message, and that it reads the running widget's cache, so the widget has to keep running.

## Update and uninstall

The panel shows a "New version" note when a newer release is out; `--dump` says the same (`latest release X.Y.Z: update available`). When the user asks to update:

1. In the repository folder (see step 1 for where it is): `git pull --ff-only`. If it refuses because of local changes, show them `git status` and ask before touching anything.
2. `./install.sh` (it keeps Open at login as it was and keeps all settings).
3. Check with `--version` that the new version is installed and with `--dump` that it works; mention what is new from `CHANGELOG.md`.
   The first launch and `--dump` after updating from a version before 1.2.0 read the last 7 days of Claude Code logs once more, which can take 10–20 s; the Claude Code numbers in the panel fill in when it is done.

Uninstall: `./install.sh --uninstall` (quits it, turns off Open at login, deletes the app; settings stay in the `com.jandolecek.claude-usage` defaults domain).

## Rules

- Never print or copy the Claude Code token; the widget reads it from the Keychain itself.
- Don't use `sudo`, and don't change system settings beyond Open at login.
