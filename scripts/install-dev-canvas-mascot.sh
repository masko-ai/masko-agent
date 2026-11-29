#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$DESKTOP_DIR/.." && pwd)"

# The mascot ID stays the first argument so existing calls keep working;
# the export itself only needs the canvas.
MASCOT_ID="${1:-ea2071d3-0c40-4f5a-8cbc-44363b5096e5}"
CANVAS_ID="${2:-a8c81215-35d8-461e-ac99-c59c55d0b1f5}"
SLUG="${3:-watermelon-axolotl-dev}"

ENV_FILE="$REPO_DIR/.env.local"
if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  set +a
fi

API_HOST="${MASKO_API_HOST:-https://api.masko.ai/v1}"
API_KEY="${MASKO_API_KEY:-${MASKO_PROD_API_KEY:-}}"
if [[ -z "$API_KEY" ]]; then
  echo "Missing MASKO_API_KEY or MASKO_PROD_API_KEY" >&2
  exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "Missing jq. Install jq before running this script." >&2
  exit 1
fi

PORT_FILE="$HOME/.masko-agent/port"
if [[ ! -f "$PORT_FILE" ]]; then
  echo "Masko Desktop port file not found. Launch the local app first." >&2
  exit 1
fi
PORT="$(tr -d '[:space:]' < "$PORT_FILE")"

HTTP_TOKEN="${MASKO_HTTP_TOKEN:-}"
if [[ -z "$HTTP_TOKEN" ]]; then
  HTTP_TOKEN="$(defaults read com.masko.agent.dev debug-http-api-token 2>/dev/null || true)"
fi
if [[ -z "$HTTP_TOKEN" ]]; then
  HTTP_TOKEN="$(defaults read com.masko.agent debug-http-api-token 2>/dev/null || true)"
fi
if [[ -z "$HTTP_TOKEN" ]]; then
  HTTP_TOKEN="$(defaults read masko debug-http-api-token 2>/dev/null || true)"
fi
if [[ -z "$HTTP_TOKEN" ]]; then
  echo "Missing local desktop HTTP token. Launch the app once or set MASKO_HTTP_TOKEN." >&2
  exit 1
fi

TMP_DIR="${TMPDIR:-/tmp}"
EXPORT_RESPONSE="$TMP_DIR/masko-dev-canvas-export-response.json"
CONFIG_FILE="$TMP_DIR/masko-dev-canvas-config.json"
REQUEST_FILE="$TMP_DIR/masko-dev-canvas-install-request.json"

echo "Fetching prod v1 canvas export..."
curl -fsS \
  "$API_HOST/canvases/$CANVAS_ID/export" \
  -H "Authorization: Bearer $API_KEY" \
  -o "$EXPORT_RESPONSE"

jq '.data // .' "$EXPORT_RESPONSE" > "$CONFIG_FILE"
jq -e '.version and .name and .initialNode and (.nodes | type == "array") and (.edges | type == "array")' "$CONFIG_FILE" >/dev/null

jq -n \
  --arg slug "$SLUG" \
  --slurpfile config "$CONFIG_FILE" \
  '{slug:$slug, activate:true, config:$config[0]}' \
  > "$REQUEST_FILE"

echo "Installing dev mascot into local desktop on port $PORT..."
curl -fsS \
  -X POST "http://127.0.0.1:$PORT/dev/mascots/install" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $HTTP_TOKEN" \
  --data-binary @"$REQUEST_FILE"

echo
echo "Installed dev mascot: $(jq -r '.name' "$CONFIG_FILE")"
echo "Slug: dev:$SLUG"
