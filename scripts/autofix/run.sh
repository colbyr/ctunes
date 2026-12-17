#!/usr/bin/env bash
# One hourly autofix run: bring two worktrees up to origin/main and start a
# Claude on scripts/autofix/prompt.md. Started by the LaunchAgent that
# `make autofix-install` writes, inside the login (Aqua) session.
#
# Where the Claude runs:
#   - In Herdr, interactive, when `make autofix-herdr` has chosen a tab and
#     Herdr's core is in the login session too (`hc exec launchctl
#     managername` says Aqua): session.sh in a terminal there, which Colby
#     can watch and type into. It holds the lock until Claude exits; the next
#     hourly run sends /exit to one that has sat idle for IDLE_MINUTES.
#   - Headless, here, otherwise: a core started from an SSH login has no
#     keychain or SSH agent, so signing, 1Password, gh and git would all
#     fail in its terminals. That case also posts a notification saying to
#     run `hc server restart --fresh` from Terminal.app.
# AUTOFIX_DRY_RUN=1 does everything but push, upload, open PRs and write to
# Linear.
#
# Everything lives under ~/.local/share/ctunes-autofix (no spaces: Xcode's
# script phases and the site's tooling don't all quote their paths):
#   ctunes/       a worktree of ~/src/ctunes on branch `autofix`, tracking
#                 origin/main; a fix that ships is pushed to main from it
#   site/         a worktree of ~/src/colbyr.com, detached at origin/main;
#                 a website fix goes on a branch of its own and a pull request
#   state.json    which reports are handled (the prompt reads and writes it)
#   logs/         one log per run, the last 300 kept
#   lock/         held while a run is going; lock/terminal names its Herdr
#                 terminal when it has one
#   bin/yarn      the shim the site's husky hooks need (Yarn 4 via corepack)
#   herdr.env     HERDR_SPACE and HERDR_TAB, written by `make autofix-herdr`
#
# Both kinds of run use Colby's own Claude sign-in (a `claude setup-token`
# token was refused outright, and can't load managed settings either). A run
# that finds it lapsed posts a notification and does nothing.
set -euo pipefail

CTUNES_REPO="$HOME/src/ctunes"
SITE_REPO="$HOME/src/colbyr.com"
HERE="$(cd "$(dirname "$0")" && pwd)"
IDLE_MINUTES="${AUTOFIX_IDLE_MINUTES:-30}"

notify() {
  osascript -e "display notification \"$1\" with title \"ctunes autofix\"" >/dev/null 2>&1 || true
}

# Field of a terminal's `hc get` JSON, by a Python expression over `d`.
term_field() {
  hc get "$1" --json 2>/dev/null | python3 -I -c "import json,sys
d=json.load(sys.stdin)
print($2)" 2>/dev/null
}

# Take the lock, or explain why not and exit. A Herdr session that has sat
# idle (its summary printed) is closed so this run can go; one that is
# working, or that someone typed into recently, is left alone.
take_lock() {
  local home="$1"
  if mkdir "$home/lock" 2>/dev/null; then return; fi
  local term; term="$(cat "$home/lock/terminal" 2>/dev/null || true)"
  if [ -n "$term" ] && [ "$(term_field "$term" 'd["state"]')" = "live" ]; then
    local state since
    state="$(term_field "$term" '(d.get("status") or {}).get("state","")')"
    since="$(term_field "$term" 'int((__import__("time").time()*1000 - (d.get("status_ms") or 0))/60000)')"
    if [ "$state" != "working" ] && [ "${since:-0}" -ge "$IDLE_MINUTES" ]; then
      echo "closing $term, $state for $since minutes"
      # Ctrl+C twice quits Claude (`hc send /exit` arrives wrapped in a tag,
      # as a message rather than a command); session.sh then cleans up.
      local try
      for try in 1 2; do
        hc keys "$term" ctrl+c ctrl+c >/dev/null 2>&1 || true
        sleep 10
        [ "$(term_field "$term" 'd["state"]')" = "live" ] || break
      done
      [ "$(term_field "$term" 'd["state"]')" = "live" ] && hc kill "$term" >/dev/null 2>&1
      rm -rf "$home/lock"
    else
      echo "the last run ($term) is still $state, $since minutes"; exit 0
    fi
  elif [ -n "$term" ] || [ -n "$(find "$home/lock" -maxdepth 0 -mmin +180)" ]; then
    rm -rf "$home/lock"   # its terminal is gone, or a headless run died
  else
    echo "another run is going"; exit 0
  fi
  mkdir "$home/lock"
}

# Remove the finished terminals of earlier runs that handled nothing.
clear_quiet_runs() {
  hc ls --json --all 2>/dev/null | python3 -I -c '
import json, sys
for t in json.load(sys.stdin).get("terminals", []):
    if t.get("state") != "live":
        print(t["address"])' | while read -r old; do
    if hc get "$old" --json 2>/dev/null | grep '"name":"autofix-' | grep -q '"autofix.idle":"1"'; then
      hc rm "$old" >/dev/null 2>&1 || true
    fi
  done
}

main() {
  local home="$HOME/.local/share/ctunes-autofix"
  local app="$home/ctunes" site="$home/site" logs="$home/logs"
  mkdir -p "$logs" "$home/bin"
  export PATH="$home/bin:$HOME/.local/bin:/opt/homebrew/opt/node@24/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  export AUTOFIX_STATE="$home/state.json" AUTOFIX_SITE="$site"
  export AUTOFIX_DRY_RUN="${AUTOFIX_DRY_RUN:-0}"
  [ -f "$AUTOFIX_STATE" ] || echo '{"handled":{}}' > "$AUTOFIX_STATE"
  printf '#!/bin/sh\nexec corepack yarn@4 "$@"\n' > "$home/bin/yarn"
  chmod +x "$home/bin/yarn"

  local log="$logs/$(date +%Y-%m-%d-%H%M).log"
  exec > >(tee -a "$log") 2>&1
  echo "== autofix $(date) dry=$AUTOFIX_DRY_RUN session=$(launchctl managername)"
  if ! claude auth status 2>/dev/null | grep -q '"loggedIn": true'; then
    echo "Claude is signed out"
    notify "Claude is signed out: run claude auth login"
    exit 1
  fi
  take_lock "$home"
  # Expanded now: the trap runs after main returns, when its locals are gone.
  trap "rm -rf $(printf %q "$home/lock")" EXIT

  # The app: branch `autofix`, reset to origin/main each run. Whatever an
  # earlier run left unshipped was filed in Linear and its reports stay
  # unhandled, so they are tried again from a clean base.
  git -C "$CTUNES_REPO" fetch --quiet origin
  if [ ! -e "$app/.git" ]; then
    git -C "$CTUNES_REPO" worktree add --quiet -B autofix "$app" origin/main
  fi
  git -C "$app" checkout --quiet -B autofix origin/main
  git -C "$app" branch --quiet --set-upstream-to=origin/main autofix
  git -C "$app" reset --quiet --hard origin/main
  git -C "$app" clean -fdq   # untracked files go; ignored ones (build/) stay

  # The website: detached at origin/main; the prompt branches per change.
  git -C "$SITE_REPO" fetch --quiet origin
  if [ ! -e "$site/.git" ]; then
    git -C "$SITE_REPO" worktree add --quiet --detach "$site" origin/main
  fi
  git -C "$site" checkout --quiet --detach origin/main
  git -C "$site" reset --quiet --hard origin/main
  git -C "$site" clean -fdq   # node_modules is ignored, so it stays

  if [ -f "$home/herdr.env" ]; then
    # shellcheck disable=SC1091
    . "$home/herdr.env"
    local core; core="$(hc exec launchctl managername 2>/dev/null || true)"
    if [ "$core" = "Aqua" ]; then
      clear_quiet_runs
      local name="autofix-$(date +%m%d-%H%M)"
      hc run --bg --no-parent --no-notify --name "$name" --cwd "$app" \
        --label "herdr.space=$HERDR_SPACE" --label "herdr.tab=$HERDR_TAB" \
        -- "$HERE/session.sh" "$home" "$app" "$site" "$AUTOFIX_DRY_RUN" >/dev/null
      echo "$name" > "$home/lock/terminal"
      trap - EXIT   # the Herdr session holds the lock until Claude exits
      echo "== handed to Herdr terminal $name"
      return 0
    fi
    echo "Herdr's core is in session '${core:-unreachable}', not Aqua: running headless"
    [ -n "$core" ] && notify "Herdr core has no keychain. Run hc server restart --fresh from Terminal.app"
  fi

  cd "$app"
  local status=0
  claude -p "$(cat scripts/autofix/prompt.md)" \
    --permission-mode auto \
    --add-dir "$site" \
    --max-budget-usd "${AUTOFIX_BUDGET_USD:-15}" \
    --output-format stream-json --verbose \
    | python3 -I -u "$HERE/format-stream.py" || status=$?

  echo "== exit $status $(date)"
  [ "$status" -eq 0 ] || notify "Run failed (exit $status). Log: $log"
  ls -1t "$logs"/*.log | tail -n +301 | while read -r old; do rm -f "$old"; done
  return "$status"
}

main "$@"
