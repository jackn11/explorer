#!/bin/bash
# Builds Explorer.app from source into build/Explorer.app. With --install it also puts it in
# ~/Applications (an Explorer that is open is quit first, and started again afterwards).
#
#   scripts/build-app.sh             build and sign build/Explorer.app
#   scripts/build-app.sh --install   the same, then install it in ~/Applications
#
# Signing: with EXPLORER_SIGN_IDENTITY set to one of your code-signing identities, the app is signed with
# it; otherwise it is signed "ad hoc", which runs on the Mac that built it.
#   "Developer ID Application: …" to hand the app to others (scripts/make-release.sh has Apple notarize it),
#   "Apple Development: …" for your own Macs: both are signed with the hardened runtime.
#   A certificate you made yourself (scripts/make-signing-certificate.sh): a plain signature. The hardened
#   runtime only loads frameworks signed by Apple or by the same team, and such a certificate has no team,
#   so with it the app could not load the frameworks inside it. EXPLORER_SIGN_KEYCHAIN names the keychain
#   file that script made; it is unlocked with the password in the file beside it.
# macOS ties the permissions you give Explorer (Full Disk Access, controlling Finder, the folders it asks
# for) to the app's identifier and to who signed it. An ad-hoc signature names nobody: it is the fingerprint
# of that one build, so every update is a stranger to macOS and every permission has to be given again. Any
# of the identities above stays the same from build to build, and the permissions stay with it.
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1
NAME=Explorer
APP=build/$NAME.app
DEST="$HOME/Applications/$NAME.app"
step() { printf '\n== %s\n' "$1"; }

step "check the sources"
scripts/check-sources.sh

step "build (release, Apple silicon)"
swift build -c release --arch arm64
BIN=$(swift build -c release --arch arm64 --show-bin-path)/$NAME

step "check imports"
# No private API: the binary must not import the undeclared Spotlight functions Finder uses, names that
# LSSharedFileList.h does not declare, or AppKit's private classes. (A guard, not a proof.)
IMPORTS=$(nm -u "$BIN" 2>/dev/null | awk '{print $NF}')
BAD=$(echo "$IMPORTS" | grep -E '^(__MD|_MDQuerySetMatches|_OBJC_CLASS_\$__(NS|QL|CF|LS|MD)|_OBJC_CLASS_\$_NSBrowserTableView$)' || true)
LSBAD=$(echo "$IMPORTS" | grep -E '^_kLSSharedFileList' | grep -vxE '_kLSSharedFileList(FavoriteVolumes|FavoriteItems|RecentApplicationItems|RecentDocumentItems|RecentServerItems|SessionLoginItems|GlobalLoginItems|RecentItemsMaxAmount|VolumesComputerVisible|VolumesIDiskVisible|VolumesNetworkVisible|ItemBeforeFirst|ItemLast|ItemHidden|LoginItemHidden)' || true)
if [[ -n "$BAD$LSBAD" ]]; then
  echo "Undeclared symbols imported (private API is not allowed):"
  echo "$BAD$LSBAD" | head -20
  exit 1
fi
echo "imports: $(echo "$IMPORTS" | wc -l | tr -d ' ') symbols, none undeclared"

step "assemble $NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# The package build writes the app's minimum system into the binary a second time, as the SDK it was linked
# with (a build by Xcode writes the SDK's own version there). macOS reads that number where a change is
# meant only for apps built with a newer SDK: an app that says it was linked with an older one is treated
# as an older app. So the binary is told the SDK it really was built with. Its minimum system stays the
# package's, which has to be the one Info.plist names.
SDK_VERSION=$(xcrun --show-sdk-version)
MINIMUM=$(xcrun vtool -show-build "$BIN" | awk '$1 == "minos" { print $2; exit }')
PLIST_MINIMUM=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Resources/Info.plist)
if [[ -z "$MINIMUM" || "$MINIMUM" != "$PLIST_MINIMUM" ]]; then
  echo "The binary's minimum system (${MINIMUM:-none}; Package.swift) and Info.plist's ($PLIST_MINIMUM) differ."
  exit 1
fi
xcrun vtool -set-build-version macos "$MINIMUM" "$SDK_VERSION" -replace -output "$APP/Contents/MacOS/$NAME" "$BIN"
STAMP=$(xcrun vtool -show-build "$APP/Contents/MacOS/$NAME" | awk '$1 == "minos" || $1 == "sdk" { printf "%s %s ", $1, $2 }')
[[ "$STAMP" == "minos $MINIMUM sdk $SDK_VERSION " ]] || { echo "The binary does not say minos $MINIMUM, sdk $SDK_VERSION: $STAMP"; exit 1; }
echo "runs on macOS $MINIMUM and later; built with the macOS $SDK_VERSION SDK"
cp Resources/Info.plist "$APP/Contents/Info.plist"
BUILD_NUMBER=${EXPLORER_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 0)}
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Sparkle, which installs updates: its framework (with the helpers that do the installing) goes in
# Contents/Frameworks, where the app looks for it, and its licence beside the app's resources.
SPARKLE="$(dirname "$BIN")/Sparkle.framework"
[[ -d "$SPARKLE" ]] || { echo "Sparkle.framework is not beside the built app ($SPARKLE)"; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/$NAME"
SPARKLE_LICENSE=$(find .build/artifacts -path '*Sparkle*' -name LICENSE -type f | head -1)
[[ -n "$SPARKLE_LICENSE" ]] && cp "$SPARKLE_LICENSE" "$APP/Contents/Resources/Sparkle LICENSE.txt"
plutil -lint "$APP/Contents/Info.plist" > /dev/null

# The linker leaves the path of every object file it read in the binary's debug entries (the folder the
# build ran in, the user's name with it); the app needs none of them.
step "strip debug paths"
strip -S "$APP/Contents/MacOS/$NAME"

step "sign"
# Whether the identity belongs to a team (a Developer ID or an Apple Development certificate does, a
# certificate made by scripts/make-signing-certificate.sh does not): a small file is signed with it and
# asked. Only an identity with a team gets the hardened runtime and Apple's timestamp.
SIGN_WITH_RUNTIME=0
if [[ -n "${EXPLORER_SIGN_KEYCHAIN:-}" ]]; then
  # A keychain is unlocked for the session that asks: here, where the signing happens.
  security unlock-keychain -p "$(cat "${EXPLORER_SIGN_KEYCHAIN%.keychain-db}.password")" "$EXPLORER_SIGN_KEYCHAIN"
fi
if [[ -n "${EXPLORER_SIGN_IDENTITY:-}" ]]; then
  PROBE=$(mktemp)
  cp /usr/bin/true "$PROBE"
  codesign --force --sign "$EXPLORER_SIGN_IDENTITY" "$PROBE"
  TEAM=$(codesign -dv "$PROBE" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  rm -f "$PROBE"
  [[ -n "$TEAM" && "$TEAM" != "not set" ]] && SIGN_WITH_RUNTIME=1
fi
# Sparkle's parts first, from the inside out, each with the app's identity (Sparkle's own instructions).
sign() {
  if [[ $SIGN_WITH_RUNTIME == 1 ]]; then
    codesign --force --sign "$EXPLORER_SIGN_IDENTITY" --options runtime --timestamp "$@"
  elif [[ -n "${EXPLORER_SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$EXPLORER_SIGN_IDENTITY" --timestamp=none "$@"
  else
    codesign --force --sign - "$@"
  fi
}
PARTS="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$PARTS/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$PARTS/XPCServices/Downloader.xpc"
sign "$PARTS/Autoupdate"
sign "$PARTS/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
if [[ $SIGN_WITH_RUNTIME == 1 ]]; then
  codesign --force --sign "$EXPLORER_SIGN_IDENTITY" --options runtime --timestamp \
    --entitlements Resources/Explorer.entitlements "$APP"
else
  sign "$APP"
fi
codesign --verify --strict "$APP"
# What macOS will know the app by (and keep its permissions under).
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /signed as: /p'
echo "built: $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist"), build $BUILD_NUMBER)"
[[ $INSTALL == 1 ]] || exit 0

step "install in ~/Applications"
running() { pgrep -fx "$DEST/Contents/MacOS/$NAME" || true; }
WAS_RUNNING=0
if [[ -n "$(running)" ]]; then
  WAS_RUNNING=1
  kill $(running)          # Explorer turns this into a normal quit, saving its windows
  for _ in $(seq 1 50); do [[ -z "$(running)" ]] && break; sleep 0.1; done
  [[ -z "$(running)" ]] || { echo "Explorer did not quit; not installing."; exit 1; }
fi
mkdir -p "$HOME/Applications"
rm -rf "$DEST.new"
ditto "$APP" "$DEST.new"
rm -rf "$DEST"
mv "$DEST.new" "$DEST"
/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister -f "$DEST"
echo "installed: $DEST"
# An Explorer that was open comes back with the windows it had.
[[ $WAS_RUNNING == 1 ]] && open -g -a "$DEST" --args --resume-windows
exit 0
