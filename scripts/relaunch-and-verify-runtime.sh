#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

"$ROOT/scripts/run-local-app.sh"
"$ROOT/scripts/verify-desktop-runtime.sh"
