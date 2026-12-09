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

# A locked keychain fails here instead of hanging on a password prompt later.
if ! security show-keychain-info "$kc" >/dev/null 2>&1; then
  echo "Keychain $kc is locked. Log the runner user in (automatic login), or" >&2
  echo "set CI_KEYCHAIN_PASSWORD. See docs/release-ci.md." >&2
  exit 1
fi

echo "Signing identities in $kc:"
security find-identity -v -p codesigning "$kc"
if ! security find-identity -v -p codesigning "$kc" | grep -q "Developer ID Application"; then
  echo "No Developer ID Application identity in $kc" >&2
  exit 1
fi
