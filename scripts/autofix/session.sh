#!/usr/bin/env bash
# What an autofix run's Herdr terminal runs: an interactive Claude on the
# prompt, in the app's worktree, that Colby can watch and type into. Started
# by run.sh, which has already taken the lock and readied both worktrees;
# this releases the lock when Claude exits (on its own, or sent /exit by the
# next hourly run once it has sat idle).
#   session.sh <home> <app worktree> <site worktree> <dry run 0|1>
set -uo pipefail
home="$1" app="$2" site="$3"
export AUTOFIX_DRY_RUN="$4"
export PATH="$home/bin:$HOME/.local/bin:/opt/homebrew/opt/node@24/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export AUTOFIX_STATE="$home/state.json" AUTOFIX_SITE="$site"
# Interactive Claude uses Colby's own sign-in, as every other session does.
# The setup-token token is for the headless run alone: it can't load the
# organization's managed settings (a 401, and no policy applied).

echo "== autofix $(date) dry=$AUTOFIX_DRY_RUN session=$(launchctl managername)"
before="$(cksum < "$AUTOFIX_STATE")"
cd "$app"
# --add-dir takes several paths, so the prompt goes after `--`.
claude --permission-mode auto --add-dir "$site" -- "$(cat scripts/autofix/prompt.md)"
status=$?
echo "== claude exited $status $(date)"

# A run that handled nothing leaves the state file as it was: mark this
# terminal so the next run clears it away.
if [ "$(cksum < "$AUTOFIX_STATE")" = "$before" ] && [ -n "${HC_TERMINAL_ID:-}" ]; then
  hc label "$HC_TERMINAL_ID" autofix.idle=1 >/dev/null 2>&1 || true
fi
rm -rf "$home/lock"
