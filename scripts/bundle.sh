#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
CONFIG="${1:-debug}"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SDK_VERSION="$(xcrun --show-sdk-version)"
SDK_BUILD="$(xcrun --show-sdk-build-version)"
swift build -c "$CONFIG" --product Kasetofon \
  -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VERSION"
SPARKLE_SRC="$(find .build/artifacts -path '*Sparkle.xcframework/macos-*/Sparkle.framework' -maxdepth 6 -type d | head -n1)"
if [ -z "$SPARKLE_SRC" ] || [ ! -d "$SPARKLE_SRC" ]; then
  echo "error: Sparkle.framework not found under .build/artifacts" >&2
  exit 1
fi
APP="${OUT:-build}/Kasetofon.app"
rm -rf "$APP"
mkdir -p build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
if [ ! -f build/AppIcon.icns ] || [ scripts/make-icon.swift -nt build/AppIcon.icns ]; then
  swift scripts/make-icon.swift build/AppIcon.iconset >/dev/null
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$(swift build -c "$CONFIG" --show-bin-path)/Kasetofon" "$APP/Contents/MacOS/Kasetofon"
SPARKLE_DST="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE_SRC" "$SPARKLE_DST"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Kasetofon</string>
  <key>CFBundleDisplayName</key><string>Kasetofon</string>
  <key>CFBundleIdentifier</key><string>dev.nkl.kasetofon</string>
  <key>CFBundleExecutable</key><string>Kasetofon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>DTPlatformName</key><string>macosx</string>
  <key>DTPlatformVersion</key><string>$SDK_VERSION</string>
  <key>DTSDKName</key><string>macosx$SDK_VERSION</string>
  <key>DTSDKBuild</key><string>$SDK_BUILD</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Nikola Milojević. All rights reserved.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>dev.nkl.kasetofon.url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>kasetofon</string>
      </array>
    </dict>
    <dict>
      <key>CFBundleURLName</key><string>dev.nkl.kasetofon.spotify-url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>spotify</string>
      </array>
    </dict>
  </array>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key>
      <dict>
        <key>default</key><string>Open in Kasetofon</string>
      </dict>
      <key>NSMessage</key><string>openSpotifyLinkService</string>
      <key>NSPortName</key><string>Kasetofon</string>
      <key>NSSendTypes</key>
      <array>
        <string>NSStringPboardType</string>
        <string>public.utf8-plain-text</string>
        <string>public.url</string>
      </array>
    </dict>
  </array>
PLIST
if [ -n "${SPARKLE_FEED_URL:-}" ] && [ -n "${SPARKLE_PUBLIC_KEY:-}" ]; then
  cat >> "$APP/Contents/Info.plist" <<SPARKLE_PLIST
  <key>SUFeedURL</key><string>$SPARKLE_FEED_URL</string>
  <key>SUPublicEDKey</key><string>$SPARKLE_PUBLIC_KEY</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>
  <key>SUAllowsAutomaticUpdates</key><false/>
SPARKLE_PLIST
fi
cat >> "$APP/Contents/Info.plist" <<'PLIST_END'
</dict>
</plist>
PLIST_END

IDENTITY="${SIGN_IDENTITY:-$(cat .signing-identity 2>/dev/null || echo -)}"
if [ "$CONFIG" = "release" ] || [ -n "${SIGN_IDENTITY:-}" ]; then
  [ "$IDENTITY" != "-" ] || { echo "Refusing ad-hoc signing for release build. Set SIGN_IDENTITY or .signing-identity." >&2; exit 1; }
fi

sign_path() {
  target="$1"
  shift
  if [ "$CONFIG" = "release" ] || [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force ${SIGN_OPTIONS:-} "$@" --sign "$IDENTITY" "$target"
  else
    codesign --force ${SIGN_OPTIONS:-} "$@" --sign "$IDENTITY" "$target" >/dev/null 2>&1 \
      || codesign --force "$@" --sign - "$target"
  fi
}

# Sign inside-out: Sparkle helpers first (preserving Downloader.xpc entitlements), then framework, then app.
sign_path "$SPARKLE_DST/Versions/B/XPCServices/Installer.xpc"
sign_path "$SPARKLE_DST/Versions/B/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
sign_path "$SPARKLE_DST/Versions/B/Autoupdate"
sign_path "$SPARKLE_DST/Versions/B/Updater.app"
sign_path "$SPARKLE_DST"
sign_path "$APP"
echo "$APP"
