---
name: install-widget
description: Install, update or uninstall the Claude usage menu bar widget on this Mac (build from source, put it in ~/Applications, start it, optionally open it at login, check the Claude Code login). Use when someone asks to install, set up, update, upgrade, reinstall or remove the Claude usage widget, or the widget says a new version is available.
---

# Install the Claude usage widget

You are setting up a small macOS menu bar app that shows Claude plan limits, Claude Code sessions and Mac memory. Everything runs locally; nothing needs `sudo`.

## 1. Get the code

- If the current folder has `install.sh` and `ClaudeUsageWidget.swift`, you are in the repository: run `git pull --ff-only` to update it.
- Otherwise clone it: `git clone https://github.com/jandolecekk/claude-usage-widget.git ~/claude-usage-widget` and work in that folder. If that folder already exists, `git pull --ff-only` in it instead.

## 2. Ask one question

Ask the user whether the widget should open at login (recommended: yes). Don't ask anything else unless a step below fails.

## 3. Run the installer

```sh
./install.sh --open-at-login   # or ./install.sh if they said no
```

It checks macOS and Swift, builds, installs `~/Applications/ClaudeUsage.app` (replacing an older copy and keeping Open at login on if it was), removes an old LaunchAgent, turns on Open at login, checks the Claude Code login and starts the app. The `Installed …` line names the version. Lines start with ✓ (done), ! (needs the user) or ✗ (stopped).

## 4. If something fails

| Output | What to do |
|---|---|
| `macOS 26 (Tahoe) or newer is needed` | Stop. Tell the user the widget needs macOS 26; nothing was installed. |
| `The Swift toolchain is missing` | Ask the user to run `xcode-select --install` and finish the dialog it opens (you can't click it for them), then run `./install.sh` again. |
| `Build failed` | Run `./build.sh` to see the compiler error and report it; don't edit the source to make it build. |
| The widget runs but its panel doesn't open, or it stops responding | Read its log: `/usr/bin/log show --last 2h --info --predicate 'subsystem == "com.jandolecek.claude-usage"'` (use the full path: in zsh `log` is a built-in) and report what it says (stalls, a stuck panel, fetch errors). Restart it with `pkill -f ClaudeUsage.app/Contents/MacOS/ClaudeUsage && open ~/Applications/ClaudeUsage.app`. |
| `needs approval in System Settings → Login Items` | Tell the user to allow **ClaudeUsage** in System Settings → General → Login Items. |
| `No Claude Code login found` / `Claude Code isn't installed` | The widget runs, but plan limits need Claude Code: install it, run `claude` in Terminal and `/login`. |

## 5. Check that it works

```sh
~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --version
~/Applications/ClaudeUsage.app/Contents/MacOS/ClaudeUsage --dump
```

`--version` prints `Claude usage widget X.Y.Z`. In the dump expect `limit session …%` lines (plan limits), a `today … tok` line, `open at login: on` if it was turned on, and `latest release X.Y.Z: up to date`. A `limits ERROR:` line says what is missing (usually the Claude Code login). Also check it is running: `pgrep -fl ClaudeUsage.app`.

Then tell the user, briefly:
- the ✳ icon with the session limit in % is in the menu bar; click it for the panel;
- on a MacBook with a notch macOS can hide the icon when the menu bar is full: ⌘-drag icons or remove some in System Settings → Menu Bar;
- the language follows the system (CZ / EN button in the panel).

## Update and uninstall

The panel shows a "New version" note when a newer release is out; `--dump` says the same (`latest release X.Y.Z: update available`). When the user asks to update:

1. In the repository folder (see step 1 for where it is): `git pull --ff-only`. If it refuses because of local changes, show them `git status` and ask before touching anything.
2. `./install.sh` (it keeps Open at login as it was and keeps all settings).
3. Check with `--version` that the new version is installed and with `--dump` that it works; mention what is new from `CHANGELOG.md`.

Uninstall: `./install.sh --uninstall` (quits it, turns off Open at login, deletes the app; settings stay in the `com.jandolecek.claude-usage` defaults domain).

## Rules

- Never print or copy the Claude Code token; the widget reads it from the Keychain itself.
- Don't use `sudo`, and don't change system settings beyond Open at login.
