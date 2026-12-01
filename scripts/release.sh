#!/usr/bin/env bash
# Builds, signs, notarizes, packages and uploads a Masko Agent release.
#
#   scripts/release.sh dist               build + sign + notarize + DMG
#   scripts/release.sh sparkle-signature  print the Sparkle edSignature and length
#   scripts/release.sh upload             upload the DMG to gs://masco-public/masko-agent/
#
# Single steps: build, sign, notarize, dmg. Run `dist` once per release and
# reuse its artifact for the later steps.
#
# Crash symbols: after `dist`, run `make agent-upload-dsyms` in masko-core.
# It uploads the release build's masko.dSYM to PostHog as
# com.masko.agent.
#
# Masko Agent ships beside Masko for Mac, so nothing here may produce or
# touch Masko for Mac's names: the app is "Masko Agent.app" (executable
# `masko-agent`, bundle com.masko.agent), the DMG is
# Masko-Agent-<version>.dmg and it lives under the masko-agent/ path of the
# public bucket (https://assets.masko.ai/masko-agent/). The appcast is
# https://masko.ai/api/agent/appcast (SUFeedURL in Info.plist).
#
# Credentials come from the environment or ./.env: DEVELOPER_ID for signing;
# APPLE_ID, TEAM_ID and NOTARY_PASSWORD for notarization.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Masko Agent"
EXECUTABLE="masko-agent"
BUILD_DIR="$ROOT/build"
RELEASE_APP="$BUILD_DIR/release/$APP_NAME.app"
DMG="$BUILD_DIR/Masko-Agent.dmg"
# Set by cmd_build from `swift build --show-bin-path`: the folder moved from
# .build/apple to .build/out between Swift versions.
PRODUCTS=""
ENTITLEMENTS="$ROOT/Sources/masko-agent.entitlements"
BUCKET_PATH="gs://masco-public/masko-agent"
PUBLIC_URL="https://assets.masko.ai/masko-agent"

if [ -f "$ROOT/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/.env"
  set +a
fi

version() {
  /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Info.plist"
}

versioned_dmg_name() {
  echo "Masko-Agent-$(version).dmg"
}

require_identity() {
  local bundle_id executable
  bundle_id="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$ROOT/Info.plist")"
  executable="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$ROOT/Info.plist")"
  if [ "$bundle_id" != "com.masko.agent" ] || [ "$executable" != "$EXECUTABLE" ]; then
    echo "Info.plist is not Masko Agent's (bundle $bundle_id, executable $executable)." >&2
    exit 1
  fi
}

swift_release_build() {
  (cd "$ROOT" && swift build -c release --arch arm64 --arch x86_64 --product masko)
  (cd "$ROOT" && swift build -c release --arch arm64 --arch x86_64 --product hook-sender)
  (cd "$ROOT" && swift build -c release --arch arm64 --arch x86_64 --product masko-agent-mcp)
}

cmd_build() {
  require_identity
  echo "Building $APP_NAME (release)..."
  swift_release_build
  PRODUCTS="$(cd "$ROOT" && swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
  # Older SwiftPM's Bundle.module looks only beside the .app root; the bundle
  # lives in Contents/Resources, so point the accessor there and build again.
  # Newer SwiftPM already looks in resourceURL first.
  local accessor
  for accessor in "$PRODUCTS"/../../Intermediates.noindex/masko.build/Release/masko*.build/DerivedSources/resource_bundle_accessor.swift; do
    if [ -f "$accessor" ] && ! grep -q "Bundle.main.resourceURL" "$accessor"; then
      sed -i '' 's/Bundle.main.bundleURL/Bundle.main.resourceURL!/' "$accessor"
      swift_release_build
    fi
  done

  rm -rf "$RELEASE_APP"
  mkdir -p "$RELEASE_APP/Contents/MacOS" "$RELEASE_APP/Contents/Resources/Fonts" "$RELEASE_APP/Contents/Frameworks"
  cp "$PRODUCTS/masko" "$RELEASE_APP/Contents/MacOS/$EXECUTABLE"
  cp "$PRODUCTS/hook-sender" "$RELEASE_APP/Contents/MacOS/hook-sender"
  cp "$PRODUCTS/masko-agent-mcp" "$RELEASE_APP/Contents/MacOS/masko-agent-mcp"
  for binary in "$RELEASE_APP/Contents/MacOS/$EXECUTABLE" "$RELEASE_APP/Contents/MacOS/hook-sender" "$RELEASE_APP/Contents/MacOS/masko-agent-mcp"; do
    # One architecture per check: newer lipo refuses two after -verify_arch.
    { lipo "$binary" -verify_arch arm64 && lipo "$binary" -verify_arch x86_64; } >/dev/null || {
      echo "Release binary is not universal: $binary" >&2
      exit 1
    }
  done
  install_name_tool -add_rpath @loader_path/../Frameworks "$RELEASE_APP/Contents/MacOS/$EXECUTABLE" 2>/dev/null || true
  # Debug names go to build/release/dSYMs (for crash reports); the shipped
  # binaries drop them, about 40% of the app. Before signing: the
  # signature covers the stripped files.
  rm -rf "$BUILD_DIR/release/dSYMs"
  mkdir -p "$BUILD_DIR/release/dSYMs"
  for binary in "$RELEASE_APP/Contents/MacOS/$EXECUTABLE" "$RELEASE_APP/Contents/MacOS/hook-sender" "$RELEASE_APP/Contents/MacOS/masko-agent-mcp"; do
    dsymutil "$binary" -o "$BUILD_DIR/release/dSYMs/$(basename "$binary").dSYM" 2>/dev/null || true
    strip -x "$binary"
  done
  cp "$ROOT/Info.plist" "$RELEASE_APP/Contents/Info.plist"
  cp -R "$PRODUCTS/masko_masko.bundle" "$RELEASE_APP/Contents/Resources/"
  cp "$ROOT"/Sources/Resources/Fonts/*.ttf "$RELEASE_APP/Contents/Resources/Fonts/" 2>/dev/null || true
  cp "$ROOT/Sources/Resources/AppIcon.icns" "$RELEASE_APP/Contents/Resources/AppIcon.icns"
  cp -R "$PRODUCTS/Sparkle.framework" "$RELEASE_APP/Contents/Frameworks/"
  echo "Release built: $RELEASE_APP"
}

cmd_sign() {
  [ -n "${DEVELOPER_ID:-}" ] || { echo "DEVELOPER_ID is not set." >&2; exit 1; }
  [ -d "$RELEASE_APP" ] || cmd_build
  echo "Signing $APP_NAME..."
  # Inside out: Sparkle's XPC services, Updater.app and Autoupdate first.
  find "$RELEASE_APP/Contents/Frameworks" \
    \( -name "*.xpc" -o -name "*.app" -o -name "Autoupdate" -o -name "*.dylib" -o -name "*.framework" \) \
    -print0 | sort -rz | while IFS= read -r -d '' f; do
      codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$f"
    done
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$RELEASE_APP/Contents/MacOS/hook-sender"
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$RELEASE_APP/Contents/MacOS/masko-agent-mcp"
  codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" \
    --entitlements "$ENTITLEMENTS" "$RELEASE_APP"
  codesign --verify --deep --strict --verbose=2 "$RELEASE_APP"
}

require_notary() {
  if [ -z "${APPLE_ID:-}" ] || [ -z "${TEAM_ID:-}" ] || [ -z "${NOTARY_PASSWORD:-}" ]; then
    echo "APPLE_ID, TEAM_ID and NOTARY_PASSWORD are required to notarize." >&2
    exit 1
  fi
}

cmd_notarize() {
  require_notary
  local zip="$BUILD_DIR/Masko-Agent.zip"
  ditto -c -k --keepParent "$RELEASE_APP" "$zip"
  xcrun notarytool submit "$zip" --apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$NOTARY_PASSWORD" --wait
  xcrun stapler staple "$RELEASE_APP"
  rm -f "$zip"
}

cmd_dmg() {
  bash "$ROOT/scripts/create-dmg.sh" "$RELEASE_APP" "$DMG" "$APP_NAME" "$ROOT/scripts/dmg-background.py"
  if [ -n "${DEVELOPER_ID:-}" ]; then
    codesign --force --sign "$DEVELOPER_ID" "$DMG"
  fi
  if [ -n "${APPLE_ID:-}" ] && [ -n "${TEAM_ID:-}" ] && [ -n "${NOTARY_PASSWORD:-}" ]; then
    xcrun notarytool submit "$DMG" --apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$NOTARY_PASSWORD" --wait
    xcrun stapler staple "$DMG"
  fi
  echo "DMG created: $DMG"
}

cmd_sparkle_signature() {
  [ -f "$DMG" ] || { echo "No DMG at $DMG. Run: scripts/release.sh dist" >&2; exit 1; }
  local versioned="$BUILD_DIR/$(versioned_dmg_name)"
  cp "$DMG" "$versioned"
  "$ROOT/.build/artifacts/sparkle/Sparkle/bin/sign_update" "$versioned"
  echo "Versioned DMG: $versioned"
}

cmd_upload() {
  [ -f "$DMG" ] || { echo "No DMG at $DMG. Run: scripts/release.sh dist" >&2; exit 1; }
  local name
  name="$(versioned_dmg_name)"
  gsutil -h "Content-Type:application/x-apple-diskimage" \
    -h "Cache-Control:public, max-age=31536000, immutable" \
    cp "$DMG" "$BUCKET_PATH/$name"
  echo "Uploaded: $PUBLIC_URL/$name"
}

case "${1:-}" in
  build) cmd_build ;;
  sign) cmd_sign ;;
  notarize) cmd_notarize ;;
  dmg) cmd_dmg ;;
  dist) cmd_build; cmd_sign; cmd_notarize; cmd_dmg ;;
  sparkle-signature) cmd_sparkle_signature ;;
  upload) cmd_upload ;;
  *)
    sed -n '2,9p' "$0" >&2
    exit 2
    ;;
esac
