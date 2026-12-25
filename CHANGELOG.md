# Changelog

The version lives in `appVersion` at the top of `ClaudeUsageWidget.swift`; `build.sh` copies it into the app. Releases are tagged `vX.Y.Z` on GitHub, and the widget checks once a day whether a newer one is out.

## 1.9.7 — 2026-12-25

### Changed
- **Much less work in the background with many sessions open.** For the context fill the widget read up to 1 MB of every open session's log every 10 seconds, also when nothing had changed. It now reads only logs that changed, and usually just their last 64 KB.

### Fixed
- A session's context could disappear until the next reply when the part of the log being read began in the middle of an accented letter or an emoji.

## 1.9.6 — 2026-12-25

### Fixed
- **The desktop card is readable in light mode.** On macOS 26 with the light appearance the glass turned white under the card's white text. The card now always uses dark glass, on any wallpaper (#58); so does the `--desktop` panel.
- **Readable text under the rings on the medium desktop card.** The memory chart squeezed the reset, forecast and budget lines to about 6.5 pt in every language. They are back at their normal size, or a little smaller where the text is long.
- **A forecast is no longer cut off** on the desktop card, e.g. in Spanish with 12-hour times. When *runs out Mon 9:14 PM* doesn't fit even a little smaller, the card shows the warning sign and *Mon 9:14 PM*; the tooltip and VoiceOver have the whole sentence.
- The small desktop card shows two sessions also when one of them is highlighted, instead of one and an empty space.
- A subagent's number of tool calls could be a few short: log lines with certain special characters were skipped.

### Changed
- **Less work while subagents run.** The widget read a running subagent's whole log again every 10 seconds, and long ones reach tens of MB. It now reads only what was added since the last look.

## 1.9.5 — 2026-12-24

### Fixed
- **The whole panel changes language at once.** After a language change the lines under the limit rings, the week chart, today's numbers and parts of the desktop card could stay in the old language until their numbers changed. The panel and the desktop card are now redrawn as a whole.
- **Notification buttons follow the language.** After you changed the widget's language, the buttons on notifications (*Show the session*, *Copy …*) could stay in the language the widget had started in until its next launch. They now change with the language.
- **The virtual machine in the memory list** (*Virtual machine (Claude Cowork)*) kept the old language for up to 10 seconds after a language change.
- **Error messages follow the language.** An error about the limits (in the panel, on the desktop card and in the menu bar tooltip) was kept as finished text and could stay in the old language. Changing the language also no longer asks the API for the limits again.
- An unexpected answer from the limits API is a translated sentence instead of `API HTTP 500`.
- When macOS refuses to change *Open at login*, the settings say so in your language; the system's own message goes to the log.
- Bits that were always English can be translated: the cache time in the context tooltip, the handoff tooltip, *tok* in a session row, a subagent without a description, and the minutes in the notification settings.
- **Percentages are written the way your language writes them** everywhere, also in the menu bar and the status line: `42%` in English, Italian and Portuguese, `42 %` in Czech, German, Spanish and French. Some places had it the other way round.
- **Numbers use the decimal separator of your language and region** (`21,0 GB`, `84,3M`), and French shows memory in *Go* and *Mo*.
- A billion tokens is no longer `1.2B` in languages where that reads as something else: *1,2 mld.*, *1,2 Mrd.*, *1,2 mil M*, *1,2 Md*, *1,2 bi*.
- **Reset times and quiet hours follow your region's clock.** They were always in 24 hours (*Tue 18:55*) while other times in the panel already used 12 hours where that is usual. The clock in the menu bar preview follows the chosen language too.
- The short session count (*4 · 1 active*) picked the plural by the wrong number, e.g. *4 · 5 aktivní* instead of *aktivních* in Czech.
- *1 replies* and *1 sessions* under today's numbers now use the singular, in every language.
- *1 tools* in a subagent's row is now *1 tool* in English and *1 Tool* in German.
- A session with an open question or permission dialog showed the raw status `waiting` in every language; it now says *waiting for you*, translated.
- With `--lang <code>` the language menu did nothing. Choosing a language in the app now switches it as usual.
- Czech: four texts that said something else than the English ones, e.g. *Nová session ho najde v panelu* for "Start the new session from the panel".
- Czech grammar: *tlak kritické*, *v čt 23:58*, *Otevřít v Terminál* and a forecast without a verb.
- Czech: *menu bar* and *output* were left in English, notifications had two names, and the Login Items page now has the name macOS gives it.
- German and Spanish said that an ended login had expired.
- **Texts cut off with "…"**: *Time to hand off* next to the copy button (every language but German), *Hand off after this step* and *lasts at this pace* in Czech, and a subagent's name in Portuguese.
- The desktop card cut a session's status off (*waiting 1 h…*, *wo…*). Without room for the words it now shows just the waiting time, or lets the coloured dot say it.
- An error on the desktop card was cut to one line; it now wraps.

## 1.9.4 — 2026-12-24

### Fixed
- **The panel could close itself right after opening.** When the widget thought the panel hadn't appeared, it closed it and opened it again too fast for macOS, which left no panel at all. It now waits until the close is done, looks twice before it steps in, and quick clicks on the icon no longer set it off. The log also says which screen the panel was on.

## 1.9.3 — 2026-12-24

### Fixed
- **Context of Haiku 5.5 sessions.** The widget counts Haiku 5.5's context window as 1M tokens instead of 200k, so its sessions no longer look five times fuller than they are and don't warn too early. Haiku 4.5 and older stay at 200k.

### Changed
- The demo and the examples show Opus 5.6 and Sonnet 5.6. The widget itself needed no change for them.

## 1.9.2 — 2026-12-19

### Changed
- **Fresh limits when you look.** Opening the panel fetches the plan limits again, unless a fetch began less than 45 s ago or is still running, so they're no longer up to 5 minutes old (#50). A rate limit from the API is still waited out.
- **Terminal names in your language.** The terminal picker in the settings and the *Open in …* button use the terminal app's own name in the widget's language, e.g. *Terminál* in Czech (#56). This needs macOS 15.4 or newer; before that, and for terminals without translated names, the English name stays.

### Fixed
- The subagent count in a session row (`1/3 ag.`) is translated (#55).
- French and Portuguese use the plural for a count of 0 (`0 sessions ouvertes`), as the other languages do (#57).

## 1.9.1 — 2026-12-18

### Fixed
- **`--demo` no longer changes your settings.** The demo keeps its settings in a domain of its own, `com.jandolecek.claude-usage.demo`, so changing the language, sections or notifications while trying it leaves the installed app's settings alone. It also doesn't move your desktop card or your menu bar icon, and its *Open at login* switch doesn't touch the installed app's Login Items entry.

## 1.9.0 — 2026-12-18

### New
- **More languages, one file each.** The app is written in English, and every other language is a file `Localizations/<code>.json` keyed by the English text, with plural forms where a language needs them. Czech moved into `cs.json`. Adding a language takes one file and no code: see [Localizations/README.md](Localizations/README.md).
- **Language menu**: the CZ / EN button in the panel header is now a globe menu with every language the app has, and Settings → General → Language a picker with *System* (the default: your system language when the widget has it, else English). The panel's right-click menu has it too. An earlier CZ / EN choice is kept.
- Dates and times follow the chosen language with your region's conventions.
- **German, French, Spanish, Brazilian Portuguese and Italian** translations, alongside English and Czech. They were written with Claude and checked for fit in the panel, settings and desktop card; corrections from native speakers are welcome as pull requests.
- `--lang <code>` runs the app in a language without saving it (`--en` still works). `--strings [code]` prints the texts to translate, or a language's file with the missing ones empty; `--check-translations` checks every file (missing, unused or empty texts, placeholders, plural forms), and CI runs it.

### Changed
- English singulars where they were plural before: "1 system process", "1 session idle … holds".

## 1.8.0 — 2026-12-18

### New
- **Claude Code status line**: `ClaudeUsage --statusline` prints one line for Claude Code's `statusLine` command, e.g. `Opus 5.5 · ctx 42% · 5h 27% · week 38%`. The model and context fill come from the JSON Claude Code pipes in (or the session's transcript), coloured by the context warnings, with your handoff skill named past the first one. The session and weekly limits use the panel's colours and add *runs out …* when the current pace uses them up before the reset; a per-model weekly limit joins at 70 %. `--no-color` (or `NO_COLOR`) prints plain text. Setup in the README under *Claude Code status line*.
- The widget writes the last fetched limits to `~/Library/Application Support/ClaudeUsage/limits.json` after each fetch. `--statusline` reads only that file (about 15 ms, no API call), so it needs the widget running; limits older than 15 minutes show dim with their age, a missing cache shows `limits ?`.
- `--dump` reports the age of that cache.

## 1.7.0 — 2026-12-18

### New
- **Daily budget** for weekly limits: under the weekly ring, how much of the limit you can use a day so it lasts until the reset (what is left divided by the days to the reset, e.g. "≈ 13% a day to last", CZ „≈ 13 % denně do resetu“). Under a day before the reset it says what is left instead ("62% left until reset"). It turns amber when the last 24 hours used more than that, the same pace the forecast uses.
- The per-model weekly bars show their daily budget where the forecast stays quiet; the red "runs out" warning still takes its place when a limit runs out early.
- The desktop card shows the budget under its weekly ring at medium and large size ("≈ 13% a day").
- `--dump` prints the budget next to each weekly limit's forecast.

### Changed
- The session and weekly rings in the panel line up at the top, so a ring with an extra line no longer pushes its neighbour down.

## 1.6.0 — 2026-12-18

### New
- **Runs on macOS 15 (Sequoia)**, not only on macOS 26 (Tahoe). One build runs on both: on macOS 26 the desktop card and the `--desktop` panel keep their Liquid Glass; on macOS 15 they get a dark translucent background with a thin light edge, so the white text stays readable. `install.sh` and the install skill accept macOS 15, and the downloadable zip runs there too.
- CI runs the app built on macOS 26 on a macOS 15 runner as well (`--version`, `--dump` and the demo).

## 1.5.2 — 2026-12-18

### Changed
- Small text is larger and easier to read on the glass: session sub-lines, context bar labels, handoff lines, subagent rows, section titles, the memory legend and the footer in the panel, the reset, forecast and status labels on the desktop card, and the notes in the settings go from 9–9.5 pt to 10 pt, and the faintest of it is less faint. Nothing new gets cut off: the subagent name takes the room the numbers leave, the handoff advice keeps its full `/session-handoff` button, and the sessions header still fits "4 otevřené · 2 aktivní" in Czech.
- The README image shows the top of the panel with the handoff lines next to the desktop card; the settings and desktop card images are re-rendered with the new text.

## 1.5.1 — 2026-12-18

### Fixed
- The limits no longer wait for the log scan. A first launch reads 7 days of Claude Code logs (10–20 s), and the rings said *Loading…* the whole time; the scan now runs beside the limits fetch.
- Czech counts use the right plural form ("4 otevřené · 2 aktivní", not "4 otevřených · 2 aktivních"), also in the memory tip, the subagent list and the desktop card.
- The sessions and memory headers stay on one line at the panel's width; the memory total reads "21.0 / 32 GB", and swap moves under the legend when the row is too narrow.
- A session's PID shows without a thousands separator ("PID 42942").
- A Max plan is named "Max 5x" instead of "Max · Max 5x".
- The desktop card gives a full session the same advice as the panel (hand off with your handoff skill, else `/compact`).
- The settings note for context warnings said "once per session"; they come again after `/compact`.

### Changed
- Without a Claude Code login the panel says what is missing and what to do, with *Open Terminal* and *Try again* buttons, instead of one error sentence.
- No open sessions reads "No open Claude Code sessions" instead of an expandable "0 open · 0 active".
- A failed fetch says Anthropic can't be reached and when the widget tries again, instead of just "Offline".
- The footer says "Mostly Opus 5.5 today" instead of a bare model name.
- The limits are fetched a few seconds after the Mac wakes, not up to 5 minutes later.
- VoiceOver reads the header buttons, the settings switches and the limit rings by name.

## 1.5.0 — 2026-12-18

### New
- **Desktop card** is now a small dashboard instead of memory only. It shows the **plan limits** (the session and weekly rings with the reset time and the forecast line), your **Claude Code sessions** (working ones first, status, name and the context bar; a session past the first context warning (70 % by default) stands out in its warning color) and **Mac memory** as before. It uses the data the widget already has, without extra refreshes.
- **Resizable**: drag the card's bottom-right corner, or pick small, medium (the default) or large in the settings or the card's right-click menu. Size and position are remembered. The content fits the size: up to three sessions first, then memory, then more sessions, the rest as "+N more in the panel"; from 400 pt wide the sessions get their own column.
- A *Desktop card* group in the settings: the card on or off, its size and each part on or off. All parts are on by default; right-click the card to switch parts too. The switch at the bottom of *Mac memory* in the panel turns the card on or off as before.
- **A ready-built app to download**: starting with this release, each GitHub release has `ClaudeUsage-<version>.zip` and its `.sha256`, built from the tagged source by a GitHub Actions workflow, so installing no longer needs the Xcode Command Line Tools. The README explains the one-time macOS step for an app that is signed but not notarized (System Settings → Privacy & Security → *Open Anyway*). Building from source and the install skill work as before.

### Changed
- The *Memory on desktop* switch moved from *General* to the new group as *Desktop card*. Your choice and the card's position carry over.
- `--demo` shows the desktop card as well, and one demo session sits at 74 % context.

## 1.4.0 — 2026-12-18

### New
- **Handoffs.** When a session's context fills up and a handoff skill is installed (a skill folder whose name contains `handoff`, e.g. `session-handoff`), the session row, the tip and the notification recommend handing off, with a button that copies the command. Without one the advice stays `/compact` or a new session.
- **Linked sessions.** Handoffs in `.claude/handoffs/` are linked to the session that wrote them and the one that picked them up: the rows say *Continues “…”* and *Handed off to “…”*.
- **Start the next session from a handoff.** A session with a fresh handoff shows *Handoff ready*: *New session* opens Terminal or iTerm in its folder running `claude` with a prompt to continue; in the Claude app, *Copy the prompt*. A new notification kind, *Handoff ready*, says when a handoff is written.
- **Notification buttons.** Context warnings have a button that copies the recommended command (`/session-handoff`, or `/compact` without a handoff skill) and *Show the session*; clicking a session notification opens the panel on that session.
- The two context warnings can be set in Settings → Notifications (first 40–80 %, second 60–95 %); they also drive the tip and the bar colours.
- A small icon after a session's name tells sessions in the Claude app from those in a terminal.

## 1.3.1 — 2026-12-18

### Fixed
- A session's context warning came only once per session: after `/compact` (or auto-compact) shrank the context and it filled up again, no second warning came. It now warns again.
- The tip and the context bar's colours switched at 70 and 85 %, the notification at 80 and 90 %, so the panel could warn about a session the widget never notified about. All three now use the same two thresholds, 70 and 85 %.

### Changed
- The context window comes from `autoCompactWindow` in `~/.claude/settings.json` (`modelSettings`) when it is set for the model, so the percentages match what Claude Code compacts at. Otherwise it is 1M as before (200k for Haiku).

## 1.3.0 — 2026-12-13

### New
- **Notification settings** on their own card in the settings: each kind on or off (approaching a limit, a limit is back, the week runs out early, a session finished, context filling up, critical memory), the limit warnings (first at 50–90 %, again at 90, 95 or 98 % or not at all), how long a session must work before "finished" counts (1–30 min), and **quiet hours** (e.g. 22:00–8:00): nothing is shown then, and a warning that still applies afterwards comes when they end. A test button sends a sample notification, and the card says when macOS blocks the widget's notifications, with a button to allow them.
- **Open in Terminal** next to *Open folder* on a session: a new terminal window in the session's folder. The terminal is chosen in the settings (Terminal, iTerm, Ghostty, Warp or WezTerm, whichever are installed).

### Changed
- The notifications switch moved from *General* to the new *Notifications* card (the bell in the panel header still turns them all on or off).

## 1.2.0 — 2026-12-13

### New
- **Usage by project and model**: a panel section shows where the tokens of the last 7 days went, per project (the folder Claude Code ran in; worktrees count with their repository) or per model. `--dump` prints both.
- **Settings** behind the gear in the panel header (or right-click → *Settings…*), grouped on cards like System Settings:
  - *Menu bar*: the session limit, the weekly limit, both or just the icon, and whether to show the number of working sessions, with a live preview of the icon.
  - *Panel*: put the sections in the order you want by dragging them (or right-click a row → move up / down) and turn off the ones you don't need. The limit rings stay on top.
  - *General*: notifications, ⌃⌥U, memory widget on desktop, update check, open at login, language.
  - *Default look* puts the menu bar and the sections back as they were after install.

### Changed
- *Open at login* moved from the bottom of the panel to the settings page.
- Switches use the widget's accent color; the system switch turned grey whenever the panel wasn't the active window, so on and off looked alike.
- The first launch after the update reads the last 7 days of Claude Code logs once more (the scan cache now also keeps each log's project folder); later launches are fast again.
- Diagnostics also go to `~/Library/Logs/ClaudeUsage/widget.log`, which anyone can read; `log show` often fails with "Operation not permitted". The log now has the screens (at start and when they change), where the panel opened and whether it really appeared.

### Fixed
- ⌃⌥U held a moment too long could open and close the panel several times; one press is now one action until the keys are let go.
- A panel that is shown but appears on no screen is opened once more under the menu bar instead of leaving you with nothing.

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
