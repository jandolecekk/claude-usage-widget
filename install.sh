#!/bin/zsh
# Builds Claude usage widget and installs it as ~/Applications/ClaudeUsage.app (or --dest DIR).
#   ./install.sh [--dest DIR] [--open-at-login] [--no-open]
#   ./install.sh --uninstall [--dest DIR]
# Safe to run again: it replaces the installed copy (an update) and keeps your settings.
set -e
cd "${0:A:h}"

DEST="$HOME/Applications"; LOGIN=0; OPEN=1; UNINSTALL=0
while (( $# )); do
  case "$1" in
    --dest) DEST="$2"; shift ;;
    --open-at-login) LOGIN=1 ;;
    --no-open) OPEN=0 ;;
    --uninstall) UNINSTALL=1 ;;
    -h|--help) sed -n '2,5p' "$0" | sed 's/^# //'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
  shift
done
APP="$DEST/ClaudeUsage.app"

ok()   { print -P "%F{green}✓%f $*"; }
warn() { print -P "%F{yellow}!%f $*"; }
fail() { print -P "%F{red}✗%f $*" >&2; exit 1; }

quit_running() {
  # every running copy, wherever it was started from
  pkill -f "ClaudeUsage.app/Contents/MacOS/ClaudeUsage$" 2>/dev/null && sleep 1 || true
}

if (( UNINSTALL )); then
  [[ -d "$APP" ]] && "$APP/Contents/MacOS/ClaudeUsage" --open-at-login off >/dev/null 2>&1 || true
  quit_running
  rm -rf "$APP"
  ok "Removed $APP (settings stay in the com.jandolecek.claude-usage defaults domain)"
  exit 0
fi

# 1. requirements
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 26 )) || fail "macOS 26 (Tahoe) or newer is needed; this Mac runs $(sw_vers -productVersion)."
ok "macOS $(sw_vers -productVersion)"
if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null; then
  fail "The Swift toolchain is missing. Run: xcode-select --install   (then run this script again)"
fi
ok "Swift: $(swiftc --version 2>&1 | head -1 | sed 's/.*Apple Swift version \([0-9.]*\).*/\1/')"

# 2. build
./build.sh >/dev/null 2>&1 || fail "Build failed. Run ./build.sh to see the compiler output."
ok "Built ClaudeUsage.app"

# 3. install (replaces an older copy; an update keeps Open at login on if it was)
if [[ -x "$APP/Contents/MacOS/ClaudeUsage" ]] && "$APP/Contents/MacOS/ClaudeUsage" --open-at-login status 2>/dev/null | grep -q ": on$"; then
  LOGIN=1
fi
quit_running
mkdir -p "$DEST"
rm -rf "$APP"
cp -R ClaudeUsage.app "$APP"
ok "Installed $APP ($("$APP/Contents/MacOS/ClaudeUsage" --version))"

# 4. old LaunchAgent from earlier versions would start a second copy
OLD="$HOME/Library/LaunchAgents/com.jandolecek.claude-usage-widget.plist"
if [[ -f "$OLD" ]]; then
  launchctl unload "$OLD" 2>/dev/null || true
  rm -f "$OLD"
  ok "Removed the old LaunchAgent (replaced by Open at login)"
fi

# 5. start at login
if (( LOGIN )); then
  out=$("$APP/Contents/MacOS/ClaudeUsage" --open-at-login on 2>&1) && ok "$out" || warn "$out"
fi

# 6. Claude Code login, which the plan limits need
if ! command -v claude >/dev/null && [[ ! -x "$HOME/.local/bin/claude" ]]; then
  warn "Claude Code isn't installed: plan limits need its login (https://claude.com/claude-code)."
elif ! /usr/bin/security find-generic-password -s "Claude Code-credentials" >/dev/null 2>&1; then
  warn "No Claude Code login found: run 'claude' in Terminal and /login, or the panel can't show plan limits."
else
  ok "Claude Code login found"
fi

# 7. start
if (( OPEN )); then
  open "$APP"
  ok "Started: look for ✳ in the menu bar (on a MacBook with a notch it can hide; ⌘-drag icons to make room)"
fi
