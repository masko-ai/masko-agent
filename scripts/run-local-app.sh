#!/usr/bin/env bash
set -euo pipefail

# Builds and launches the dev identity of Masko Agent: "Masko Agent Dev",
# com.masko.agent.dev, URL scheme masko-agent-dev. It never stops, replaces
# or reads Masko for Mac (process `masko`, com.masko.desktop).
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Masko Agent Dev"
APP="$ROOT/build/$APP_NAME.app"
BUNDLE_ID="com.masko.agent.dev"
DEFAULTS_SUITE="com.masko.agent"
EXECUTABLE="masko-agent"
BUILD_CONFIGURATION="${MASKO_BUILD_CONFIGURATION:-debug}"
LOG_DIR="$ROOT/build/logs"
LOG_STAMP="$(date +%Y%m%d-%H%M%S)"
STDOUT_LOG="$LOG_DIR/masko-agent-$LOG_STAMP.stdout.log"
STDERR_LOG="$LOG_DIR/masko-agent-$LOG_STAMP.stderr.log"
TIMELINE_LOG="$HOME/Library/Application Support/masko-agent/timeline-$(date -u +%Y%m%d).jsonl"

if [ "$BUILD_CONFIGURATION" != "debug" ] && [ "$BUILD_CONFIGURATION" != "release" ]; then
  echo "Invalid MASKO_BUILD_CONFIGURATION: $BUILD_CONFIGURATION (expected debug or release)" >&2
  exit 2
fi

BUILD_CONFIGURATION_FLAGS=()
if [ "$BUILD_CONFIGURATION" = "release" ]; then
  BUILD_CONFIGURATION_FLAGS=(--configuration release)
fi

echo "Building Masko Agent products ($BUILD_CONFIGURATION)..."
# No default C flags: `-include stdint.h` breaks the assembly files of
# PostHog's crash reporter on the current SDK. Extra flags still go in
# MASKO_SWIFT_BUILD_FLAGS.
SWIFT_BUILD_FLAGS=()
if [ -n "${MASKO_SWIFT_BUILD_FLAGS:-}" ]; then
  # shellcheck disable=SC2206
  SWIFT_BUILD_FLAGS+=(${MASKO_SWIFT_BUILD_FLAGS})
fi
swift build --package-path "$ROOT" ${BUILD_CONFIGURATION_FLAGS[@]+"${BUILD_CONFIGURATION_FLAGS[@]}"} ${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"} --product masko
swift build --package-path "$ROOT" ${BUILD_CONFIGURATION_FLAGS[@]+"${BUILD_CONFIGURATION_FLAGS[@]}"} ${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"} --product hook-sender
swift build --package-path "$ROOT" ${BUILD_CONFIGURATION_FLAGS[@]+"${BUILD_CONFIGURATION_FLAGS[@]}"} ${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"} --product masko-agent-mcp

BIN_DIR="$(swift build --package-path "$ROOT" ${BUILD_CONFIGURATION_FLAGS[@]+"${BUILD_CONFIGURATION_FLAGS[@]}"} ${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"} --show-bin-path)"
MASKO="$BIN_DIR/masko"
HOOK_SENDER="$BIN_DIR/hook-sender"
MCP_BRIDGE="$BIN_DIR/masko-agent-mcp"
RESOURCE_BUNDLE="$BIN_DIR/masko_masko.bundle"
SPARKLE_FRAMEWORK="$BIN_DIR/Sparkle.framework"

test -x "$MASKO" || { echo "Missing masko binary: $MASKO" >&2; exit 1; }
test -x "$HOOK_SENDER" || { echo "Missing hook-sender binary: $HOOK_SENDER" >&2; exit 1; }
test -x "$MCP_BRIDGE" || { echo "Missing masko-agent-mcp binary: $MCP_BRIDGE" >&2; exit 1; }
test -d "$RESOURCE_BUNDLE" || { echo "Missing resource bundle: $RESOURCE_BUNDLE" >&2; exit 1; }
test -d "$SPARKLE_FRAMEWORK" || { echo "Missing Sparkle framework: $SPARKLE_FRAMEWORK" >&2; exit 1; }

echo "Assembling $APP..."
mkdir -p \
  "$APP/Contents/MacOS" \
  "$APP/Contents/Resources" \
  "$APP/Contents/Resources/Fonts" \
  "$APP/Contents/Frameworks"

rm -rf \
  "$APP/Contents/MacOS" \
  "$APP/Contents/Resources/masko_masko.bundle" \
  "$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/MacOS"

PLIST="$APP/Contents/Info.plist"
cp "$ROOT/Info.plist" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $EXECUTABLE" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :MaskoLocalBuildConfiguration string $BUILD_CONFIGURATION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLName $BUNDLE_ID" "$PLIST"
/usr/libexec/PlistBuddy -c "Delete :CFBundleURLTypes:0:CFBundleURLSchemes" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string masko-agent-dev" "$PLIST"
if [ "${MASKO_REGISTER_PROD_SCHEME:-0}" = "1" ]; then
  # Masko Agent's release scheme, never Masko for Mac's `masko`.
  /usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:1 string masko-agent" "$PLIST"
fi
cp "$MASKO" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$HOOK_SENDER" "$APP/Contents/MacOS/hook-sender"
# The app copies this to ~/.masko-agent/bin/ at launch (codesign --deep
# below signs it with the app).
cp "$MCP_BRIDGE" "$APP/Contents/MacOS/masko-agent-mcp"
cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"
cp -R "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/"

if compgen -G "$ROOT/Sources/Resources/Fonts/*.ttf" >/dev/null; then
  cp "$ROOT"/Sources/Resources/Fonts/*.ttf "$APP/Contents/Resources/Fonts/"
fi
if [ -f "$ROOT/Sources/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Sources/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

if ! otool -l "$APP/Contents/MacOS/$EXECUTABLE" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/$EXECUTABLE"
fi

SIGN_IDENTITY="${MASKO_LOCAL_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' \
    | head -n 1)"
fi
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' \
    | head -n 1)"
fi

if [ -n "$SIGN_IDENTITY" ]; then
  echo "Signing local app with $SIGN_IDENTITY..."
  codesign --force --deep --sign "$SIGN_IDENTITY" "$APP" >/dev/null
else
  echo "Signing local app ad-hoc..."
  codesign --force --deep --sign - "$APP" >/dev/null
fi

# Only Masko Agent's own process: Masko for Mac (`masko`) keeps running.
echo "Stopping previous Masko Agent builds..."
pkill -x "$EXECUTABLE" 2>/dev/null || true
for _ in {1..50}; do
  if ! pgrep -x "$EXECUTABLE" >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done
if pgrep -x "$EXECUTABLE" >/dev/null 2>&1; then
  echo "Previous Masko Agent process is still exiting; refusing to start a second app instance." >&2
  exit 1
fi

if [ "${MASKO_RESET_ACCESSIBILITY:-0}" = "1" ]; then
  echo "Resetting local Accessibility prompt flags..."
  defaults delete "$DEFAULTS_SUITE" accessibilityPromptShown 2>/dev/null || true
  defaults delete "$DEFAULTS_SUITE" accessibilityDenied 2>/dev/null || true
  tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || true
else
  echo "Keeping local Accessibility approval. Set MASKO_RESET_ACCESSIBILITY=1 to reset it."
fi

echo "Launching $APP..."
mkdir -p "$LOG_DIR"
OPEN_ARGS=(-n -o "$STDOUT_LOG" --stderr "$STDERR_LOG")
if [ -n "${MASKO_AGENT_RELAY_URL:-}" ]; then
  OPEN_ARGS+=(--env "MASKO_AGENT_RELAY_URL=$MASKO_AGENT_RELAY_URL")
fi
if [ -n "${MASKO_AGENT_DEFAULT_CANVAS_ID:-}" ]; then
  OPEN_ARGS+=(--env "MASKO_AGENT_DEFAULT_CANVAS_ID=$MASKO_AGENT_DEFAULT_CANVAS_ID")
fi
if [ -n "${MASKO_AGENT_BASE_URL:-}" ]; then
  OPEN_ARGS+=(--env "MASKO_AGENT_BASE_URL=$MASKO_AGENT_BASE_URL")
fi
if [ "${MASKO_DEVELOPER_TIMELINE_STDOUT:-0}" = "1" ]; then
  # Mirrors the canonical JSONL developer timeline to stdout.
  OPEN_ARGS+=(--env "MASKO_DEVELOPER_TIMELINE_STDOUT=1")
fi
if [ "${MASKO_DEVELOPER_TIMELINE_DIAGNOSTIC:-0}" = "1" ]; then
  OPEN_ARGS+=(--env "MASKO_DEVELOPER_TIMELINE_DIAGNOSTIC=1")
fi
if [ "${MASKO_VERBOSE_PHYSICS_LOGS:-0}" = "1" ]; then
  OPEN_ARGS+=(--env "MASKO_VERBOSE_PHYSICS_LOGS=1")
fi
if [ "${MASKO_VERBOSE_SWIFTUI_CHANGES:-0}" = "1" ]; then
  OPEN_ARGS+=(--env "MASKO_VERBOSE_SWIFTUI_CHANGES=1")
fi
if [ "${MASKO_TRAFFIC_CAPTURE:-0}" = "1" ]; then
  OPEN_ARGS+=(--env "MASKO_TRAFFIC_CAPTURE=1")
fi
if [ -n "${MASKO_AGENT_TOUR:-}" ]; then
  OPEN_ARGS+=(--env "MASKO_AGENT_TOUR=$MASKO_AGENT_TOUR")
fi
open "${OPEN_ARGS[@]}" "$APP"
echo "Launched $APP"
echo "stdout log: $STDOUT_LOG"
echo "stderr log: $STDERR_LOG"
echo "developer timeline: $TIMELINE_LOG (core + detail)"
echo "diagnostic timeline events: set MASKO_DEVELOPER_TIMELINE_DIAGNOSTIC=1 to enable"
if [ "${MASKO_VERBOSE_PHYSICS_LOGS:-0}" = "1" ]; then
  echo "physics clock transition logs: enabled"
else
  echo "physics clock transition logs: set MASKO_VERBOSE_PHYSICS_LOGS=1 to enable"
fi
if [ "${MASKO_VERBOSE_SWIFTUI_CHANGES:-0}" = "1" ]; then
  echo "SwiftUI change logs: enabled"
else
  echo "SwiftUI change logs: set MASKO_VERBOSE_SWIFTUI_CHANGES=1 to enable"
fi
if [ -n "${MASKO_AGENT_BASE_URL:-}" ]; then
  echo "web base url: $MASKO_AGENT_BASE_URL"
fi
if [ "${MASKO_REGISTER_PROD_SCHEME:-0}" = "1" ]; then
  echo "registered prod URL scheme: masko-agent"
fi
