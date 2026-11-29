#!/usr/bin/env bash
# Checks the Masko Agent Info.plist version against the latest entry of
# Masko Agent's appcast in masko-core (`lib/agent-releases.ts`, served at
# https://masko.ai/api/agent/appcast). Run it before and after a release.
# Never compares against Masko for Mac's `lib/desktop-releases.ts`.
set -euo pipefail

DESKTOP_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_REPO="${MASCO_REPO:-${MASKO_CORE_REPO:-}}"
if [ ! -f "$CORE_REPO/lib/agent-releases.ts" ]; then
  CORE_REPO="$(cd "$DESKTOP_REPO/../masko-core" 2>/dev/null && pwd || true)"
fi
if [ ! -f "$CORE_REPO/lib/agent-releases.ts" ]; then
  echo "Could not find lib/agent-releases.ts in the masko-core sibling repository." >&2
  exit 1
fi

MODE="${1:---expect-new-version}"
if [ "$MODE" != "--expect-new-version" ] && [ "$MODE" != "--appcast-current" ]; then
  echo "Usage: $0 [--expect-new-version|--appcast-current]" >&2
  exit 1
fi

desktop_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DESKTOP_REPO/Info.plist")
desktop_build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DESKTOP_REPO/Info.plist")
appcast_version=$(awk -F"'" '/version:/{print $2; exit}' "$CORE_REPO/lib/agent-releases.ts")
appcast_build=$(awk -F"'" '/build:/{print $2; exit}' "$CORE_REPO/lib/agent-releases.ts")

if [ -z "$appcast_version" ] || [ -z "$appcast_build" ]; then
  echo "Could not read the latest Masko Agent appcast version." >&2
  exit 1
fi

if [ "$MODE" = "--appcast-current" ]; then
  if [ "$desktop_version" != "$appcast_version" ] || [ "$desktop_build" != "$appcast_build" ]; then
    echo "Masko Agent Info.plist ($desktop_version build $desktop_build) does not match the appcast ($appcast_version build $appcast_build)." >&2
    exit 1
  fi
  echo "Masko Agent Info.plist matches appcast $desktop_version build $desktop_build."
  exit 0
fi

if [ "$desktop_version" = "$appcast_version" ] || [ "$desktop_build" -le "$appcast_build" ]; then
  echo "Bump Info.plist before release. Masko Agent is $desktop_version build $desktop_build; the current appcast is $appcast_version build $appcast_build." >&2
  exit 1
fi

echo "Release version checks passed for Masko Agent $desktop_version build $desktop_build."
