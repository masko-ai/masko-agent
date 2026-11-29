#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG_DIR="$ROOT/build/logs"
PORT_FILE="$HOME/.masko-agent/port"
OWNER_FILE="$HOME/.masko-agent/port-owner"
STDOUT_LOG="${1:-}"
STDERR_LOG="${2:-}"
VERIFY_TMP="$(mktemp -d)"
STATE_FILE="$VERIFY_TMP/desktop-state.json"

cleanup() {
  rm -rf "$VERIFY_TMP"
}
trap cleanup EXIT

fail() {
  printf 'Runtime verification failed: %s\n' "$1" >&2
  exit 1
}

latest_log() {
  local suffix="$1"
  local newest=""
  local candidate
  shopt -s nullglob
  for candidate in "$LOG_DIR"/*"$suffix"; do
    if [ -z "$newest" ] || [ "$candidate" -nt "$newest" ]; then
      newest="$candidate"
    fi
  done
  shopt -u nullglob
  printf '%s' "$newest"
}

if [ -z "$STDOUT_LOG" ]; then
  STDOUT_LOG="$(latest_log '.stdout.log')"
fi
if [ -z "$STDERR_LOG" ] && [ -n "$STDOUT_LOG" ]; then
  STDERR_LOG="${STDOUT_LOG%.stdout.log}.stderr.log"
fi

[ -f "$STDOUT_LOG" ] || fail "stdout log not found. Relaunch with scripts/run-local-app.sh first."
[ -f "$STDERR_LOG" ] || fail "stderr log not found: $STDERR_LOG"

TOKEN="${MASKO_HTTP_TOKEN:-}"
if [ -z "$TOKEN" ]; then
  TOKEN="$(defaults read com.masko.agent.dev debug-http-api-token 2>/dev/null || true)"
fi
if [ -z "$TOKEN" ]; then
  TOKEN="$(defaults read com.masko.agent debug-http-api-token 2>/dev/null || true)"
fi
if [ -z "$TOKEN" ]; then
  TOKEN="$(security find-generic-password \
    -s com.masko.agent.event-bus \
    -a http-api-token \
    -w 2>/dev/null || true)"
fi
if [ -z "$TOKEN" ] && [ -f "$HOME/.masko-agent/http-api-token" ]; then
  TOKEN="$(tr -d '[:space:]' < "$HOME/.masko-agent/http-api-token")"
fi
[ -n "$TOKEN" ] || fail "local HTTP token is unavailable"

PORT=""
OWNER=""
for _ in $(seq 1 100); do
  if [ -f "$PORT_FILE" ] && [ -f "$OWNER_FILE" ]; then
    PORT="$(tr -d '[:space:]' < "$PORT_FILE")"
    OWNER="$(tr -d '[:space:]' < "$OWNER_FILE")"
    if [[ "$PORT" =~ ^[0-9]+$ ]] \
      && [[ "$OWNER" =~ ^[0-9]+$ ]] \
      && kill -0 "$OWNER" 2>/dev/null \
      && curl -fsS --max-time 1 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
      break
    fi
  fi
  PORT=""
  OWNER=""
  sleep 0.2
done
[ -n "$PORT" ] || fail "the relaunched process did not publish a healthy owned port within 20 seconds"

for _ in $(seq 1 100); do
  if curl -fsS --max-time 1 \
    "http://127.0.0.1:$PORT/v1/debug/desktop-state" \
    -H "Authorization: Bearer $TOKEN" \
    -o "$STATE_FILE" 2>/dev/null; then
    REFRESHED="$(plutil -extract runtime.ideStatusRefreshCompleted raw -o - "$STATE_FILE" 2>/dev/null || true)"
    if [ "$REFRESHED" = "true" ]; then
      break
    fi
  fi
  sleep 0.2
done

STATUS="$(plutil -extract status raw -o - "$STATE_FILE" 2>/dev/null || true)"
LIFECYCLE="$(plutil -extract runtime.localServerLifecycle raw -o - "$STATE_FILE" 2>/dev/null || true)"
SNAPSHOT_PORT="$(plutil -extract runtime.localServerPort raw -o - "$STATE_FILE" 2>/dev/null || true)"
CODEX_ROUTE="$(plutil -extract runtime.hookRoutes.codex-cli raw -o - "$STATE_FILE" 2>/dev/null || true)"
UNKNOWN_ROUTE="$(plutil -extract runtime.hookRoutes.masko-verifier-unknown raw -o - "$STATE_FILE" 2>/dev/null || true)"
IDE_FAILURES="$(plutil -extract runtime.ideProbeFailureCount raw -o - "$STATE_FILE" 2>/dev/null || true)"

[ "$STATUS" = "ok" ] || fail "debug runtime snapshot is unavailable"
[ "$LIFECYCLE" = "running" ] || fail "LocalServer lifecycle is '$LIFECYCLE', expected 'running'"
[ "$SNAPSHOT_PORT" = "$PORT" ] || fail "runtime port $SNAPSHOT_PORT does not match owned port $PORT"
case "$CODEX_ROUTE" in
  active|inactive) ;;
  *) fail "Codex hook route is '$CODEX_ROUTE', expected active or inactive" ;;
esac
[ "$UNKNOWN_ROUTE" = "unknown" ] || fail "unknown hook route was classified as '$UNKNOWN_ROUTE'"

if [ "$IDE_FAILURES" != "0" ] && [ "${MASKO_ALLOW_IDE_PROBE_FAILURES:-0}" != "1" ]; then
  fail "$IDE_FAILURES IDE extension probe(s) failed; inspect runtime.ideExtensions or set MASKO_ALLOW_IDE_PROBE_FAILURES=1"
fi

SERVER_READY_COUNT="$(grep -c '\[masko-agent\] Server listening on port' "$STDOUT_LOG" || true)"
[ "$SERVER_READY_COUNT" = "1" ] || fail "expected one server-ready log, found $SERVER_READY_COUNT"

if grep -Eq '\[masko-agent\] Port [0-9]+ (failed|waiting):.*Address already in use' "$STDOUT_LOG"; then
  fail "startup fell back from an occupied port"
fi
if grep -q 'dropped unclaimed hook' "$STDERR_LOG"; then
  fail "legacy unclaimed-hook log spam is still present"
fi
if grep -q '\[masko-agent\] Hook received:' "$STDOUT_LOG"; then
  fail "legacy per-hook receipt logging is still present"
fi
if grep -Eq '\[PerfMonitor\] WARNING: (setFrameOrigin|viewBody\.StateMachineView)' "$STDOUT_LOG"; then
  fail "invalid frame-rate or body-rate warning is still present"
fi
if grep -Eq '(OverlayStateMachineView|NotificationsHUDView|StatsOverlayView): .*changed' "$STDOUT_LOG"; then
  fail "verbose SwiftUI change tracing is still enabled by default"
fi
if grep -Eqi 'Fatal error:|Terminating app due to uncaught exception|EXC_BAD_ACCESS|Termination Reason:' \
  "$STDOUT_LOG" "$STDERR_LOG"; then
  fail "the relaunched app emitted a fatal or crash signature"
fi
if ! grep -Eq '\[masko-agent\] IDE extension status .* failed=[0-9]+' "$STDOUT_LOG"; then
  fail "IDE extension status summary is missing"
fi
kill -0 "$OWNER" 2>/dev/null || fail "the relaunched process exited during verification"

printf 'Masko Desktop runtime verification passed.\n'
printf '  process: %s\n' "$OWNER"
printf '  LocalServer: %s on port %s\n' "$LIFECYCLE" "$PORT"
printf '  Codex hook route: %s\n' "$CODEX_ROUTE"
printf '  unknown hook route: %s\n' "$UNKNOWN_ROUTE"
printf '  IDE probe failures: %s\n' "$IDE_FAILURES"
printf '  stdout: %s\n' "$STDOUT_LOG"
printf '  stderr: %s\n' "$STDERR_LOG"
printf '  connector states: '
plutil -extract runtime.connectors json -o - "$STATE_FILE"
printf '  IDE states: '
plutil -extract runtime.ideExtensions json -o - "$STATE_FILE"
