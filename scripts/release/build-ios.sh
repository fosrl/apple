#!/usr/bin/env bash
set -euo pipefail

# Builds an iOS release and uploads it to App Store Connect: the Go library,
# then archive and export with destination "upload", the same as
# Xcode's Distribute App > App Store Connect.
#
# Usage (CI sets these from the tag; see .github/workflows/ios.yml):
#   MARKETING_VERSION=0.17.0 BUILD_NUMBER=170099 scripts/release/build-ios.sh
#
# Env:
#   MARKETING_VERSION, BUILD_NUMBER   from scripts/release/version.sh
#   ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID   App Store Connect API key (Admin),
#                    for automatic signing and the upload. If unset, Xcode
#                    uses the Apple ID signed in under Xcode > Settings > Accounts.
#   UPLOAD           set to 0 to export an .ipa to OUT_DIR instead of uploading
#   WORK_DIR         scratch directory (default .tmp/release-ios)
#   OUT_DIR          where the .ipa goes when UPLOAD=0 (default build/release-ios)

cd "$(dirname "$0")/../.."
root=$PWD

: "${MARKETING_VERSION:?MARKETING_VERSION is not set}"
: "${BUILD_NUMBER:?BUILD_NUMBER is not set}"

upload=${UPLOAD:-1}
work=${WORK_DIR:-$root/.tmp/release-ios}
out=${OUT_DIR:-$root/build/release-ios}

group() { [[ -n ${GITHUB_ACTIONS:-} ]] && echo "::group::$*" || echo "==> $*"; }
endgroup() { [[ -n ${GITHUB_ACTIONS:-} ]] && echo "::endgroup::" || true; }

auth=()
if [[ -n ${ASC_KEY_PATH:-} ]]; then
  : "${ASC_KEY_ID:?ASC_KEY_ID is not set}"
  : "${ASC_ISSUER_ID:?ASC_ISSUER_ID is not set}"
  auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

# make clean empties .tmp, so it runs before the scratch directory is made.
group "Go library (iOS device)"
make clean build-ios
endgroup

rm -rf "$work"
mkdir -p "$work"
archive=$work/PangoliniOS.xcarchive

group "Archive"
xcodebuild archive \
  -project Pangolin.xcodeproj \
  -scheme PangoliniOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive" \
  -derivedDataPath "$work/DerivedData" \
  -clonedSourcePackagesDirPath "$work/SourcePackages" \
  -disableAutomaticPackageResolution \
  -allowProvisioningUpdates \
  ${auth[@]+"${auth[@]}"} \
  -quiet \
  MARKETING_VERSION="$MARKETING_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
endgroup

options=$work/ExportOptions.plist
cp scripts/release/ExportOptions-ios.plist "$options"
if [[ $upload == 1 ]]; then
  export_dir=$work/export
  group "Export and upload to App Store Connect"
else
  /usr/libexec/PlistBuddy -c 'Set :destination export' "$options"
  export_dir=$out
  mkdir -p "$out"
  group "Export .ipa (no upload)"
fi
xcodebuild -exportArchive \
  -archivePath "$archive" \
  -exportPath "$export_dir" \
  -exportOptionsPlist "$options" \
  -allowProvisioningUpdates \
  ${auth[@]+"${auth[@]}"}
endgroup

if [[ $upload == 1 ]]; then
  echo "Uploaded Pangolin for iOS $MARKETING_VERSION ($BUILD_NUMBER) to App Store Connect."
  echo "It appears in TestFlight once Apple finishes processing it."
else
  ls -la "$out"
fi
