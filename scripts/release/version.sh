#!/usr/bin/env bash
set -euo pipefail

# Turns a release tag into the versions stamped into the build.
#
# Usage: scripts/release/version.sh <tag> <prefix>
#   scripts/release/version.sh mac-0.17.0 mac
#   scripts/release/version.sh ios-0.17.0-rc.2 ios
#
# Prints KEY=VALUE lines (for $GITHUB_OUTPUT):
#   version            the tag without its prefix         0.17.0-rc.2
#   marketing_version  CFBundleShortVersionString (X.Y.Z)  0.17.0
#   build_number       CFBundleVersion                     170002
#   prerelease         true for -rc.N tags                 true
#
# The build number is MAJOR*1000000 + MINOR*10000 + PATCH*100 + N, where N is
# the release candidate number, or 99 for the final release. It always goes up
# from one release to the next (0.17.0-rc.1 < 0.17.0-rc.2 < 0.17.0 < 0.17.1),
# which Sparkle (it compares CFBundleVersion) and App Store Connect need, and
# it never has to be bumped by hand. MINOR and PATCH must stay below 100, and N
# below 99.

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <tag> <prefix>" >&2
  exit 2
fi

tag=$1
prefix=$2
re="^${prefix}-([0-9]+)\.([0-9]+)\.([0-9]+)(-rc\.([0-9]+))?$"

if [[ ! $tag =~ $re ]]; then
  echo "Invalid tag: $tag (expected ${prefix}-X.Y.Z or ${prefix}-X.Y.Z-rc.N)" >&2
  exit 1
fi

major=$((10#${BASH_REMATCH[1]}))
minor=$((10#${BASH_REMATCH[2]}))
patch=$((10#${BASH_REMATCH[3]}))
rc=${BASH_REMATCH[5]:-}

if ((minor > 99 || patch > 99)); then
  echo "Minor and patch versions must be below 100 for the build number: $tag" >&2
  exit 1
fi

if [[ -n $rc ]]; then
  rc=$((10#$rc))
  if ((rc < 1 || rc > 98)); then
    echo "Release candidate number must be 1-98: $tag" >&2
    exit 1
  fi
  stage=$rc
  prerelease=true
else
  stage=99
  prerelease=false
fi

echo "version=${tag#"${prefix}"-}"
echo "marketing_version=${major}.${minor}.${patch}"
echo "build_number=$((major * 1000000 + minor * 10000 + patch * 100 + stage))"
echo "prerelease=${prerelease}"
