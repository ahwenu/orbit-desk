#!/bin/zsh
# Build dist/OrbitDesk-<version>.dmg with the drag-to-Applications window.
#
#   scripts/make-dmg.sh                 build Release, then package it
#   SKIP_BUILD=1 scripts/make-dmg.sh    package the existing Release build
#
# Distribution signing is optional. Put your values in scripts/release.env
# (git-ignored; see scripts/release.env.example) or pass them in the environment:
#   DEVELOPER_ID="Developer ID Application: … (TEAMID)"   signs the app and the dmg
#   NOTARY_PROFILE=<notarytool keychain profile>          notarizes and staples the dmg
#
# The Finder layout is written by Finder itself through AppleScript, so the
# first run may ask to let the terminal control Finder.
set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"
# Values already in the environment win over the file.
if [[ -f scripts/release.env ]]; then
  _id=${DEVELOPER_ID:-} _np=${NOTARY_PROFILE:-}
  source scripts/release.env
  DEVELOPER_ID=${_id:-${DEVELOPER_ID:-}} NOTARY_PROFILE=${_np:-${NOTARY_PROFILE:-}}
fi

NAME=OrbitDesk
APP=build/Build/Products/Release/$NAME.app
WORK=build/dmg
DIST=dist
# Window content and icon layout; must match scripts/dmg/background.py.
WIN_W=680 WIN_H=440
ICON_SIZE=112
APP_X=170 APPS_X=510 ICON_Y=262

if [[ -z ${SKIP_BUILD:-} ]]; then
  xcodebuild -project $NAME.xcodeproj -scheme $NAME -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build build | tail -1
fi
[[ -d $APP ]] || { print -u2 "missing $APP"; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
VOLNAME="$NAME $VERSION"
OUT=$DIST/$NAME-$VERSION.dmg

rm -rf $WORK && mkdir -p $WORK/stage/.background $DIST

ditto "$APP" "$WORK/stage/$NAME.app"
if [[ -n ${DEVELOPER_ID:-} ]]; then
  codesign --force --deep --options runtime --timestamp --sign "$DEVELOPER_ID" "$WORK/stage/$NAME.app"
fi
ln -s /Applications "$WORK/stage/Applications"

# Background: 1x + 2x combined into one HiDPI TIFF.
sips -s format png Resources/$NAME.icns --out $WORK/icon.png >/dev/null
python3 scripts/dmg/background.py $WORK/icon.png $WORK/bg >/dev/null
tiffutil -cathidpicheck $WORK/bg/background.png $WORK/bg/background@2x.png \
  -out $WORK/stage/.background/background.tiff 2>/dev/null
cp Resources/$NAME.icns "$WORK/stage/.VolumeIcon.icns"

# Writable image, laid out by Finder, then compressed.
hdiutil create -quiet -srcfolder $WORK/stage -volname "$VOLNAME" -fs HFS+ \
  -format UDRW -size 64m $WORK/rw.dmg
DEVICE=$(hdiutil attach -readwrite -noverify -noautoopen $WORK/rw.dmg | awk '/Apple_HFS/ {print $1}')
MOUNT="/Volumes/$VOLNAME"
trap 'hdiutil detach -quiet "$DEVICE" 2>/dev/null || true' EXIT
SetFile -a C "$MOUNT"

# Finder bounds include the 28 pt title bar.
osascript <<EOF
tell application "Finder"
  tell disk "$VOLNAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 200 + $WIN_W, 120 + $WIN_H + 28}
    set opts to icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to $ICON_SIZE
    set text size of opts to 12
    set label position of opts to bottom
    set background picture of opts to file ".background:background.tiff"
    set position of item "$NAME.app" of container window to {$APP_X, $ICON_Y}
    set position of item "Applications" of container window to {$APPS_X, $ICON_Y}
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF

chmod -Rf go-w "$MOUNT" 2>/dev/null || true
sync
hdiutil detach -quiet "$DEVICE"
trap - EXIT

rm -f "$OUT"
hdiutil convert -quiet $WORK/rw.dmg -format UDZO -imagekey zlib-level=9 -o "$OUT"

if [[ -n ${DEVELOPER_ID:-} ]]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$OUT"
  if [[ -n ${NOTARY_PROFILE:-} ]]; then
    xcrun notarytool submit "$OUT" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$OUT"
  fi
fi

print "$OUT"
