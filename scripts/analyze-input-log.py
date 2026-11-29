#!/usr/bin/env python3
import argparse
import json
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone

TRACE_PROFILES = {
    "interaction": {
        "names": (
            "interactive::hovering",
            "interactive::hoverStart",
            "interactive::hoverEnd",
            "interactive::grabbing",
            "interactive::pickedUp",
            "interactive::dropped",
            "interactive::heldShaking",
            "interactive::heldShakeIntensity",
            "behavior::pointerHover",
            "behavior::heldContact",
            "behavior::heldShake",
            "behavior::interact",
            "action::noticeHover",
            "action::shakeSquish",
            "action::boop",
        ),
        "latency": (
            "interactive::hovering=behavior::pointerHover,action::noticeHover",
            "interactive::hoverStart=behavior::pointerHover,action::noticeHover",
            "interactive::grabbing=behavior::heldContact,behavior::interact",
            "interactive::pickedUp=behavior::heldContact,behavior::interact",
            "interactive::heldShaking=behavior::heldShake,action::shakeSquish",
        ),
    },
    "hover": {
        "names": (
            "interactive::hovering",
            "interactive::hoverStart",
            "interactive::hoverEnd",
            "behavior::pointerHover",
            "action::noticeHover",
        ),
        "latency": (
            "interactive::hovering=behavior::pointerHover,action::noticeHover",
            "interactive::hoverStart=behavior::pointerHover,action::noticeHover",
        ),
    },
    "grab": {
        "names": (
            "interactive::grabbing",
            "interactive::pickedUp",
            "interactive::dropped",
            "behavior::heldContact",
            "behavior::interact",
        ),
        "latency": (
            "interactive::grabbing=behavior::heldContact,behavior::interact",
            "interactive::pickedUp=behavior::heldContact,behavior::interact",
        ),
    },
    "shake": {
        "names": (
            "interactive::heldShaking",
            "interactive::heldShakeIntensity",
            "behavior::heldShake",
            "action::shakeSquish",
        ),
        "latency": ("interactive::heldShaking=behavior::heldShake,action::shakeSquish",),
    },
    "click": {
        "names": ("interactive::doubleClicked",),
        "latency": (),
    },
    "slap": {
        "names": ("motion::slapped", "motion::slapMagnitude", "action::boop"),
        "latency": ("motion::slapped=action::boop",),
    },
}


def parse_ts(value):
    if not value:
        return None
    if value.endswith("Z"):
        value = value[:-1] + "+00:00"
    return datetime.fromisoformat(value).astimezone(timezone.utc)


def seconds_between(start, end):
    return max(0.0, (end - start).total_seconds())


def value_key(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if value is None:
        return "null"
    return str(value)


class SignalStats:
    def __init__(self):
        self.events = 0
        self.changes = 0
        self.first_ts = None
        self.last_ts = None
        self.last_value = None
        self.durations = defaultdict(float)
        self.runs = defaultdict(list)
        self.current_run_started_at = None
        self.numeric_count = 0
        self.numeric_sum = 0.0
        self.numeric_min = None
        self.numeric_max = None

    def observe(self, ts, value):
        self.events += 1
        if self.first_ts is None:
            self.first_ts = ts
            self.current_run_started_at = ts
            self.last_ts = ts
            self.last_value = value
            self._observe_numeric(value)
            return

        if self.last_ts is not None and self.last_value is not None:
            self.durations[value_key(self.last_value)] += seconds_between(self.last_ts, ts)

        if value != self.last_value:
            self.changes += 1
            if self.current_run_started_at is not None:
                self.runs[value_key(self.last_value)].append(seconds_between(self.current_run_started_at, ts))
            self.current_run_started_at = ts

        self.last_ts = ts
        self.last_value = value
        self._observe_numeric(value)

    def close(self, end_ts):
        if self.last_ts is None:
            return
        self.durations[value_key(self.last_value)] += seconds_between(self.last_ts, end_ts)
        if self.current_run_started_at is not None:
            self.runs[value_key(self.last_value)].append(seconds_between(self.current_run_started_at, end_ts))

    def _observe_numeric(self, value):
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return
        numeric = float(value)
        self.numeric_count += 1
        self.numeric_sum += numeric
        self.numeric_min = numeric if self.numeric_min is None else min(self.numeric_min, numeric)
        self.numeric_max = numeric if self.numeric_max is None else max(self.numeric_max, numeric)


def percentile(values, pct):
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round((len(ordered) - 1) * pct)))
    return ordered[index]


def fmt_seconds(value):
    if value >= 3600:
        return f"{value / 3600:.1f}h"
    if value >= 60:
        return f"{value / 60:.1f}m"
    return f"{value:.1f}s"


def fmt_rate(count, duration_seconds):
    if duration_seconds <= 0:
        return "0/h"
    return f"{count / (duration_seconds / 3600):.1f}/h"


def fmt_ms(start, end):
    if start is None or end is None:
        return ""
    return str(round((end - start).total_seconds() * 1000))


def parse_time_filter(value):
    if not value:
        return None
    return parse_ts(value)


def load_rows(logfile):
    rows = []
    total_lines = 0
    with open(logfile, "r", encoding="utf-8") as handle:
        for line in handle:
            total_lines += 1
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue
            ts = parse_ts(row.get("ts"))
            if ts is None:
                continue
            row["_ts"] = ts
            rows.append(row)
    rows.sort(key=lambda row: (row["_ts"], row.get("seq", 0)))
    return rows, total_lines


def row_value(row):
    if "value" not in row:
        return ""
    return value_key(row.get("value"))


def short_metadata(row):
    metadata = row.get("metadata") or {}
    parts = []
    for key in (
        "type",
        "family",
        "priority",
        "mode",
        "actionMode",
        "routing.delivery",
        "routing.entry",
        "edgeId",
        "sourceNodeName",
        "targetNodeName",
        "isLooping",
        "behavior.frame.winner",
    ):
        value = metadata.get(key)
        if value not in (None, ""):
            parts.append(f"{key}={value}")
    if row.get("kind") or row.get("event"):
        parts.append(f"kind={row.get('kind', '')}")
        parts.append(f"event={row.get('event', '')}")
    for key in (
        "reason",
        "mode",
        "edge_id",
        "source_node",
        "target_node",
        "node",
        "loop",
        "rate",
        "playback_rate",
        "edge_speed",
        "duration",
        "video_file",
        "buffer",
        "from_buffer",
        "to_buffer",
        "generation",
        "first_load",
        "same_config_shape",
    ):
        value = row.get(key)
        if value not in (None, ""):
            parts.append(f"{key}={value}")
    return ", ".join(parts)


def is_playback_event(row):
    name = row.get("name", "")
    return (
        name.startswith("mascot::edgeStarted::")
        or name.startswith("mascot::edgeEnded::")
        or name.startswith("mascot::nodeEntered::")
        or name.startswith("mascot::nodeEnteredName::")
        or name == "mascot::nodeEnteredLooping"
        or row.get("kind") in ("animation", "video")
    )


def requested_matches(row, output_names):
    if row.get("stage") != "requested":
        return False
    name = row.get("name", "")
    metadata = row.get("metadata") or {}
    family = metadata.get("family", "")
    raw_type = metadata.get("type", "")
    candidates = {name, family}
    if raw_type == "action":
        candidates.add(f"action::{name}")
    if raw_type == "behavior" and family:
        candidates.add(f"behavior::{family}")
    return bool(candidates.intersection(output_names))


def row_matches_name(row, names):
    name = row.get("name", "")
    if name in names:
        return True
    metadata = row.get("metadata") or {}
    if metadata.get("family") and f"behavior::{metadata.get('family')}" in names:
        return True
    if metadata.get("type") == "action" and f"action::{name}" in names:
        return True
    return False


def first_after(rows, start_ts, predicate, max_seconds):
    end_ts = start_ts.timestamp() + max_seconds
    for row in rows:
        ts = row["_ts"]
        if ts <= start_ts:
            continue
        if ts.timestamp() > end_ts:
            return None
        if predicate(row):
            return row
    return None


def parse_latency_pair(value):
    if "=" not in value:
        raise ValueError(f"Invalid latency pair `{value}`. Use `raw::input=behavior::output,action::output`.")
    source, targets = value.split("=", 1)
    source = source.strip()
    target_names = tuple(target.strip() for target in targets.split(",") if target.strip())
    if not source or not target_names:
        raise ValueError(f"Invalid latency pair `{value}`. Both source and target are required.")
    return source, target_names


def build_trace_query(args):
    names = set(args.name or [])
    latency_pairs = list(args.latency or [])

    profiles = []
    if args.focus:
        profiles.append(args.focus)
    profiles.extend(args.profile or [])

    for profile_name in profiles:
        profile = TRACE_PROFILES[profile_name]
        names.update(profile["names"])
        latency_pairs.extend(profile["latency"])

    latency_map = {}
    for pair in latency_pairs:
        source, targets = parse_latency_pair(pair)
        latency_map.setdefault(source, set()).update(targets)

    return {
        "names": names,
        "prefixes": tuple(args.prefix or []),
        "exclude_names": set(args.exclude_name or []),
        "exclude_prefixes": tuple(args.exclude_prefix or []),
        "stages": set(args.stage or []),
        "sources": set(args.source or []),
        "kinds": set(args.kind or []),
        "events": set(args.event or []),
        "include_playback": args.playback,
        "latency_map": latency_map,
        "profiles": profiles,
    }


def row_matches_query(row, query):
    name = row.get("name", "")
    if name in query["exclude_names"]:
        return False
    if any(name.startswith(prefix) for prefix in query["exclude_prefixes"]):
        return False

    if query["stages"] and row.get("stage", "") not in query["stages"]:
        return False
    if query["sources"] and row.get("source", "") not in query["sources"]:
        return False
    if query["kinds"] and row.get("kind", "") not in query["kinds"]:
        return False
    if query["events"] and row.get("event", "") not in query["events"]:
        return False

    names = query["names"]
    prefixes = query["prefixes"]
    if not names and not prefixes:
        return True

    if row_matches_name(row, names):
        return True
    if any(name.startswith(prefix) for prefix in prefixes):
        return True
    return False


def row_relevant_for_timeline(row, query):
    if row_matches_query(row, query):
        return True
    return query["include_playback"] and is_playback_event(row)


def print_trace(args):
    rows, total_lines = load_rows(args.logfile)
    if not rows:
        print("No timestamped rows found.")
        return

    since = parse_time_filter(args.since)
    until = parse_time_filter(args.until)
    if args.around:
        center = parse_time_filter(args.around)
        half_window = timedelta(seconds=args.window_seconds / 2)
        since = center - half_window
        until = center + half_window
    query = build_trace_query(args)

    window_rows = []
    for row in rows:
        ts = row["_ts"]
        if since and ts < since:
            continue
        if until and ts > until:
            continue
        if row_relevant_for_timeline(row, query):
            window_rows.append(row)

    if args.compact:
        compacted = []
        last_key = None
        for row in window_rows:
            key = (row.get("stage"), row.get("source"), row.get("name"), row.get("value"), row.get("kind"), row.get("event"))
            if key == last_key:
                continue
            compacted.append(row)
            last_key = key
        window_rows = compacted

    if args.changes_only:
        changed = []
        last_value_by_name = {}
        missing = object()
        for row in window_rows:
            if "value" not in row:
                changed.append(row)
                continue
            key = (row.get("stage"), row.get("source"), row.get("name"))
            value = row.get("value")
            if last_value_by_name.get(key, missing) != value:
                changed.append(row)
                last_value_by_name[key] = value
        window_rows = changed

    start_ts = window_rows[0]["_ts"] if window_rows else rows[0]["_ts"]
    print("# Masko Interaction Trace")
    print()
    print(f"- File: `{args.logfile}`")
    print(f"- Rows read: {total_lines}")
    print(f"- Rows shown: {len(window_rows)}")
    if query["profiles"]:
        print(f"- Profile(s): {', '.join(query['profiles'])}")
    if query["names"]:
        print(f"- Names: {', '.join(sorted(query['names']))}")
    if query["prefixes"]:
        print(f"- Prefixes: {', '.join(query['prefixes'])}")
    if since or until:
        print(f"- Filter: {since.isoformat() if since else 'start'} to {until.isoformat() if until else 'end'}")
    print()

    print("## Timeline")
    print()
    print("| +ms | Time | Stage | Source | Name | Value | Details |")
    print("|---:|---|---|---|---|---|---|")
    for row in window_rows[: args.limit]:
        delta = fmt_ms(start_ts, row["_ts"])
        print(
            f"| {delta} | `{row['_ts'].isoformat()}` | `{row.get('stage', '')}` | "
            f"`{row.get('source', '')}` | `{row.get('name', '')}` | `{row_value(row)}` | "
            f"{short_metadata(row)} |"
        )

    if len(window_rows) > args.limit:
        print()
        print(f"Trimmed {len(window_rows) - args.limit} row(s). Raise `--limit` to show more.")

    print()
    print("## Boolean Durations In Window")
    print()
    print("| Signal | True time | False time | Changes |")
    print("|---|---:|---:|---:|")
    stats_by_name = defaultdict(SignalStats)
    duration_end = (until or (window_rows[-1]["_ts"] if window_rows else rows[-1]["_ts"]))
    for row in rows:
        ts = row["_ts"]
        if since and ts < since:
            continue
        if until and ts > until:
            continue
        if row_matches_query(row, query) and isinstance(row.get("value"), bool):
            stats_by_name[row.get("name")].observe(ts, row.get("value"))
    for stats in stats_by_name.values():
        stats.close(duration_end)
    for name, stats in sorted(stats_by_name.items(), key=lambda item: item[0]):
        print(
            f"| `{name}` | {fmt_seconds(stats.durations.get('true', 0.0))} | "
            f"{fmt_seconds(stats.durations.get('false', 0.0))} | {stats.changes} |"
        )

    print()
    print("## Raw-To-Canvas Latency")
    print()
    print("| Raw event | Value | Request ms | Resolve ms | Canvas ms | Edge ms | Node ms | First edge/node |")
    print("|---|---|---:|---:|---:|---:|---:|---|")
    raw_starts = []
    latency_map = query["latency_map"]
    if latency_map:
        raw_starts = [
            row
            for row in rows
            if row.get("stage") == "raw"
            and row.get("name") in latency_map
            and row.get("value") is True
            and (not since or row["_ts"] >= since)
            and (not until or row["_ts"] <= until)
        ]
    for row in raw_starts[: args.latency_limit]:
        outputs = set(latency_map[row.get("name")])
        requested = first_after(rows, row["_ts"], lambda candidate: requested_matches(candidate, outputs), args.max_latency_seconds)
        resolved = first_after(
            rows,
            row["_ts"],
            lambda candidate: candidate.get("stage") == "resolved"
            and candidate.get("source") == "mascot-arbiter"
            and candidate.get("name") in outputs
            and candidate.get("value") is True,
            args.max_latency_seconds,
        )
        canvas = first_after(
            rows,
            row["_ts"],
            lambda candidate: candidate.get("stage") == "canvas"
            and candidate.get("name") in outputs
            and candidate.get("value") is True,
            args.max_latency_seconds,
        )
        edge = first_after(
            rows,
            row["_ts"],
            lambda candidate: candidate.get("name", "").startswith("mascot::edgeStarted::") and candidate.get("value") is True,
            args.max_latency_seconds,
        )
        node = first_after(
            rows,
            row["_ts"],
            lambda candidate: candidate.get("name", "").startswith("mascot::nodeEnteredName::") and candidate.get("value") is True,
            args.max_latency_seconds,
        )
        edge_or_node = ""
        if edge:
            metadata = edge.get("metadata") or {}
            edge_or_node = metadata.get("edgeId") or edge.get("name", "")
        if node:
            edge_or_node = f"{edge_or_node} -> {node.get('name', '')}" if edge_or_node else node.get("name", "")
        print(
            f"| `{row.get('name')}` | `{row_value(row)}` | {fmt_ms(row['_ts'], requested['_ts']) if requested else ''} | "
            f"{fmt_ms(row['_ts'], resolved['_ts']) if resolved else ''} | "
            f"{fmt_ms(row['_ts'], canvas['_ts']) if canvas else ''} | "
            f"{fmt_ms(row['_ts'], edge['_ts']) if edge else ''} | "
            f"{fmt_ms(row['_ts'], node['_ts']) if node else ''} | `{edge_or_node}` |"
        )


def print_summary(args):
    rows, total_lines = load_rows(args.logfile)

    raw_stats = defaultdict(SignalStats)
    requested = Counter()
    resolved_true = Counter()
    stage_counts = Counter()
    source_counts = Counter()
    kind_counts = Counter()
    animation_events = Counter()
    animation_edges = Counter()
    video_events = Counter()
    video_files = Counter()
    video_load_steps = Counter()
    start_ts = None
    end_ts = None
    for row in rows:
        ts = row["_ts"]
        start_ts = ts if start_ts is None else min(start_ts, ts)
        end_ts = ts if end_ts is None else max(end_ts, ts)

        stage = row.get("stage", "")
        source = row.get("source", "")
        name = row.get("name", "")
        kind = row.get("kind", "")
        event = row.get("event", "")
        stage_counts[stage] += 1
        source_counts[source] += 1
        kind_counts[kind] += 1

        if stage == "raw" and source == "environment":
            raw_stats[name].observe(ts, row.get("value"))
        elif stage == "requested":
            metadata = row.get("metadata") or {}
            requested[(source, name, metadata.get("family", ""), metadata.get("priority", ""))] += 1
        elif stage == "resolved" and source == "mascot-arbiter" and row.get("value") is True:
            resolved_true[name] += 1

        if kind == "animation":
            animation_events[event] += 1
            edge_id = row.get("edge_id")
            if edge_id:
                animation_edges[(event, edge_id, row.get("source_node", ""), row.get("target_node", ""))] += 1
        elif kind == "video":
            video_events[event] += 1
            video_file = row.get("video_file")
            if video_file:
                video_files[video_file] += 1
            if event == "load_timing":
                video_load_steps[(row.get("step", ""), video_file or "")] += 1

    if start_ts is None or end_ts is None:
        print("No timestamped rows found.")
        return

    for stats in raw_stats.values():
        stats.close(end_ts)

    duration = seconds_between(start_ts, end_ts)
    print(f"# Input Log Analysis")
    print()
    print(f"- File: `{args.logfile}`")
    print(f"- Rows: {total_lines}")
    print(f"- Window: {start_ts.isoformat()} to {end_ts.isoformat()} ({fmt_seconds(duration)})")
    if any(kind_counts):
        kinds = ", ".join(f"{kind or '(none)'}={count}" for kind, count in kind_counts.most_common())
        print(f"- Kinds: {kinds}")
    print()

    print("## Raw Environment Signals By Event Volume")
    print()
    print("| Signal | Events | Changes | Events/hour | Changes/hour | True time | Avg true run | P95 true run | Numeric range |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---|")
    ranked = sorted(raw_stats.items(), key=lambda item: item[1].events, reverse=True)
    for name, stats in ranked[: args.top]:
        true_time = stats.durations.get("true", 0.0)
        avg_true = 0.0
        true_runs = stats.runs.get("true", [])
        if true_runs:
            avg_true = sum(true_runs) / len(true_runs)
        numeric = ""
        if stats.numeric_count:
            avg = stats.numeric_sum / stats.numeric_count
            numeric = f"{stats.numeric_min:.2f}..{stats.numeric_max:.2f}, avg {avg:.2f}"
        print(
            f"| `{name}` | {stats.events} | {stats.changes} | {fmt_rate(stats.events, duration)} | "
            f"{fmt_rate(stats.changes, duration)} | {fmt_seconds(true_time)} | {fmt_seconds(avg_true)} | "
            f"{fmt_seconds(percentile(true_runs, 0.95))} | {numeric} |"
        )

    print()
    print("## Noisiest Raw Signals By State Changes")
    print()
    print("| Signal | Changes | Changes/hour | Events |")
    print("|---|---:|---:|---:|")
    for name, stats in sorted(raw_stats.items(), key=lambda item: item[1].changes, reverse=True)[: args.top]:
        print(f"| `{name}` | {stats.changes} | {fmt_rate(stats.changes, duration)} | {stats.events} |")

    print()
    print("## Requested Behaviors")
    print()
    print("| Source | Name | Family | Priority | Count |")
    print("|---|---|---|---:|---:|")
    for (source, name, family, priority), count in requested.most_common(args.top):
        print(f"| `{source}` | `{name}` | `{family}` | {priority} | {count} |")

    print()
    print("## Resolved True Behaviors")
    print()
    print("| Behavior | Count |")
    print("|---|---:|")
    for name, count in resolved_true.most_common():
        print(f"| `{name}` | {count} |")

    if animation_events:
        print()
        print("## Animation Timeline")
        print()
        print("| Event | Count |")
        print("|---|---:|")
        for event, count in animation_events.most_common(args.top):
            print(f"| `{event}` | {count} |")

        print()
        print("## Animation Edges")
        print()
        print("| Event | Edge | From | To | Count |")
        print("|---|---|---|---|---:|")
        for (event, edge_id, source_node, target_node), count in animation_edges.most_common(args.top):
            print(f"| `{event}` | `{edge_id}` | `{source_node}` | `{target_node}` | {count} |")

    if video_events:
        print()
        print("## Video Timeline")
        print()
        print("| Event | Count |")
        print("|---|---:|")
        for event, count in video_events.most_common(args.top):
            print(f"| `{event}` | {count} |")

        print()
        print("## Video Load Steps")
        print()
        print("| Step | File | Count |")
        print("|---|---|---:|")
        for (step, video_file), count in video_load_steps.most_common(args.top):
            print(f"| `{step}` | `{video_file}` | {count} |")

        print()
        print("## Video Files")
        print()
        print("| File | Events |")
        print("|---|---:|")
        for video_file, count in video_files.most_common(args.top):
            print(f"| `{video_file}` | {count} |")

    print()
    print("## Heuristic Animation Guidance")
    print()
    print("| Signal class | Suggested treatment |")
    print("|---|---|")
    print("| High event volume, low semantic change | Do not animate directly. Use as background context only. |")
    print("| Frequent short toggles | Debounce or require a cooldown before speech/animation. |")
    print("| Rare transitions with user impact | Good candidates for short speech, toast, or high-priority behavior. |")
    print("| Long-lived states | Request a quiet background behavior; avoid repeated bubbles. |")
    print("| Agent work requests | Keep visually distinct from environment context by giving them higher priority. |")


def main():
    parser = argparse.ArgumentParser(description="Summarize or trace Masko input and mascot timeline JSONL logs.")
    parser.add_argument("logfile")
    parser.add_argument("--top", type=int, default=40)
    parser.add_argument("--mode", choices=("summary", "trace"), default="summary")
    parser.add_argument("--profile", action="append", choices=sorted(TRACE_PROFILES.keys()), help="Add a named trace preset. Repeatable.")
    parser.add_argument("--focus", choices=sorted(TRACE_PROFILES.keys()), help="Deprecated alias for --profile.")
    parser.add_argument("--name", action="append", help="Include an exact input name in trace mode. Repeatable.")
    parser.add_argument("--prefix", action="append", help="Include input names with this prefix, for example interactive::. Repeatable.")
    parser.add_argument("--exclude-name", action="append", help="Exclude an exact input name in trace mode. Repeatable.")
    parser.add_argument("--exclude-prefix", action="append", help="Exclude input names with this prefix in trace mode. Repeatable.")
    parser.add_argument("--stage", action="append", choices=("raw", "requested", "resolved", "canvas"), help="Filter by input stage. Repeatable.")
    parser.add_argument("--source", action="append", help="Filter by source. Repeatable.")
    parser.add_argument("--kind", action="append", help="Filter by timeline kind. Repeatable.")
    parser.add_argument("--event", action="append", help="Filter by timeline event. Repeatable.")
    parser.add_argument("--playback", action="store_true", help="Include mascot edge/node playback rows even when name filters are active.")
    parser.add_argument("--latency", action="append", help="Measure raw-to-output latency, for example interactive::grabbing=behavior::heldContact. Repeatable.")
    parser.add_argument("--since", help="Trace rows at or after this ISO timestamp.")
    parser.add_argument("--until", help="Trace rows at or before this ISO timestamp.")
    parser.add_argument("--around", help="Trace rows around this ISO timestamp.")
    parser.add_argument("--window-seconds", type=float, default=10.0, help="Total trace window used with --around.")
    parser.add_argument("--limit", type=int, default=160, help="Maximum timeline rows in trace mode.")
    parser.add_argument("--latency-limit", type=int, default=40, help="Maximum raw events in the latency table.")
    parser.add_argument("--max-latency-seconds", type=float, default=6.0)
    parser.add_argument("--compact", action="store_true", help="Collapse adjacent duplicate rows in trace mode.")
    parser.add_argument("--changes-only", action="store_true", help="Show only value changes per stage/source/name in trace mode.")
    args = parser.parse_args()

    if args.mode == "trace":
        print_trace(args)
    else:
        print_summary(args)


if __name__ == "__main__":
    main()
