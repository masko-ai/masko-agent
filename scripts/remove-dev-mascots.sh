#!/usr/bin/env bash
set -euo pipefail

SLUG="${1:-}"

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

if [[ -n "$SLUG" ]]; then
  BODY="$(jq -n --arg slug "$SLUG" '{slug:$slug}')"
else
  BODY="{}"
fi

curl -fsS \
  -X POST "http://127.0.0.1:$PORT/dev/mascots/remove" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $HTTP_TOKEN" \
  --data "$BODY"

echo
if [[ -n "$SLUG" ]]; then
  echo "Removed dev mascot slug: dev:$SLUG"
else
  echo "Removed all dev mascots"
fi
