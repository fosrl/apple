#!/usr/bin/env bash
# Reset Pangolin onboarding state and clear accounts so you can test the flow again.
# Quit Pangolin before running this script.

set -e

BUNDLE_ID="net.pangolin.Pangolin"
KEYS=(
  "net.pangolin.Pangolin.Onboarding.hasSeenWelcome"
  "net.pangolin.Pangolin.Onboarding.hasAcknowledgedPrivacy"
  "net.pangolin.Pangolin.Onboarding.hasCompletedVPNInstallOnboarding"
  "net.pangolin.Pangolin.Onboarding.hasCompletedSystemExtensionOnboarding"
  "net.pangolin.Pangolin.BlockPage.userRemoved"
  "net.pangolin.Pangolin.BlockPage.declinedCAs"
)

echo "Resetting Pangolin onboarding state and clearing accounts..."

# Standard app preferences (non-sandboxed or when running from Xcode)
for key in "${KEYS[@]}"; do
  defaults delete "$BUNDLE_ID" "$key" 2>/dev/null || true
done

# Sandboxed app container (if present)
CONTAINER_PLIST="$HOME/Library/Containers/$BUNDLE_ID/Data/Library/Preferences/$BUNDLE_ID.plist"
if [[ -f "$CONTAINER_PLIST" ]]; then
  echo "Clearing onboarding keys in sandbox container..."
  for key in "${KEYS[@]}"; do
    defaults delete "$CONTAINER_PLIST" "$key" 2>/dev/null || true
  done
fi

# Block page certificate: remove its trust setting and the certificate from the System
# keychain, and the copy olm loads, so setup shows the certificate step again. Needs sudo.
SYSTEM_KEYCHAIN="/Library/Keychains/System.keychain"
BLOCKPAGE_DIR="/Library/Application Support/olm/blockpage"
CA_HASHES=$(security find-certificate -a -Z -c "Pangolin Block Page CA" "$SYSTEM_KEYCHAIN" 2>/dev/null \
  | awk '/^SHA-1 hash:/ {print $3}' || true)
if [[ -n "$CA_HASHES" || -d "$BLOCKPAGE_DIR" ]]; then
  echo "Removing the block page certificate (you may be asked for your password)..."
  CERT_TMP=$(mktemp -d)
  for hash in $CA_HASHES; do
    security find-certificate -a -Z -c "Pangolin Block Page CA" -p "$SYSTEM_KEYCHAIN" 2>/dev/null \
      | awk -v h="$hash" '
          /^SHA-1 hash:/ { keep = ($3 == h) }
          keep && /BEGIN CERTIFICATE/ { out = 1 }
          out { print }
          /END CERTIFICATE/ { out = 0 }' > "$CERT_TMP/$hash.pem"
    if [[ -s "$CERT_TMP/$hash.pem" ]]; then
      sudo security remove-trusted-cert -d "$CERT_TMP/$hash.pem" 2>/dev/null || true
    fi
    sudo security delete-certificate -Z "$hash" "$SYSTEM_KEYCHAIN" >/dev/null 2>&1 || true
  done
  rm -rf "$CERT_TMP"
  sudo rm -rf "$BLOCKPAGE_DIR"
fi

# # Clear accounts (standard Application Support)
# ACCOUNTS_FILE="$HOME/Library/Application Support/Pangolin/accounts.json"
# if [[ -f "$ACCOUNTS_FILE" ]]; then
#   echo "Removing accounts file (Application Support)..."
#   rm -f "$ACCOUNTS_FILE"
# fi

# # Clear accounts (sandboxed container)
# CONTAINER_ACCOUNTS="$HOME/Library/Containers/$BUNDLE_ID/Data/Library/Application Support/Pangolin/accounts.json"
# if [[ -f "$CONTAINER_ACCOUNTS" ]]; then
#   echo "Removing accounts file (sandbox container)..."
#   rm -f "$CONTAINER_ACCOUNTS"
# fi

echo "Done. Restart Pangolin to see the onboarding flow again."
