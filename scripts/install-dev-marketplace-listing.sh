#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$DESKTOP_DIR/.." && pwd)"

LISTING_ID="${1:-}"
SLUG_OVERRIDE="${2:-}"

if [[ -z "$LISTING_ID" ]]; then
  echo "Usage: $0 <prod-listing-id> [dev-slug]" >&2
  exit 1
fi

ENV_FILE="$REPO_DIR/.env.local"
if [[ -f "$ENV_FILE" ]]; then
  set -a
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  set +a
fi

WEB_HOST="${MASKO_WEB_HOST:-https://masko.ai}"
API_KEY="${MASKO_PROD_API_KEY:-${MASKO_API_KEY:-}}"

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
  echo "Missing local desktop HTTP token. Launch the dev app once or set MASKO_HTTP_TOKEN." >&2
  exit 1
fi

TMP_DIR="${TMPDIR:-/tmp}"
RESPONSE_FILE="$TMP_DIR/masko-dev-marketplace-listing-response.json"
CONFIG_FILE="$TMP_DIR/masko-dev-marketplace-listing-config.json"
REQUEST_FILE="$TMP_DIR/masko-dev-marketplace-listing-install-request.json"

echo "Fetching prod marketplace listing config..."
CURL_ARGS=(
  -fsS
  "$WEB_HOST/api/marketplace/listings/$LISTING_ID/config?target=macos"
  -o "$RESPONSE_FILE"
)
if [[ -n "$API_KEY" ]]; then
  CURL_ARGS+=(-H "Authorization: Bearer $API_KEY")
else
  echo "No MASKO_PROD_API_KEY or MASKO_API_KEY set; this only works for open delivery listings."
fi
curl "${CURL_ARGS[@]}"

jq '.playableConfig // .playable_config // .config // .delivery.runtimeGraph // .delivery.runtime_graph // .' \
  "$RESPONSE_FILE" > "$CONFIG_FILE"
jq -e '.version and .name and .initialNode and (.nodes | type == "array") and (.edges | type == "array")' "$CONFIG_FILE" >/dev/null

LISTING_SLUG="$(jq -r '.slug // empty' "$RESPONSE_FILE")"
if [[ -n "$SLUG_OVERRIDE" ]]; then
  SLUG="$SLUG_OVERRIDE"
elif [[ -n "$LISTING_SLUG" ]]; then
  SLUG="prod-$LISTING_SLUG"
else
  SLUG="prod-listing-$LISTING_ID"
fi

jq -n \
  --arg slug "$SLUG" \
  --slurpfile config "$CONFIG_FILE" \
  '{slug:$slug, activate:true, config:$config[0]}' \
  > "$REQUEST_FILE"

echo "Installing prod listing into local dev desktop on port $PORT..."
curl -fsS \
  -X POST "http://127.0.0.1:$PORT/dev/mascots/install" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $HTTP_TOKEN" \
  --data-binary @"$REQUEST_FILE"

echo
echo "Installed dev mascot from prod listing: $(jq -r '.name' "$CONFIG_FILE")"
echo "Prod listing id: $LISTING_ID"
echo "Dev slug: dev:$SLUG"
