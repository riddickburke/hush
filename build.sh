#!/bin/bash
# Builds Hush.app. No Xcode required — Command Line Tools are enough.
#
#   ./build.sh              release build -> dist/Hush.app
#   ./build.sh debug        debug build
#   ./build.sh run          build, then launch it
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"

# One source of truth for the version. Info.plist is generated from it and the
# app reads its own bundle at runtime, so there is nowhere else to forget.
VERSION="$(tr -d '[:space:]' < VERSION)"
BUNDLE_ID="dev.riddick.hush"
# owner/repo the in-app updater checks. One place, stamped into the bundle.
UPDATE_REPO="${HUSH_UPDATE_REPO:-riddickburke/hush}"
APP_NAME="Hush"

MODE="release"
LAUNCH=0
case "${1:-}" in
  debug) MODE="debug" ;;
  run)   LAUNCH=1 ;;
  "")    ;;
  *)     echo "usage: $0 [debug|run]" >&2; exit 2 ;;
esac

echo "-- building $APP_NAME $VERSION ($MODE)"
swift build -c "$MODE" --disable-sandbox

BIN="$(swift build -c "$MODE" --show-bin-path)/Hush"
[ -x "$BIN" ] || { echo "no binary at $BIN" >&2; exit 1; }

APP="$ROOT/dist/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Both variants ship; AppIconAppearance picks between them at runtime for the
# Dock. CFBundleIconFile can only name one, and that one is what the Finder uses.
if [ -f "$ROOT/assets/AppIcon.icns" ]; then
  cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  for variant in black white; do
    [ -f "$ROOT/assets/AppIcon-$variant.icns" ] && \
      cp "$ROOT/assets/AppIcon-$variant.icns" "$APP/Contents/Resources/AppIcon-$variant.icns"
  done
  ICON_KEY='<key>CFBundleIconFile</key><string>AppIcon</string>'
else
  ICON_KEY=''
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>UpdateRepo</key><string>$UPDATE_REPO</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  $ICON_KEY
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Video</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.movie</string>
        <string>public.video</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Ad-hoc signature. Enough for the app to run and to be moved between machines;
# not a Developer ID, so Gatekeeper still asks on first open of a downloaded copy.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || echo "-- warning: codesign failed (app will still run locally)"

echo "-- $APP"

if [ "$LAUNCH" = "1" ]; then
  open "$APP"
fi
