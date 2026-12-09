#!/usr/bin/env bash
set -euo pipefail

# Writes the Sparkle appcast for one release, in the format served at
# https://static.pangolin.net/mac-client/appcast.xml.
#
# Usage: scripts/release/make-appcast.sh <dmg> <url> <ed signature> <output>
#
# Env:
#   VERSION            title of the item (0.17.0 or 0.17.0-rc.1)
#   MARKETING_VERSION  sparkle:shortVersionString (CFBundleShortVersionString)
#   BUILD_NUMBER       sparkle:version (CFBundleVersion)
#   MIN_SYSTEM_VERSION sparkle:minimumSystemVersion (LSMinimumSystemVersion)

if [[ $# -ne 4 ]]; then
  echo "Usage: $0 <dmg> <url> <ed signature> <output>" >&2
  exit 2
fi

: "${VERSION:?}" "${MARKETING_VERSION:?}" "${BUILD_NUMBER:?}" "${MIN_SYSTEM_VERSION:?}"

dmg=$1
url=$2
signature=$3
output=$4

length=$(stat -f%z "$dmg")
pub_date=$(LC_ALL=C date "+%a, %d %b %Y %H:%M:%S %z")

cat >"$output" <<EOF
<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
    <channel>
        <title>Pangolin</title>
        <item>
            <title>${VERSION}</title>
            <pubDate>${pub_date}</pubDate>
            <sparkle:version>${BUILD_NUMBER}</sparkle:version>
            <sparkle:shortVersionString>${MARKETING_VERSION}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>${MIN_SYSTEM_VERSION}</sparkle:minimumSystemVersion>
            <enclosure url="${url}" length="${length}" type="application/octet-stream" sparkle:edSignature="${signature}"/>
        </item>
    </channel>
</rss>
EOF

xmllint --noout "$output"
echo "Wrote $output"
