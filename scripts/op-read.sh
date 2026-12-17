#!/usr/bin/env bash
# Print one field of an item in the "Apple Developer" 1Password vault.
#
#   scripts/op-read.sh <item> <field>
#
# Reads go through the vault's read-only service account, whose token sits in
# the login keychain (service `apple-developer-op-service-account`, account
# `op`), so no read waits on a 1Password prompt. Without that keychain item it
# falls back to the signed-in `op` session, which prompts. Writes (make token)
# can't use the service account and always take the session.
#
# Vault and items are referenced by ID so a rename doesn't break a script.
set -euo pipefail

VAULT="${OP_VAULT:-wlsoejymgzbclrj4a3euqwn6me}"   # Apple Developer
ITEM="${1:?item}"
FIELD="${2:?field}"

if ! command -v op >/dev/null 2>&1; then
  echo "1Password CLI (op) not found. brew install 1password-cli" >&2
  exit 1
fi

if [[ -z "${OP_SERVICE_ACCOUNT_TOKEN:-}" ]] && token="$(security find-generic-password \
    -s apple-developer-op-service-account -a op -w 2>/dev/null)"; then
  export OP_SERVICE_ACCOUNT_TOKEN="$token"
fi

# Outside the GUI login (an SSH login, or a Herdr core started from one) the
# keychain is out of reach, and the session fallback waits ~60s on a desktop
# prompt nobody can answer before failing with "authorization timeout".
if [[ -z "${OP_SERVICE_ACCOUNT_TOKEN:-}" ]] \
    && [[ "$(launchctl managername 2>/dev/null)" != "Aqua" ]]; then
  echo "This shell is outside the GUI login (launchctl managername: $(launchctl managername 2>/dev/null || echo unknown))," >&2
  echo "so it can't reach the keychain and 1Password can't prompt. Open a new" >&2
  echo "terminal from the GUI; under Herdr, run \`hc server restart --fresh\` from" >&2
  echo "Terminal.app first. Or set OP_SERVICE_ACCOUNT_TOKEN." >&2
  exit 1
fi

if ! op read "op://${VAULT}/${ITEM}/${FIELD}"; then
  echo "Couldn't read op://${VAULT}/${ITEM}/${FIELD}." >&2
  exit 1
fi
