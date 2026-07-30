#!/bin/bash
# Builds the installable artifacts, and optionally publishes them.
#
#   ./release.sh            build dist/Hush-<version>.dmg and Hush-macos.zip
#   ./release.sh publish    …then tag and create the GitHub release with `gh`
#
# The .zip is what the in-app updater downloads; the .dmg is what a person
# downloads. Both come from the same bundle, in one pass, so they cannot drift.
set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
VERSION="$(tr -d '[:space:]' < VERSION)"
APP_NAME="Hush"
PUBLISH=0
[ "${1:-}" = "publish" ] && PUBLISH=1

./build.sh

APP="$ROOT/dist/$APP_NAME.app"
[ -d "$APP" ] || { echo "no app bundle" >&2; exit 1; }

# Sanity: the bundle must carry the version this script thinks it is shipping.
BUNDLED="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[ "$BUNDLED" = "$VERSION" ] || { echo "version mismatch: VERSION=$VERSION bundle=$BUNDLED" >&2; exit 1; }

ZIP="$ROOT/dist/$APP_NAME-macos.zip"
DMG="$ROOT/dist/$APP_NAME-$VERSION.dmg"
rm -f "$ZIP" "$DMG"

echo "-- zip"
/usr/bin/ditto -c -k --keepParent --sequesterRsrc "$APP" "$ZIP"

echo "-- dmg"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" \
  -ov -format UDZO "$DMG"
rm -rf "$STAGE"

echo "-- artifacts"
ls -lh "$ZIP" "$DMG"

if [ "$PUBLISH" = "1" ]; then
  command -v gh >/dev/null || { echo "gh not installed" >&2; exit 1; }
  TAG="v$VERSION"
  echo "-- tagging $TAG"
  git tag -a "$TAG" -m "$APP_NAME $VERSION" 2>/dev/null || echo "   (tag exists)"
  git push origin "$TAG"
  gh release create "$TAG" "$DMG" "$ZIP" --title "$APP_NAME $VERSION" --generate-notes
fi
