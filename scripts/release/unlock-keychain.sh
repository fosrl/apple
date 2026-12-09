#!/usr/bin/env bash
set -euo pipefail

# Makes sure the release runner can sign: the keychain holding the Developer
# ID identity is unlocked and searched. See docs/release-ci.md.
#
# By default this is the runner user's login keychain, which stays unlocked
# while that user is logged in (automatic login), so nothing needs unlocking
# and no password is needed. A separate keychain also works: set CI_KEYCHAIN
# to it and CI_KEYCHAIN_PASSWORD to its password.
#
# Env:
#   CI_KEYCHAIN           keychain path (default: the login keychain)
#   CI_KEYCHAIN_PASSWORD  optional; if set, unlocks the keychain and lets
#                         codesign use its keys without a prompt
#
# Usage: scripts/release/unlock-keychain.sh          before signing
#        scripts/release/unlock-keychain.sh --lock   after signing (never locks
#                                                    the login keychain)

login_kc=$HOME/Library/Keychains/login.keychain-db
kc=${CI_KEYCHAIN:-$login_kc}

if [[ ! -f $kc ]]; then
  echo "Signing keychain not found: $kc (see docs/release-ci.md)" >&2
  exit 1
fi

if [[ ${1:-} == --lock ]]; then
  if [[ $kc != "$login_kc" ]]; then
    security lock-keychain "$kc"
    echo "Locked $kc"
  fi
  exit 0
fi

if [[ -n ${CI_KEYCHAIN_PASSWORD:-} ]]; then
  security unlock-keychain -p "$CI_KEYCHAIN_PASSWORD" "$kc"
  # Let codesign and Apple's tools use every key without a GUI prompt,
  # including any key Xcode added since the last run.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$CI_KEYCHAIN_PASSWORD" "$kc" >/dev/null
fi

# Add the keychain to the search list if it isn't there, keeping the others.
# The default keychain is left alone.
listed=()
while IFS= read -r line; do
  line=${line#"${line%%[![:space:]]*}"}
  line=${line#\"}
  line=${line%\"}
  [[ -n $line ]] && listed+=("$line")
done < <(security list-keychains -d user)
found=0
for k in ${listed[@]+"${listed[@]}"}; do
  [[ $k == "$kc" ]] && found=1
done
if [[ $found == 0 ]]; then
  security list-keychains -d user -s "$kc" ${listed[@]+"${listed[@]}"}
fi

echo "Signing identities in $kc:"
security find-identity -v -p codesigning "$kc"
identity=$(security find-identity -v -p codesigning "$kc" | awk '/"Developer ID Application/ {print $2; exit}')
if [[ -z $identity ]]; then
  echo "No Developer ID Application identity in $kc" >&2
  exit 1
fi

# Sign a scratch file with the identity: this fails (within a minute, instead
# of hanging on a prompt) if the keychain is locked or the key isn't usable.
probe_dir=$(mktemp -d)
trap 'rm -rf "$probe_dir"' EXIT
cp /usr/bin/true "$probe_dir/probe"
if ! perl -e 'alarm shift; exec @ARGV' 60 \
  codesign --force --sign "$identity" --timestamp=none --keychain "$kc" "$probe_dir/probe" >"$probe_dir/log" 2>&1; then
  cat "$probe_dir/log" >&2
  session=$(launchctl managername 2>/dev/null || echo unknown)
  echo >&2
  echo "Can't sign with $identity from $kc (launchd session: $session)." >&2
  echo "The keychain is locked, or codesign isn't allowed to use the key. On the Mac's" >&2
  echo "desktop, run: security unlock-keychain $kc" >&2
  echo "and the set-key-partition-list command from docs/release-ci.md §2.4, or set" >&2
  echo "CI_KEYCHAIN_PASSWORD. If the session isn't Aqua, the runner was started outside" >&2
  echo "the desktop session (e.g. over SSH): reboot with automatic login." >&2
  exit 1
fi

echo "Signing works with $identity."
