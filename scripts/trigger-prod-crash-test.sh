#!/usr/bin/env bash
set -euo pipefail

DEFAULTS_DOMAIN="${MASKO_CRASH_TEST_DEFAULTS_DOMAIN:-com.masko.agent}"
TRIGGER="prod_cli_crash_test"
PORT=""
TOKEN="${MASKO_HTTP_TOKEN:-}"
YES=0
KEEP_ENABLED=0

usage() {
  cat <<'EOF'
Usage:
  scripts/trigger-prod-crash-test.sh --yes [options]

Intentionally crashes the running production Masko app through the authenticated
local crash-test endpoint. The script enables the endpoint, sends one request,
then disables the endpoint again unless --keep-enabled is set.

Options:
  --yes                  Required. Confirms you intend to crash the app.
  --trigger NAME         Trigger label sent to PostHog. Default: prod_cli_crash_test.
  --port PORT            Local server port. Defaults to ~/.masko-agent/port.
  --token TOKEN          Local HTTP bearer token. Defaults to MASKO_HTTP_TOKEN,
                         Keychain, or ~/.masko-agent/http-api-token.
  --keep-enabled         Leave crash_test_endpoint_enabled set after the request.
  -h, --help             Show this help.

Example:
  scripts/trigger-prod-crash-test.sh --yes --trigger prod_cli_crash_test
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes)
      YES=1
      shift
      ;;
    --trigger)
      TRIGGER="${2:-}"
      shift 2
      ;;
    --trigger=*)
      TRIGGER="${1#*=}"
      shift
      ;;
    --port)
      PORT="${2:-}"
      shift 2
      ;;
    --port=*)
      PORT="${1#*=}"
      shift
      ;;
    --token)
      TOKEN="${2:-}"
      shift 2
      ;;
    --token=*)
      TOKEN="${1#*=}"
      shift
      ;;
    --keep-enabled)
      KEEP_ENABLED=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      echo "error: unexpected argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$YES" != "1" ]]; then
  echo "error: this script intentionally crashes Masko. Re-run with --yes to confirm." >&2
  usage >&2
  exit 1
fi

if [[ -z "$TRIGGER" || "$TRIGGER" == *[!a-zA-Z0-9_.:-]* ]]; then
  echo "error: --trigger may only contain letters, numbers, underscore, dot, colon, and dash." >&2
  exit 1
fi

if [[ -z "$PORT" ]]; then
  PORT_FILE="$HOME/.masko-agent/port"
  if [[ ! -f "$PORT_FILE" ]]; then
    echo "error: Masko Desktop port file not found. Launch Masko first." >&2
    exit 1
  fi
  PORT="$(tr -d '[:space:]' < "$PORT_FILE")"
fi

if [[ -z "$PORT" || "$PORT" == *[!0-9]* ]]; then
  echo "error: invalid port: $PORT" >&2
  exit 1
fi

if [[ -z "$TOKEN" ]]; then
  TOKEN="$(security find-generic-password -s com.masko.agent.event-bus -a http-api-token -w 2>/dev/null || true)"
fi
if [[ -z "$TOKEN" && -f "$HOME/.masko-agent/http-api-token" ]]; then
  TOKEN="$(tr -d '[:space:]' < "$HOME/.masko-agent/http-api-token")"
fi
if [[ -z "$TOKEN" ]]; then
  echo "error: missing local HTTP token. Set MASKO_HTTP_TOKEN or launch Masko once." >&2
  exit 1
fi

cleanup() {
  if [[ "$KEEP_ENABLED" != "1" ]]; then
    defaults delete "$DEFAULTS_DOMAIN" crash_test_endpoint_enabled >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

echo "Enabling one-shot production crash-test endpoint in $DEFAULTS_DOMAIN..."
defaults write "$DEFAULTS_DOMAIN" crash_test_endpoint_enabled -bool true

echo "Requesting deliberate crash on port $PORT with trigger '$TRIGGER'..."
curl -fsS -i \
  -X POST "http://127.0.0.1:$PORT/v1/debug/crash-test" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  --data "{\"trigger\":\"$TRIGGER\"}"

echo
if [[ "$KEEP_ENABLED" == "1" ]]; then
  echo "Crash request accepted. Endpoint remains enabled because --keep-enabled was set."
else
  echo "Crash request accepted. Endpoint will be disabled by this script."
fi
echo "Relaunch Masko after it exits. PostHog sends the native crash report on next launch."
