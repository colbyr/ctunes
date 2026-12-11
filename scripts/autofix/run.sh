#!/usr/bin/env bash
# One hourly autofix run: bring two worktrees up to origin/main and hand them
# to a headless Claude with scripts/autofix/prompt.md. Started by the
# LaunchAgent that `make autofix-install` writes, inside the login (Aqua)
# session, which is what lets 1Password's service-account token, the signing
# key and gh's token out of the login keychain. AUTOFIX_DRY_RUN=1 does
# everything but push, upload, open PRs and write to Linear.
#
# Everything lives under ~/.local/share/ctunes-autofix (no spaces: Xcode's
# script phases and the site's tooling don't all quote their paths):
#   ctunes/       a worktree of ~/src/ctunes on branch `autofix`, tracking
#                 origin/main; a fix that ships is pushed to main from it
#   site/         a worktree of ~/src/colbyr.com, detached at origin/main;
#                 a website fix goes on a branch of its own and a pull request
#   state.json    which reports are handled (the prompt reads and writes it)
#   logs/         one log per run, the last 300 kept
#   lock/         held while a run is going, so a slow archive never overlaps
#   bin/yarn      the shim the site's husky hooks need (Yarn 4 via corepack)
#
# Unattended runs sign in with a long-lived token from `claude setup-token`,
# kept in the login keychain: service ctunes-autofix-claude-token, account
# claude.
set -euo pipefail

CTUNES_REPO="$HOME/src/ctunes"
SITE_REPO="$HOME/src/colbyr.com"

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

  if ! mkdir "$home/lock" 2>/dev/null; then
    # A lock older than three hours is a run that died without cleaning up.
    if [ -n "$(find "$home/lock" -maxdepth 0 -mmin +180)" ]; then
      rm -rf "$home/lock"; mkdir "$home/lock"
    else
      echo "another run is going"; exit 0
    fi
  fi
  trap 'rm -rf "$home/lock"' EXIT

  local log="$logs/$(date +%Y-%m-%d-%H%M).log"
  exec > >(tee -a "$log") 2>&1
  echo "== autofix $(date) dry=$AUTOFIX_DRY_RUN session=$(launchctl managername)"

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

  local token
  if token="$(security find-generic-password -s ctunes-autofix-claude-token -a claude -w 2>/dev/null)"; then
    export CLAUDE_CODE_OAUTH_TOKEN="$token"
  fi

  cd "$app"
  local status=0
  claude -p "$(cat scripts/autofix/prompt.md)" \
    --permission-mode auto \
    --add-dir "$site" \
    --max-budget-usd "${AUTOFIX_BUDGET_USD:-15}" || status=$?

  echo "== exit $status $(date)"
  if [ "$status" -ne 0 ]; then
    osascript -e "display notification \"Run failed (exit $status). Log: $log\" with title \"ctunes autofix\"" || true
  fi
  ls -1t "$logs"/*.log | tail -n +301 | while read -r old; do rm -f "$old"; done
  return "$status"
}

main "$@"
