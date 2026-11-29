#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

export MASKO_AGENT_BASE_URL="${MASKO_AGENT_BASE_URL:-https://masko.ai}"

echo "Launching local Masko Agent Dev against marketplace: $MASKO_AGENT_BASE_URL"
exec "$SCRIPT_DIR/run-local-app.sh"
