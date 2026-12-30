#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
IDENTITY="${SIGN_IDENTITY:-$(cat .release-identity 2>/dev/null || true)}"
[ -n "$IDENTITY" ] || { echo "Set SIGN_IDENTITY or .release-identity to a Developer ID Application identity." >&2; exit 1; }
NOTARY_PROFILE="${NOTARY_PROFILE:-$(cat .notary-profile 2>/dev/null || true)}"
if [ "${SKIP_NOTARIZE:-0}" != "1" ] && [ -z "$NOTARY_PROFILE" ] && [ -z "${NOTARY_KEY_PATH:-}" ]; then
  echo "Set NOTARY_KEY_PATH/NOTARY_KEY_ID/NOTARY_ISSUER_ID, NOTARY_PROFILE (or .notary-profile), or SKIP_NOTARIZE=1 to skip notarization." >&2
  exit 1
fi
VERSION="${VERSION:-$(sed -n 's/^VERSION="\${VERSION:-\([^}]*\)}"$/\1/p' scripts/bundle.sh)}"
OUT=build/release
STAGE="$OUT/dmg"
DMG="build/Kasetofon-$VERSION.dmg"
rm -rf "$OUT" "$DMG"
mkdir -p "$STAGE"
VERSION="$VERSION" OUT="$OUT" SIGN_IDENTITY="$IDENTITY" SIGN_OPTIONS="--options runtime --timestamp" ./scripts/bundle.sh release >/dev/null
codesign --verify --strict --deep "$OUT/Kasetofon.app"
if [ "${SKIP_NOTARIZE:-0}" != "1" ]; then
  NOTARY_PROFILE="$NOTARY_PROFILE" ./scripts/release/notarize.sh "$OUT/Kasetofon.app"
fi
cp -R "$OUT/Kasetofon.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname Kasetofon -srcfolder "$STAGE" -fs APFS -format ULMO "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
if [ "${SKIP_NOTARIZE:-0}" != "1" ]; then
  NOTARY_PROFILE="$NOTARY_PROFILE" ./scripts/release/notarize.sh "$DMG"
fi
rm -rf "$STAGE"
echo "$DMG"
