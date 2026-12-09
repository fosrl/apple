#!/usr/bin/env bash
set -euo pipefail

# Notarizes a file with Apple and staples the ticket.
#
# Usage: scripts/release/notarize.sh <file to submit> [<file to staple>]
#   The file to staple defaults to the submitted one. To notarize an app,
#   submit a zip of it and staple the .app.
#
# Env: ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID (an App Store Connect API key).

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 <file to submit> [<file to staple>]" >&2
  exit 2
fi

: "${ASC_KEY_PATH:?ASC_KEY_PATH is not set}"
: "${ASC_KEY_ID:?ASC_KEY_ID is not set}"
: "${ASC_ISSUER_ID:?ASC_ISSUER_ID is not set}"

submit=$1
staple=${2:-$1}
auth=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
result=$(mktemp)
trap 'rm -f "$result"' EXIT

echo "Notarizing $(basename "$submit")..."
# notarytool can exit 0 for a rejected submission, so check the status.
xcrun notarytool submit "$submit" "${auth[@]}" --wait --timeout 1h --output-format json >"$result" || true
cat "$result"
echo

status=$(plutil -extract status raw -o - "$result" 2>/dev/null || echo "unknown")
id=$(plutil -extract id raw -o - "$result" 2>/dev/null || true)

if [[ $status != Accepted ]]; then
  echo "Notarization of $(basename "$submit") failed: $status" >&2
  if [[ -n $id ]]; then
    xcrun notarytool log "$id" "${auth[@]}" >&2 || true
  fi
  exit 1
fi

xcrun stapler staple "$staple"
xcrun stapler validate "$staple"
