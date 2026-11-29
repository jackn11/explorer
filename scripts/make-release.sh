#!/bin/bash
# Makes the files to hand to someone with a Mac: dist/Explorer-<version>.zip and dist/Explorer-<version>.dmg
# (the app and a link to Applications, to drag it into), and dist/Explorer.dmg, the same disk image under the
# name the README's download link uses. Built by scripts/build-app.sh.
#
# To give the app to others without macOS warning them about it, sign it with a Developer ID and have Apple
# notarize it:
#   EXPLORER_SIGN_IDENTITY="Developer ID Application: <name> (<team>)" \
#   EXPLORER_NOTARY_PROFILE=<profile made with `xcrun notarytool store-credentials`> scripts/make-release.sh
# Without them the app is signed ad hoc: on another Mac it opens only after System Settings > Privacy &
# Security > Open Anyway, and README.md says so. An ad-hoc signature is also new with every build, so every
# update makes macOS ask for the app's permissions again. Without a Developer ID, sign every release with
# one certificate of your own to keep them (it does not take the Open Anyway step away):
#   scripts/make-signing-certificate.sh        once; it says what to keep safe
#   EXPLORER_SIGN_IDENTITY="Explorer Releases" \
#   EXPLORER_SIGN_KEYCHAIN=~/.config/explorer-release/signing.keychain-db scripts/make-release.sh
#
# Copies of Explorer find a release through dist/appcast.xml (Sparkle's list of releases, named by SUFeedURL
# in Info.plist), which is signed with the private half of SUPublicEDKey: a file holding that key, base64,
# named by EXPLORER_SPARKLE_KEY. Upload appcast.xml with every release.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build-app.sh
APP=build/Explorer.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
mkdir -p dist
ZIP=dist/Explorer-$VERSION.zip
DMG=dist/Explorer-$VERSION.dmg
rm -f "$ZIP" "$DMG"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Explorer.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Explorer $VERSION" -srcfolder "$STAGE" -fs APFS -format UDZO -ov "$DMG" > /dev/null
# The disk image is signed too when Apple is to notarize it (Apple's timestamp comes with a Developer ID).
if [[ -n "${EXPLORER_SIGN_IDENTITY:-}" && -n "${EXPLORER_NOTARY_PROFILE:-}" ]]; then
  codesign --force --sign "$EXPLORER_SIGN_IDENTITY" --timestamp "$DMG"
fi
if [[ -n "${EXPLORER_NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$EXPLORER_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler staple "$APP"
fi
# A zip keeps the times of its files in local time, which would tell the builder's time zone: UTC.
TZ=UTC ditto -c -k --keepParent "$APP" "$ZIP"
# The same disk image under a name that stays the same from release to release: the README's download link
# (releases/latest/download/Explorer.dmg) names it, so upload it with every release.
cp "$DMG" dist/Explorer.dmg
# The list of releases that copies of Explorer read (releases/latest/download/appcast.xml): this release, its
# zip and the zip's signature. Sparkle compares the build number (CFBundleVersion) with its own.
FEED=$(/usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$APP/Contents/Info.plist" 2>/dev/null || true)
rm -f dist/appcast.xml
if [[ -n "$FEED" ]]; then
  if [[ -z "${EXPLORER_SPARKLE_KEY:-}" || ! -f "$EXPLORER_SPARKLE_KEY" ]]; then
    echo "EXPLORER_SPARKLE_KEY must name the file of the key that signs updates"; exit 1
  fi
  SIGN_UPDATE=$(find .build/artifacts -path '*Sparkle*/bin/sign_update' -type f | head -1)
  [[ -x "$SIGN_UPDATE" ]] || { echo "Sparkle's sign_update was not found under .build/artifacts"; exit 1; }
  SIGNATURE=$("$SIGN_UPDATE" -f "$EXPLORER_SPARKLE_KEY" "$ZIP")
  BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
  MINIMUM=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$APP/Contents/Info.plist")
  REPOSITORY=${FEED%/releases/latest/download/appcast.xml}
  cat > dist/appcast.xml <<APPCAST
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Explorer</title>
    <item>
      <title>Explorer $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MINIMUM</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>$REPOSITORY/releases/tag/v$VERSION</sparkle:fullReleaseNotesLink>
      <enclosure url="$REPOSITORY/releases/download/v$VERSION/Explorer-$VERSION.zip" $SIGNATURE type="application/octet-stream"/>
    </item>
  </channel>
</rss>
APPCAST
  xmllint --noout dist/appcast.xml
fi
echo
shasum -a 256 "$ZIP" "$DMG" dist/Explorer.dmg $([[ -f dist/appcast.xml ]] && echo dist/appcast.xml)
