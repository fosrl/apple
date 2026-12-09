#!/usr/bin/env bash
set -euo pipefail

# Builds a macOS release: the Go library, then archive, Developer ID export,
# notarization of the app, the DMG (DMG Canvas), notarization of the DMG, the
# Sparkle signature and the appcast. The same steps as releasing by hand.
#
# Usage (CI sets these from the tag; see .github/workflows/mac.yml):
#   VERSION=0.17.0 MARKETING_VERSION=0.17.0 BUILD_NUMBER=170099 \
#     scripts/release/build-mac.sh
#
# Env:
#   VERSION, MARKETING_VERSION, BUILD_NUMBER   from scripts/release/version.sh
#   TAG                  release tag for the download URL (default mac-$VERSION)
#   GITHUB_REPOSITORY    owner/repo for the download URL (default fosrl/apple)
#   ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID     App Store Connect API key (notarization)
#   SPARKLE_ED_PRIVATE_KEY  Sparkle EdDSA private key; if unset, sign_update
#                        reads it from the keychain (as on a developer Mac)
#   NOTARIZE             set to 0 to skip notarization (local dry run)
#   WORK_DIR             scratch directory (default .tmp/release-mac)
#   OUT_DIR              where the DMG and appcast go (default build/release)
#   DMGCANVAS            path to the dmgcanvas tool

cd "$(dirname "$0")/../.."
root=$PWD

: "${VERSION:?VERSION is not set}"
: "${MARKETING_VERSION:?MARKETING_VERSION is not set}"
: "${BUILD_NUMBER:?BUILD_NUMBER is not set}"

tag=${TAG:-mac-$VERSION}
repo=${GITHUB_REPOSITORY:-fosrl/apple}
notarize=${NOTARIZE:-1}
work=${WORK_DIR:-$root/.tmp/release-mac}
out=${OUT_DIR:-$root/build/release}
dmgcanvas=${DMGCANVAS:-/Applications/DMG Canvas.app/Contents/Resources/dmgcanvas}

group() { [[ -n ${GITHUB_ACTIONS:-} ]] && echo "::group::$*" || echo "==> $*"; }
endgroup() { [[ -n ${GITHUB_ACTIONS:-} ]] && echo "::endgroup::" || true; }

if [[ ! -x $dmgcanvas ]]; then
  echo "dmgcanvas not found at $dmgcanvas (install DMG Canvas or set DMGCANVAS)" >&2
  exit 1
fi

# make clean empties .tmp, so it runs before the scratch directory is made.
group "Go library (macOS universal)"
make clean build-macos
endgroup

rm -rf "$work"
mkdir -p "$work" "$out"
archive=$work/Pangolin.xcarchive
export_dir=$work/export
app=$export_dir/Pangolin.app
dmg=$out/Pangolin_Installer_${VERSION}.dmg

group "Archive"
xcodebuild archive \
  -project Pangolin.xcodeproj \
  -scheme Pangolin \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$archive" \
  -derivedDataPath "$work/DerivedData" \
  -clonedSourcePackagesDirPath "$work/SourcePackages" \
  -disableAutomaticPackageResolution \
  -quiet \
  MARKETING_VERSION="$MARKETING_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
endgroup

group "Export (Developer ID)"
xcodebuild -exportArchive \
  -archivePath "$archive" \
  -exportPath "$export_dir" \
  -exportOptionsPlist scripts/release/ExportOptions-mac.plist
codesign --verify --deep --strict --verbose=2 "$app"
built_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
built_build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
min_system=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist")
if [[ $built_version != "$MARKETING_VERSION" || $built_build != "$BUILD_NUMBER" ]]; then
  echo "Built app is $built_version ($built_build), expected $MARKETING_VERSION ($BUILD_NUMBER)" >&2
  exit 1
fi
echo "Pangolin.app $built_version ($built_build), macOS $min_system+"
endgroup

if [[ $notarize == 1 ]]; then
  group "Notarize app"
  ditto -c -k --keepParent "$app" "$work/Pangolin.zip"
  scripts/release/notarize.sh "$work/Pangolin.zip" "$app"
  spctl --assess --type execute --verbose=2 "$app"
  endgroup
fi

group "DMG"
# Sign the DMG with the same certificate that signed the app: its SHA-1 is
# the identity dmgcanvas and codesign take.
codesign -d --extract-certificates="$work/cert" "$app" 2>/dev/null
identity=$(shasum -a 1 "$work/cert0" | awk '{print toupper($1)}')
rm -f "$dmg"
"$dmgcanvas" Pangolin_Installer.dmgcanvas "$dmg" \
  -setFilePath Pangolin.app "$app" \
  -identity "$identity"
codesign --verify --verbose=2 "$dmg"
endgroup

if [[ $notarize == 1 ]]; then
  group "Notarize DMG"
  scripts/release/notarize.sh "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
  endgroup
fi

group "Sparkle signature and appcast"
sign_update=$work/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update
if [[ -n ${SPARKLE_ED_PRIVATE_KEY:-} ]]; then
  signature=$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$sign_update" --ed-key-file - -p "$dmg")
else
  signature=$("$sign_update" -p "$dmg")
fi
url="https://github.com/${repo}/releases/download/${tag}/$(basename "$dmg")"
VERSION=$VERSION MARKETING_VERSION=$MARKETING_VERSION BUILD_NUMBER=$BUILD_NUMBER MIN_SYSTEM_VERSION=$min_system \
  scripts/release/make-appcast.sh "$dmg" "$url" "$signature" "$out/appcast.xml"
endgroup

(cd "$out" && shasum -a 256 "$(basename "$dmg")" >"$(basename "$dmg").sha256")
ls -la "$out"
