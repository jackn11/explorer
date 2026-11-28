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
# Security > Open Anyway, and README.md says so.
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
if [[ -n "${EXPLORER_SIGN_IDENTITY:-}" ]]; then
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
echo
shasum -a 256 "$ZIP" "$DMG" dist/Explorer.dmg
