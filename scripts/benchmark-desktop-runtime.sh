#!/usr/bin/env bash
set -euo pipefail

export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LABEL=""
DURATION=60
REPEATS=3
WARMUP=10
SAMPLE_SECONDS=10
PID=""
OUTPUT_DIR=""

usage() {
  printf '%s\n' \
    "Usage: scripts/benchmark-desktop-runtime.sh --label LABEL [options]" \
    "" \
    "Records a reproducible performance snapshot of one already-configured" \
    "Masko Release state. This script never changes app settings." \
    "" \
    "Options:" \
    "  --label LABEL       Required state name, for example overlay-idle." \
    "  --pid PID           Measure a specific Masko process." \
    "  --duration SECONDS  Seconds per repeat (default: 60)." \
    "  --repeats COUNT     Repeat count (default: 3)." \
    "  --warmup SECONDS    Settle time before measuring (default: 10)." \
    "  --sample-seconds N  Stack sample duration, 0 disables (default: 10)." \
    "  --output DIR        Output directory (default: build/performance/...)." \
    "  -h, --help          Show this help."
}

require_nonnegative_integer() {
  local name="$1"
  local value="$2"
  if ! [[ "$value" =~ ^[0-9]+$ ]]; then
    printf 'Invalid %s: %s\n' "$name" "$value" >&2
    exit 2
  fi
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --label) LABEL="${2:-}"; shift 2 ;;
    --pid) PID="${2:-}"; shift 2 ;;
    --duration) DURATION="${2:-}"; shift 2 ;;
    --repeats) REPEATS="${2:-}"; shift 2 ;;
    --warmup) WARMUP="${2:-}"; shift 2 ;;
    --sample-seconds) SAMPLE_SECONDS="${2:-}"; shift 2 ;;
    --output) OUTPUT_DIR="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$LABEL" ] || ! [[ "$LABEL" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
  printf '%s\n' '--label is required and may contain letters, digits, dots, underscores, and hyphens.' >&2
  exit 2
fi
require_nonnegative_integer duration "$DURATION"
require_nonnegative_integer repeats "$REPEATS"
require_nonnegative_integer warmup "$WARMUP"
require_nonnegative_integer sample-seconds "$SAMPLE_SECONDS"
if [ "$DURATION" -eq 0 ] || [ "$REPEATS" -eq 0 ]; then
  printf '%s\n' 'duration and repeats must be greater than zero.' >&2
  exit 2
fi

if [ -z "$PID" ]; then
  # Masko Agent's process only; `masko` is Masko for Mac.
  PROCESS_IDS="$(pgrep -x masko-agent 2>/dev/null || true)"
  PROCESS_COUNT="$(printf '%s\n' "$PROCESS_IDS" | awk 'NF { count += 1 } END { print count + 0 }')"
  if [ "$PROCESS_COUNT" -ne 1 ]; then
    printf 'Expected one Masko process, found %s: %s\n' \
      "$PROCESS_COUNT" "$(printf '%s' "$PROCESS_IDS" | tr '\n' ' ')" >&2
    exit 1
  fi
  PID="$(printf '%s\n' "$PROCESS_IDS" | awk 'NF { print; exit }')"
fi

if ! kill -0 "$PID" 2>/dev/null; then
  printf 'Process %s is not running.\n' "$PID" >&2
  exit 1
fi

BINARY_PATH="$(lsof -a -p "$PID" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1)"
if [ -z "$BINARY_PATH" ]; then
  printf 'Could not resolve the binary for process %s.\n' "$PID" >&2
  exit 1
fi

APP_BUNDLE=""
LOCAL_BUILD_CONFIGURATION=unknown
case "$BINARY_PATH" in
  *"/Contents/MacOS/"*)
    APP_BUNDLE="${BINARY_PATH%/Contents/MacOS/*}"
    INFO_PLIST="$APP_BUNDLE/Contents/Info.plist"
    if [ -f "$INFO_PLIST" ]; then
      LOCAL_BUILD_CONFIGURATION="$(/usr/libexec/PlistBuddy -c 'Print :MaskoLocalBuildConfiguration' "$INFO_PLIST" 2>/dev/null || printf unknown)"
    fi
    ;;
esac
case "$BINARY_PATH:$LOCAL_BUILD_CONFIGURATION" in
  *"/.build/"*"/debug/":*|*"/build/Masko Agent Dev.app/Contents/MacOS/"*:debug)
    printf '%s\n' 'Refusing to benchmark a Debug build. Relaunch the packaged Release app first.' >&2
    exit 1
    ;;
esac

if [ -z "$OUTPUT_DIR" ]; then
  OUTPUT_DIR="$ROOT/build/performance/desktop-runtime-$(date +%Y%m%d-%H%M%S)-$LABEL"
fi
mkdir -p "$OUTPUT_DIR/runtime-status"

SAMPLES="$OUTPUT_DIR/samples.csv"
SUMMARY="$OUTPUT_DIR/summary.tsv"
REPORT="$OUTPUT_DIR/report.md"
printf 'repeat,second,timestamp,cpu_pct,rss_kb\n' > "$SAMPLES"

APP_VERSION=unknown
APP_BUILD=unknown
if [ -n "$APP_BUNDLE" ] && [ -f "$APP_BUNDLE/Contents/Info.plist" ]; then
  APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || printf unknown)"
  APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || printf unknown)"
fi

{
  printf 'timestamp=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'label=%s\n' "$LABEL"
  printf 'pid=%s\n' "$PID"
  printf 'binary_path=%s\n' "$BINARY_PATH"
  printf 'binary_sha256=%s\n' "$(shasum -a 256 "$BINARY_PATH" | awk '{print $1}')"
  printf 'app_version=%s\n' "$APP_VERSION"
  printf 'app_build=%s\n' "$APP_BUILD"
  printf 'local_build_configuration=%s\n' "$LOCAL_BUILD_CONFIGURATION"
  printf 'git_revision=%s\n' "$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || printf unknown)"
  printf 'duration_seconds=%s\n' "$DURATION"
  printf 'repeats=%s\n' "$REPEATS"
  printf 'warmup_seconds=%s\n' "$WARMUP"
  printf 'stack_sample_seconds=%s\n' "$SAMPLE_SECONDS"
  printf 'macos=%s\n' "$(sw_vers -productVersion)"
  printf 'hardware_model=%s\n' "$(sysctl -n hw.model 2>/dev/null || printf unknown)"
  printf 'logical_cpu_count=%s\n' "$(sysctl -n hw.logicalcpu 2>/dev/null || printf unknown)"
  printf 'power_source=%s\n' "$(pmset -g batt 2>/dev/null | head -n 1 | tr -d '\r')"
} > "$OUTPUT_DIR/metadata.txt"

capture_runtime_status() {
  local token port
  token="$(security find-generic-password -s com.masko.agent.event-bus -a http-api-token -w 2>/dev/null || true)"
  if [ -z "$token" ] && [ -f "$HOME/.masko-agent/http-api-token" ]; then
    token="$(tr -d '[:space:]' < "$HOME/.masko-agent/http-api-token")"
  fi
  port="$(tr -d '[:space:]' < "$HOME/.masko-agent/port" 2>/dev/null || true)"
  if [ -n "$token" ] && [[ "$port" =~ ^[0-9]+$ ]]; then
    curl -fsS --max-time 2 "http://127.0.0.1:$port/v1/debug/sessions" \
      -H "Authorization: Bearer $token" \
      -o "$OUTPUT_DIR/runtime-status/sessions.json" 2>/dev/null || true
  fi
}

capture_runtime_status
top -l 1 -pid "$PID" \
  -stats pid,cpu,mem,threads,ports,faults,cow,msgsent,msgrecv,sysbsd,csw,pageins,idlew,power,state,time \
  > "$OUTPUT_DIR/scheduler-before.txt"

if [ "$WARMUP" -gt 0 ]; then
  printf 'Settling %s for %ss...\n' "$LABEL" "$WARMUP"
  sleep "$WARMUP"
fi

for repeat in $(seq 1 "$REPEATS"); do
  printf 'Measuring %s, repeat %s/%s (%ss)...\n' "$LABEL" "$repeat" "$REPEATS" "$DURATION"
  for second in $(seq 1 "$DURATION"); do
    measurement="$(ps -p "$PID" -o %cpu=,rss= | awk 'NF >= 2 { print $1 "," $2 }')"
    if [ -z "$measurement" ]; then
      printf 'Masko process %s exited during measurement.\n' "$PID" >&2
      exit 1
    fi
    printf '%s,%s,%s,%s\n' \
      "$repeat" "$second" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$measurement" >> "$SAMPLES"
    sleep 1
  done
done

capture_runtime_status
top -l 1 -pid "$PID" \
  -stats pid,cpu,mem,threads,ports,faults,cow,msgsent,msgrecv,sysbsd,csw,pageins,idlew,power,state,time \
  > "$OUTPUT_DIR/scheduler-after.txt"
vmmap --summary "$PID" > "$OUTPUT_DIR/vmmap-summary.txt" 2>&1 || true

if [ "$SAMPLE_SECONDS" -gt 0 ]; then
  printf 'Capturing a %ss stack sample...\n' "$SAMPLE_SECONDS"
  sample "$PID" "$SAMPLE_SECONDS" -file "$OUTPUT_DIR/stacks.sample.txt" >/dev/null 2>&1 || true
fi

CPU_SORTED="$OUTPUT_DIR/.cpu-sorted"
RSS_SORTED="$OUTPUT_DIR/.rss-sorted"
awk -F, 'NR > 1 { print $4 }' "$SAMPLES" | sort -n > "$CPU_SORTED"
awk -F, 'NR > 1 { print $5 }' "$SAMPLES" | sort -n > "$RSS_SORTED"
COUNT="$(wc -l < "$CPU_SORTED" | tr -d ' ')"
percentile() {
  local file="$1" fraction="$2" index
  index="$(awk -v n="$COUNT" -v p="$fraction" 'BEGIN { x=int(n*p); if (x<n*p) x++; if (x<1) x=1; print x }')"
  sed -n "${index}p" "$file"
}
AVG_CPU="$(awk '{sum+=$1} END {printf "%.2f",sum/NR}' "$CPU_SORTED")"
P50_CPU="$(percentile "$CPU_SORTED" 0.50)"
P95_CPU="$(percentile "$CPU_SORTED" 0.95)"
MAX_CPU="$(tail -n 1 "$CPU_SORTED")"
AVG_RSS="$(awk '{sum+=$1} END {printf "%.1f",sum/NR/1024}' "$RSS_SORTED")"
MAX_RSS="$(awk 'END {printf "%.1f",$1/1024}' "$RSS_SORTED")"
printf 'label\tsamples\tavg_cpu_pct\tp50_cpu_pct\tp95_cpu_pct\tmax_cpu_pct\tavg_rss_mb\tmax_rss_mb\n' > "$SUMMARY"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$LABEL" "$COUNT" "$AVG_CPU" "$P50_CPU" "$P95_CPU" "$MAX_CPU" "$AVG_RSS" "$MAX_RSS" >> "$SUMMARY"
rm -f "$CPU_SORTED" "$RSS_SORTED"

{
  printf '# Masko Desktop runtime benchmark\n\n'
  printf -- '- State: `%s`\n' "$LABEL"
  printf -- '- Samples: %s (%s repeats x %ss)\n' "$COUNT" "$REPEATS" "$DURATION"
  printf -- '- CPU: avg %s%%, p50 %s%%, p95 %s%%, max %s%%\n' "$AVG_CPU" "$P50_CPU" "$P95_CPU" "$MAX_CPU"
  printf -- '- RSS: avg %s MB, max %s MB\n' "$AVG_RSS" "$MAX_RSS"
  printf -- '- Release: %s (%s), configuration `%s`\n' "$APP_VERSION" "$APP_BUILD" "$LOCAL_BUILD_CONFIGURATION"
  printf '\nThe script did not alter settings. Reproduce the visible app state described by `%s` before comparing this result.\n' "$LABEL"
} > "$REPORT"

printf 'Finished: %s\n' "$OUTPUT_DIR"
cat "$SUMMARY"
