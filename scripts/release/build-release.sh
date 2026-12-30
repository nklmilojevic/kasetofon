#!/usr/bin/env bash
# Build a signed and notarized Kasetofon release into build/dist/:
#
#   Kasetofon-<version>.dmg
#   Kasetofon-<version>.dmg.sha256
#   Kasetofon.dmg
#   Kasetofon-<version>.zip            Sparkle update archive (stapled, EdDSA-signed)
#   sparkle.json                       Appcast metadata for scripts/release/appcast.py
#
#   scripts/release/build-release.sh
#
# Environment:
#   KASETOFON_SIGN_IDENTITY        "Developer ID Application: ..." (falls back to SIGN_IDENTITY)
#   KASETOFON_BUILD_NUMBER         CFBundleVersion (monotonic integer, e.g. commit count)
#   KASETOFON_FEED_URL             Sparkle appcast URL compiled into Info.plist
#   KASETOFON_SPARKLE_PUBLIC_KEY   Sparkle EdDSA public key compiled into Info.plist
#   SPARKLE_KEY_FILE               Path to matching Sparkle EdDSA private key file
#   KASETOFON_DOWNLOAD_BASE        Base URL where release assets are hosted
#   NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER_ID   (or NOTARY_PROFILE)
#   KASETOFON_VERSION              optional override (defaults to VERSION in scripts/bundle.sh)
#   KASETOFON_NOTES_FILE           optional Markdown release notes for sparkle.json
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
die() { echo "error: $*" >&2; exit 1; }
log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

SIGN_IDENTITY="${KASETOFON_SIGN_IDENTITY:-${SIGN_IDENTITY:-}}"
[[ -n "$SIGN_IDENTITY" ]] || die "KASETOFON_SIGN_IDENTITY (or SIGN_IDENTITY) is not set"
[[ "$SIGN_IDENTITY" != "-" ]] || die "signing identity cannot be ad-hoc (-)"

for v in KASETOFON_BUILD_NUMBER KASETOFON_FEED_URL \
    KASETOFON_SPARKLE_PUBLIC_KEY SPARKLE_KEY_FILE KASETOFON_DOWNLOAD_BASE; do
    [[ -n "${!v:-}" ]] || die "$v is not set"
done
[[ -f "$SPARKLE_KEY_FILE" ]] || die "SPARKLE_KEY_FILE $SPARKLE_KEY_FILE not found"
[[ "$KASETOFON_BUILD_NUMBER" =~ ^[0-9]+$ ]] || die "KASETOFON_BUILD_NUMBER must be an integer"
if ! [[ "$KASETOFON_FEED_URL" =~ ^https://[^/]+/[^/] && "${KASETOFON_FEED_URL#https://}" != *//* ]]; then
    die "KASETOFON_FEED_URL is not a valid https URL: $KASETOFON_FEED_URL"
fi

VERSION="${KASETOFON_VERSION:-${VERSION:-$(sed -n 's/^VERSION="\${VERSION:-\([^}]*\)}"$/\1/p' "$ROOT/scripts/bundle.sh")}}"
[[ -n "$VERSION" ]] || die "could not determine version from scripts/bundle.sh"

cd "$ROOT"

OUT="$ROOT/build/release"
rm -rf "$OUT"
mkdir -p "$OUT"

log "Building signed Kasetofon.app ($VERSION, build $KASETOFON_BUILD_NUMBER)"
VERSION="$VERSION" \
BUILD_NUMBER="$KASETOFON_BUILD_NUMBER" \
OUT="$OUT" \
SIGN_IDENTITY="$SIGN_IDENTITY" \
SIGN_OPTIONS="--options runtime --timestamp" \
SPARKLE_FEED_URL="$KASETOFON_FEED_URL" \
SPARKLE_PUBLIC_KEY="$KASETOFON_SPARKLE_PUBLIC_KEY" \
"$ROOT/scripts/bundle.sh" release >/dev/null

APP="$OUT/Kasetofon.app"
BIN="$APP/Contents/MacOS/Kasetofon"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"

log "Verifying signature, hardened runtime, timestamp, architecture, and SDK linkage"
codesign --verify --strict --deep --verbose=2 "$APP" || die "invalid signature: $APP"
for binary in "$APP" "$BIN" \
    "$SPARKLE" "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" \
    "$SPARKLE/Versions/B/XPCServices/Installer.xpc" \
    "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"; do
    codesign --verify --strict --verbose=2 "$binary" || die "invalid signature: $binary"
    details="$(codesign -dv --verbose=4 "$binary" 2>&1)"
    grep -q '^Authority=Developer ID Application:' <<<"$details" || die "not signed with Developer ID: $binary"
    grep -q 'flags=.*runtime' <<<"$details" || die "hardened runtime missing: $binary"
    grep -q '^Timestamp=' <<<"$details" || die "secure timestamp missing: $binary"
done

lipo "$BIN" -verify_arch arm64 || die "$BIN is not arm64"
if otool -L "$BIN" | grep -q '/nix/store/'; then
    die "Kasetofon links libraries from /nix/store; build with /usr/bin first on PATH"
fi
sdk_major="$(otool -l "$BIN" | awk '/LC_BUILD_VERSION/{f=1} f && /sdk /{split($2,a,"."); print a[1]; exit}')"
if [[ -z "$sdk_major" || "$sdk_major" -lt 26 ]]; then
    die "Kasetofon linked with sdk ${sdk_major:-unknown}; expected macOS 26+ SDK for Liquid Glass"
fi

log "Notarizing and stapling Kasetofon.app"
"$HERE/notarize.sh" "$APP"
spctl --assess --type execute --verbose=2 "$APP"

DIST="$ROOT/build/dist"
rm -rf "$DIST"
mkdir -p "$DIST"

ZIP_NAME="Kasetofon-$VERSION.zip"
log "Creating Sparkle update archive ($ZIP_NAME)"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$ZIP_NAME"

SIGN_UPDATE="$(find "$ROOT/.build/artifacts" -path '*/bin/sign_update' -type f | head -n1)"
[[ -x "$SIGN_UPDATE" ]] || die "sign_update not found under .build/artifacts"
SIGNATURE="$("$SIGN_UPDATE" --ed-key-file "$SPARKLE_KEY_FILE" -p "$DIST/$ZIP_NAME")"
[[ -n "$SIGNATURE" ]] || die "sign_update produced no signature"
LENGTH="$(stat -f %z "$DIST/$ZIP_NAME")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$APP/Contents/Info.plist")"

META_VERSION="$KASETOFON_BUILD_NUMBER" META_SHORT="$VERSION" \
META_COMMIT="$(git -C "$ROOT" rev-parse HEAD)" META_URL="$KASETOFON_DOWNLOAD_BASE/$ZIP_NAME" \
META_LENGTH="$LENGTH" META_SIGNATURE="$SIGNATURE" META_MIN_OS="$MIN_OS" \
META_NOTES_FILE="${KASETOFON_NOTES_FILE:-}" \
python3 - "$DIST/sparkle.json" <<'EOF'
import json, os, sys, time
e = os.environ
notes_file = e.get("META_NOTES_FILE", "")
notes = open(notes_file, encoding="utf-8").read() if notes_file and os.path.isfile(notes_file) else ""
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump({
        "channel": "release",
        "version": e["META_VERSION"],
        "short_version": e["META_SHORT"],
        "commit": e["META_COMMIT"],
        "url": e["META_URL"],
        "length": int(e["META_LENGTH"]),
        "ed_signature": e["META_SIGNATURE"],
        "minimum_system_version": e["META_MIN_OS"],
        "published": time.strftime("%a, %d %b %Y %H:%M:%S +0000", time.gmtime()),
        "notes": notes,
    }, f, indent=2)
EOF

log "Creating signed and notarized DMG"
WORK="$(mktemp -d "$DIST/dmg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/stage"
ditto "$APP" "$WORK/stage/Kasetofon.app"
ln -s /Applications "$WORK/stage/Applications"

DMG_NAME="Kasetofon-$VERSION.dmg"
DMG="$DIST/$DMG_NAME"
hdiutil create -volname Kasetofon -fs APFS -format ULMO -srcfolder "$WORK/stage" "$DMG"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
codesign --verify --strict "$DMG"

"$HERE/notarize.sh" "$DMG"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
hdiutil verify "$DMG"

cp "$DMG" "$DIST/Kasetofon.dmg"
(cd "$DIST" && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256")
cat "$DIST/$DMG_NAME.sha256"
log "Done: $(ls "$DIST" | tr '\n' ' ')"
