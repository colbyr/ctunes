#!/usr/bin/env bash
# One hourly autofix run: refresh a private clone at origin/main and hand it to
# a headless Claude with scripts/autofix/prompt.md. Started by the LaunchAgent
# that `make autofix-install` writes, inside the login (Aqua) session, which is
# what lets 1Password's service-account token and the signing key out of the
# login keychain. AUTOFIX_DRY_RUN=1 does everything but push, upload and write
# to Linear.
#
# Everything lives under ~/Library/Application Support/ctunes-autofix:
#   repo/        the clone, used by nothing else, so it never touches yours
#   state.json   which reports are handled (the prompt reads and writes it)
#   logs/        one log per run, the last 300 kept
#   lock/        held while a run is going, so a slow archive never overlaps
#
# Unattended runs sign in with a long-lived token from `claude setup-token`,
# kept in the login keychain: service ctunes-autofix-claude-token, account
# claude.
set -euo pipefail

main() {
  local home="$HOME/Library/Application Support/ctunes-autofix"
  local repo="$home/repo" logs="$home/logs"
  mkdir -p "$logs"
  export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  export AUTOFIX_STATE="$home/state.json"
  export AUTOFIX_DRY_RUN="${AUTOFIX_DRY_RUN:-0}"
  [ -f "$AUTOFIX_STATE" ] || echo '{"handled":{}}' > "$AUTOFIX_STATE"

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

  if [ ! -d "$repo/.git" ]; then
    git clone git@github.com:colbyr/ctunes.git "$repo"
  fi
  cd "$repo"
  git fetch --quiet origin
  git checkout --quiet -B main origin/main
  git reset --quiet --hard origin/main
  git clean -fdq   # untracked files go; ignored ones (build/, DerivedData) stay

  local token
  if token="$(security find-generic-password -s ctunes-autofix-claude-token -a claude -w 2>/dev/null)"; then
    export CLAUDE_CODE_OAUTH_TOKEN="$token"
  fi

  local status=0
  claude -p "$(cat scripts/autofix/prompt.md)" \
    --permission-mode auto \
    --max-budget-usd "${AUTOFIX_BUDGET_USD:-15}" || status=$?

  echo "== exit $status $(date)"
  if [ "$status" -ne 0 ]; then
    osascript -e "display notification \"Run failed (exit $status). Log: $log\" with title \"ctunes autofix\"" || true
  fi
  ls -1t "$logs"/*.log | tail -n +301 | while read -r old; do rm -f "$old"; done
  return "$status"
}

main "$@"
