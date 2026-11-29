#!/usr/bin/env python3
"""Render mascot playback events as a continuous horizontal timeline."""

from __future__ import annotations

import argparse
import html
import json
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

try:
    from zoneinfo import ZoneInfo
except Exception:  # pragma: no cover - older Python fallback.
    ZoneInfo = None  # type: ignore[assignment]


DEFAULT_TZ = 'Asia/Dubai'

DOMAIN_EVENT_ENVELOPES = {
    'mascot.animation.event',
    'mascot.routing.event',
    'mascot.physics.event',
    'mascot.interaction.event',
    'mascot.overlay.lifecycle.event',
    'media.playback.event',
}

DETAIL_FIRST_ENVELOPES = DOMAIN_EVENT_ENVELOPES | {
    'mascot.input.published',
}


@dataclass
class PlaybackSegment:
    start: datetime
    end: datetime
    actual_end: datetime | None
    run_id: str
    edge_id: str
    kind: str
    source: str
    target: str
    mode: str
    reason: str
    pending_target: str
    file: str
    playback_rate: float
    authored_duration: float
    completed: bool
    interrupted_by: str
    lane: int = 0

    @property
    def wall_seconds(self) -> float:
        return max(0.0, (self.end - self.start).total_seconds())

    @property
    def content_seconds(self) -> float:
        return self.wall_seconds * self.playback_rate

    @property
    def content_ratio(self) -> float | None:
        if self.authored_duration <= 0:
            return None
        return self.content_seconds / self.authored_duration


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description='Render Masko Desktop timeline JSONL playback events as HTML.'
    )
    parser.add_argument(
        '--timeline',
        type=Path,
        default=None,
        help='Path to timeline-YYYYMMDD.jsonl. Defaults from --center-local date.'
    )
    parser.add_argument(
        '--inputs',
        type=Path,
        default=None,
        help='Optional legacy inputs JSONL file. Canonical timeline markers are used by default.'
    )
    parser.add_argument(
        '--center-local',
        required=True,
        help='Local center time, for example "2026-06-21 09:05".'
    )
    parser.add_argument(
        '--window-minutes',
        type=float,
        default=3.0,
        help='Total visible window in minutes.'
    )
    parser.add_argument(
        '--timezone',
        default=DEFAULT_TZ,
        help=f'Local timezone name. Default: {DEFAULT_TZ}.'
    )
    parser.add_argument(
        '--run-id',
        default=None,
        help='Run id to render. Defaults to latest run with events in the file.'
    )
    parser.add_argument(
        '--all-runs',
        action='store_true',
        help='Render all runs instead of only --run-id/latest run.'
    )
    parser.add_argument(
        '--output',
        type=Path,
        default=None,
        help='Output HTML path.'
    )
    return parser.parse_args()


def local_timezone(name: str) -> timezone:
    if ZoneInfo is not None:
        try:
            return ZoneInfo(name)  # type: ignore[return-value]
        except Exception:
            pass
    if name == DEFAULT_TZ:
        return timezone(timedelta(hours=4), DEFAULT_TZ)
    return datetime.now().astimezone().tzinfo or timezone.utc


def parse_center_local(value: str, tz: timezone) -> datetime:
    for fmt in ('%Y-%m-%d %H:%M:%S', '%Y-%m-%d %H:%M'):
        try:
            return datetime.strptime(value, fmt).replace(tzinfo=tz)
        except ValueError:
            continue
    raise SystemExit(
        f'Could not parse --center-local "{value}". Use YYYY-MM-DD HH:MM.'
    )


def parse_ts(value: Any) -> datetime | None:
    if not isinstance(value, str):
        return None
    normalized = value
    if normalized.endswith('Z'):
        normalized = normalized[:-1] + '+00:00'
    try:
        parsed = datetime.fromisoformat(normalized)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    with path.expanduser().open('r', encoding='utf-8') as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(row, dict):
                rows.append(row)
    return rows


def event_kind(row: dict[str, Any]) -> str:
    event = str(row.get('event') or row.get('type') or '')
    if event == 'mascot.legacy.event' or event in DOMAIN_EVENT_ENVELOPES:
        details = row.get('details')
        if isinstance(details, dict):
            return str(details.get('name') or details.get('legacy_event') or '')
    return event


def event_ts(row: dict[str, Any]) -> datetime | None:
    return parse_ts(row.get('timestamp') or row.get('ts') or row.get('time'))


def nested(row: dict[str, Any], *keys: str, default: Any = '') -> Any:
    current: Any = row
    for key in keys:
        if not isinstance(current, dict):
            return default
        current = current.get(key)
    return current if current is not None else default


def row_value(row: dict[str, Any], *keys: str, default: Any = '') -> Any:
    # Domain event envelopes keep domain fields under `details`. Prefer those
    # fields over envelope metadata with the same name, such as `source`.
    details = row.get('details')
    event = row.get('event')
    if (
        event == 'mascot.legacy.event' or event in DETAIL_FIRST_ENVELOPES
    ) and isinstance(details, dict):
        for key in keys:
            if key in details and details[key] is not None:
                return details[key]
    for key in keys:
        if key in row and row[key] is not None:
            return row[key]
    if isinstance(details, dict):
        for key in keys:
            if key in details and details[key] is not None:
                return details[key]
    payload = row.get('payload')
    if isinstance(payload, dict):
        for key in keys:
            if key in payload and payload[key] is not None:
                return payload[key]
    return default


def find_latest_run_id(rows: list[dict[str, Any]]) -> str | None:
    latest: tuple[datetime, str] | None = None
    for row in rows:
        if event_kind(row) != 'edge_start':
            continue
        run_id = str(row_value(row, 'run_id', 'runId', default=''))
        ts = event_ts(row)
        if not run_id or ts is None:
            continue
        if latest is None or ts > latest[0]:
            latest = (ts, run_id)
    return latest[1] if latest else None


def segment_kind(row: dict[str, Any]) -> str:
    kind = str(row_value(row, 'playback_kind', 'kind', default='')).lower()
    edge_id = str(row_value(row, 'edge_id', 'edgeId', default='')).lower()
    if kind in {'loop', 'transition'}:
        return kind
    if edge_id.startswith('loop-'):
        return 'loop'
    return 'transition'


def build_segments(
    rows: list[dict[str, Any]],
    run_id: str | None,
    all_runs: bool
) -> list[PlaybackSegment]:
    starts: list[dict[str, Any]] = []
    ends: list[dict[str, Any]] = []
    for row in rows:
        kind = event_kind(row)
        if kind not in {'edge_start', 'edge_end', 'transition_end'}:
            continue
        row_run_id = str(row_value(row, 'run_id', 'runId', default=''))
        if not all_runs and run_id and row_run_id != run_id:
            continue
        ts = event_ts(row)
        if ts is None:
            continue
        if kind == 'edge_start':
            starts.append(row)
        else:
            ends.append(row)

    starts.sort(key=lambda item: event_ts(item) or datetime.min.replace(tzinfo=timezone.utc))
    ends.sort(key=lambda item: event_ts(item) or datetime.min.replace(tzinfo=timezone.utc))

    segments: list[PlaybackSegment] = []
    for index, start_row in enumerate(starts):
        start_ts = event_ts(start_row)
        if start_ts is None:
            continue
        next_start_ts = event_ts(starts[index + 1]) if index + 1 < len(starts) else None
        edge_id = str(row_value(start_row, 'edge_id', 'edgeId', default='unknown-edge'))
        run = str(row_value(start_row, 'run_id', 'runId', default='unknown-run'))
        actual_end = first_matching_end(ends, edge_id, run, start_ts)

        if actual_end is not None and (next_start_ts is None or actual_end <= next_start_ts):
            end_ts = actual_end
            completed = True
            interrupted_by = ''
        elif next_start_ts is not None:
            end_ts = next_start_ts
            completed = False
            interrupted_by = str(row_value(starts[index + 1], 'edge_id', 'edgeId', default='next-edge'))
        elif actual_end is not None:
            end_ts = actual_end
            completed = True
            interrupted_by = ''
        else:
            authored = float_value(row_value(start_row, 'duration', 'duration_seconds', default=4.0), 4.0)
            rate = float_value(row_value(start_row, 'playback_rate', 'playbackRate', default=1.0), 1.0)
            estimated_wall = authored / rate if rate > 0 else authored
            end_ts = start_ts + timedelta(seconds=estimated_wall)
            completed = False
            interrupted_by = 'estimated-end'

        segments.append(
            PlaybackSegment(
                start=start_ts,
                end=end_ts,
                actual_end=actual_end,
                run_id=run,
                edge_id=edge_id,
                kind=segment_kind(start_row),
                source=str(row_value(start_row, 'source', 'source_node_id', 'from', default='')),
                target=str(row_value(start_row, 'target', 'target_node_id', 'to', default='')),
                mode=str(row_value(start_row, 'mode', 'routing_mode', default='')),
                reason=str(row_value(start_row, 'reason', default='')),
                pending_target=str(
                    row_value(
                        start_row,
                        'pending_target',
                        'pendingTarget',
                        'pending_target_id',
                        default=''
                    )
                ),
                file=str(row_value(start_row, 'file', 'file_id', 'asset_id', default='')),
                playback_rate=float_value(
                    row_value(start_row, 'playback_rate', 'playbackRate', default=1.0),
                    1.0
                ),
                authored_duration=float_value(
                    row_value(start_row, 'duration', 'duration_seconds', default=0.0),
                    0.0
                ),
                completed=completed,
                interrupted_by=interrupted_by
            )
        )

    assign_lanes(segments)
    return segments


def first_matching_end(
    ends: list[dict[str, Any]],
    edge_id: str,
    run_id: str,
    after: datetime
) -> datetime | None:
    for row in ends:
        row_edge = str(row_value(row, 'edge_id', 'edgeId', default=''))
        row_run = str(row_value(row, 'run_id', 'runId', default=''))
        ts = event_ts(row)
        if row_edge == edge_id and row_run == run_id and ts is not None and ts >= after:
            return ts
    return None


def assign_lanes(segments: list[PlaybackSegment]) -> None:
    lane_ends: list[datetime] = []
    for segment in sorted(segments, key=lambda item: (item.start, item.end)):
        placed = False
        for lane, lane_end in enumerate(lane_ends):
            if segment.start >= lane_end:
                segment.lane = lane
                lane_ends[lane] = segment.end
                placed = True
                break
        if not placed:
            segment.lane = len(lane_ends)
            lane_ends.append(segment.end)


def float_value(value: Any, fallback: float) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return fallback


def default_timeline_path(center_utc: datetime) -> Path:
    filename = f'timeline-{center_utc.strftime("%Y%m%d")}.jsonl'
    return Path.home() / 'Library/Application Support/masko-agent' / filename


def default_output_path(center_local: datetime) -> Path:
    root = Path(__file__).resolve().parents[1] / 'build' / 'reports'
    stamp = center_local.strftime('%Y%m%d-%H%M')
    return root / f'mascot-playback-horizontal-{stamp}.html'


def load_markers(path: Path | None, start: datetime, end: datetime) -> list[dict[str, Any]]:
    if path is None or not path.exists():
        return []
    markers: list[dict[str, Any]] = []
    interesting = (
        'interactive::',
        'motion::',
        'behavior::',
        'action::',
        'codex/session::'
    )
    for row in load_jsonl(path):
        ts = event_ts(row)
        if ts is None or ts < start or ts > end:
            continue
        name = str(
            row_value(
                row,
                'name',
                'key',
                'input',
                'request',
                'signal',
                default=''
            )
        )
        if not name:
            name = str(nested(row, 'payload', 'name', default=''))
        if not name or not name.startswith(interesting):
            continue
        markers.append(
            {
                'ts': ts,
                'name': name,
                'value': row_value(row, 'value', 'state', default=nested(row, 'payload', 'value', default='')),
                'stage': str(row_value(row, 'stage', 'event', 'type', default=event_kind(row)))
            }
        )
    return markers


def css_class(segment: PlaybackSegment) -> str:
    classes = ['bar']
    classes.append('loop' if segment.kind == 'loop' else 'transition')
    text = ' '.join([segment.edge_id, segment.source, segment.target]).lower()
    if 'coffee' in text:
        classes.append('coffee')
    if not segment.completed:
        classes.append('cut')
    ratio = segment.content_ratio
    if segment.kind == 'transition' and ratio is not None and ratio < 0.85:
        classes.append('short')
    return ' '.join(classes)


def label_for(segment: PlaybackSegment) -> str:
    if segment.source and segment.target and segment.source != segment.target:
        raw = f'{segment.source} -> {segment.target}'
    elif segment.target:
        raw = segment.target
    else:
        raw = segment.edge_id
    return raw.replace('Ko ', '').replace('ko-', '')


def tooltip_for(segment: PlaybackSegment, tz: timezone) -> str:
    ratio = segment.content_ratio
    ratio_text = f'{ratio * 100:.0f}%' if ratio is not None else 'n/a'
    lines = [
        f'{segment.kind.upper()} {segment.edge_id}',
        f'{segment.source} -> {segment.target}',
        f'local: {format_time(segment.start, tz)} - {format_time(segment.end, tz)}',
        f'utc: {format_time(segment.start, timezone.utc)} - {format_time(segment.end, timezone.utc)}',
        f'wall: {segment.wall_seconds:.3f}s',
        f'playback speed: {segment.playback_rate:.2f}x',
        f'content played: {segment.content_seconds:.3f}s',
        f'authored duration: {segment.authored_duration:.3f}s',
        f'played/authored: {ratio_text}',
        f'completed edge end: {"yes" if segment.completed else "no"}',
    ]
    if segment.pending_target:
        lines.append(f'pending target: {segment.pending_target}')
    if segment.mode:
        lines.append(f'mode: {segment.mode}')
    if segment.reason:
        lines.append(f'reason: {segment.reason}')
    if segment.interrupted_by:
        lines.append(f'interrupted/ended by: {segment.interrupted_by}')
    if segment.file:
        lines.append(f'file: {segment.file}')
    return '\n'.join(lines)


def format_time(value: datetime, tz: timezone) -> str:
    return value.astimezone(tz).strftime('%H:%M:%S.%f')[:-3]


def escape(value: Any) -> str:
    return html.escape(str(value), quote=True)


def render_html(
    segments: list[PlaybackSegment],
    markers: list[dict[str, Any]],
    window_start: datetime,
    window_end: datetime,
    tz: timezone,
    timeline_path: Path,
    marker_path: Path | None,
    run_id: str | None
) -> str:
    visible = [s for s in segments if s.end > window_start and s.start < window_end]
    visible.sort(key=lambda item: (item.start, item.lane))
    total_seconds = max(1.0, (window_end - window_start).total_seconds())
    px_per_second = 22.0
    axis_width = max(1200, int(total_seconds * px_per_second))
    lane_count = max((s.lane for s in visible), default=0) + 1
    lane_height = 58
    axis_height = 74 + lane_count * lane_height

    indexed_visible = [(f'segment-{index}', segment) for index, segment in enumerate(visible)]

    bars = []
    for row_id, segment in indexed_visible:
        clipped_start = max(segment.start, window_start)
        clipped_end = min(segment.end, window_end)
        left = (clipped_start - window_start).total_seconds() / total_seconds * axis_width
        width = max(3.0, (clipped_end - clipped_start).total_seconds() / total_seconds * axis_width)
        top = 56 + segment.lane * lane_height
        tip = escape(tooltip_for(segment, tz))
        label = escape(label_for(segment))
        sub = escape(segment.edge_id)
        bars.append(
            f'<div class="{css_class(segment)}" style="left:{left:.2f}px;'
            f'top:{top}px;width:{width:.2f}px" data-tip="{tip}" '
            f'data-row-id="{escape(row_id)}" role="button" tabindex="0">'
            f'<span>{label}</span><small>{sub}</small></div>'
        )

    ticks = []
    tick_step = 5 if total_seconds <= 240 else 10
    tick = window_start.replace(microsecond=0)
    while tick < window_start:
        tick += timedelta(seconds=tick_step)
    while tick <= window_end:
        left = (tick - window_start).total_seconds() / total_seconds * axis_width
        ticks.append(
            f'<div class="tick" style="left:{left:.2f}px"></div>'
            f'<div class="tick-label" style="left:{left:.2f}px">'
            f'{escape(format_time(tick, tz))}</div>'
        )
        tick += timedelta(seconds=tick_step)

    marker_items = []
    for marker in markers:
        left = (marker['ts'] - window_start).total_seconds() / total_seconds * axis_width
        label = escape(marker['name'].split('::')[-1])
        tip = escape(
            f"{marker['name']}\n"
            f"value: {marker['value']}\n"
            f"stage: {marker['stage']}\n"
            f"local: {format_time(marker['ts'], tz)}"
        )
        marker_items.append(
            f'<div class="marker" style="left:{left:.2f}px" data-tip="{tip}">'
            f'<span>{label}</span></div>'
        )

    table_rows = []
    for row_id, segment in indexed_visible:
        ratio = segment.content_ratio
        ratio_text = f'{ratio * 100:.0f}%' if ratio is not None else ''
        status = 'complete' if segment.completed else f'cut by {segment.interrupted_by}'
        table_rows.append(
            f'<tr id="{escape(row_id)}" data-segment-row>'
            f'<td>{escape(format_time(segment.start, tz))}</td>'
            f'<td>{escape(format_time(segment.end, tz))}</td>'
            f'<td><span class="pill {escape(segment.kind)}">{escape(segment.kind)}</span></td>'
            f'<td>{escape(label_for(segment))}<br><code>{escape(segment.edge_id)}</code></td>'
            f'<td>{segment.wall_seconds:.2f}s</td>'
            f'<td>{segment.playback_rate:.2f}x</td>'
            f'<td>{segment.content_seconds:.2f}s</td>'
            f'<td>{segment.authored_duration:.2f}s</td>'
            f'<td>{escape(ratio_text)}</td>'
            f'<td>{escape(status)}</td>'
            '</tr>'
        )

    coffee = sum(1 for item in visible if 'coffee' in ' '.join([item.edge_id, item.source, item.target]).lower())
    cuts = sum(1 for item in visible if not item.completed)
    transitions = sum(1 for item in visible if item.kind == 'transition')
    loops = sum(1 for item in visible if item.kind == 'loop')

    return f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Masko Playback Timeline</title>
<style>
  :root {{
    --bg: #faf9f7;
    --ink: #24211f;
    --muted: #756f68;
    --line: #ddd6cd;
    --loop: #2f83a9;
    --transition: #f95d02;
    --coffee: #9b5a1c;
    --cut: #ca342d;
    --surface: #fffdfa;
  }}
  * {{ box-sizing: border-box; }}
  body {{
    margin: 0;
    background: var(--bg);
    color: var(--ink);
    font: 15px/1.4 -apple-system, BlinkMacSystemFont, "SF Pro Text", Segoe UI, sans-serif;
  }}
  main {{ padding: 28px; }}
  h1 {{ margin: 0 0 6px; font-size: 28px; letter-spacing: 0; }}
  .meta {{ color: var(--muted); margin-bottom: 18px; }}
  .cards {{
    display: grid;
    grid-template-columns: repeat(4, minmax(140px, 1fr));
    gap: 12px;
    margin: 18px 0 22px;
    max-width: 900px;
  }}
  .card {{
    background: var(--surface);
    border: 1px solid var(--line);
    border-radius: 8px;
    padding: 14px 16px;
  }}
  .card strong {{ display: block; font-size: 26px; line-height: 1; }}
  .card span {{ color: var(--muted); }}
  .legend {{
    display: flex;
    flex-wrap: wrap;
    gap: 10px;
    margin-bottom: 16px;
  }}
  .legend span {{
    display: inline-flex;
    align-items: center;
    gap: 8px;
    background: var(--surface);
    border: 1px solid var(--line);
    border-radius: 999px;
    padding: 7px 11px;
  }}
  .swatch {{
    width: 18px;
    height: 10px;
    border-radius: 3px;
    display: inline-block;
  }}
  .wrap {{
    border: 1px solid var(--line);
    border-radius: 10px;
    background: var(--surface);
    overflow: auto;
    box-shadow: 0 1px 2px rgba(0, 0, 0, 0.04);
  }}
  .axis {{
    position: relative;
    min-height: {axis_height}px;
    width: {axis_width}px;
    background:
      linear-gradient(to right, rgba(221, 214, 205, 0.55) 1px, transparent 1px) 0 0 / {axis_width / max(1, total_seconds / tick_step):.2f}px 100%,
      linear-gradient(to bottom, rgba(221, 214, 205, 0.35) 1px, transparent 1px) 0 54px / 100% {lane_height}px;
  }}
  .tick {{
    position: absolute;
    top: 0;
    bottom: 0;
    width: 1px;
    background: rgba(117, 111, 104, 0.2);
  }}
  .tick-label {{
    position: absolute;
    top: 13px;
    transform: translateX(-50%);
    font: 12px/1.2 ui-monospace, SFMono-Regular, Menlo, monospace;
    color: var(--muted);
    white-space: nowrap;
  }}
  .bar {{
    position: absolute;
    height: 42px;
    border-radius: 7px;
    padding: 7px 10px;
    color: white;
    overflow: visible;
    box-shadow: inset 0 -12px 24px rgba(0, 0, 0, 0.12);
    cursor: pointer;
  }}
  .bar:focus {{
    outline: 3px solid #211d19;
    outline-offset: 2px;
  }}
  .bar.selected {{
    outline: 4px solid #211d19;
    outline-offset: 2px;
  }}
  .bar.loop {{ background: var(--loop); }}
  .bar.transition {{ background: var(--transition); }}
  .bar.coffee {{ background: linear-gradient(90deg, #8d551f, #bd6d1b); }}
  .bar.cut, .bar.short {{
    outline: 3px solid var(--cut);
    outline-offset: 1px;
  }}
  .bar span {{
    display: block;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    font-weight: 700;
  }}
  .bar small {{
    display: block;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    opacity: 0.88;
    font: 12px/1.15 ui-monospace, SFMono-Regular, Menlo, monospace;
  }}
  .hover-tip {{
    display: none;
    position: fixed;
    z-index: 1000;
    width: max-content;
    max-width: 560px;
    max-height: 70vh;
    overflow: auto;
    white-space: pre-wrap;
    background: #211d19;
    color: #fff;
    border-radius: 8px;
    padding: 10px 12px;
    box-shadow: 0 8px 24px rgba(0, 0, 0, 0.24);
    font: 12px/1.4 ui-monospace, SFMono-Regular, Menlo, monospace;
    pointer-events: none;
  }}
  .marker {{
    position: absolute;
    top: 35px;
    height: 14px;
    border-left: 2px solid #6d5dfc;
    color: #4f46e5;
  }}
  .marker span {{
    position: absolute;
    top: -20px;
    left: 4px;
    padding: 1px 5px;
    border-radius: 5px;
    background: rgba(109, 93, 252, 0.1);
    white-space: nowrap;
    font-size: 11px;
  }}
  section {{ margin-top: 26px; }}
  table {{
    width: 100%;
    border-collapse: collapse;
    background: var(--surface);
    border: 1px solid var(--line);
    border-radius: 10px;
    overflow: hidden;
  }}
  th, td {{
    text-align: left;
    padding: 10px 12px;
    border-bottom: 1px solid var(--line);
    vertical-align: top;
  }}
  tr.selected {{
    background: #fff1e8;
    box-shadow: inset 5px 0 0 var(--transition);
  }}
  tr.selected td {{
    border-bottom-color: #f3c6a8;
  }}
  th {{
    color: var(--muted);
    font-size: 12px;
    text-transform: uppercase;
    letter-spacing: 0.05em;
  }}
  code {{
    color: var(--muted);
    font: 12px/1.3 ui-monospace, SFMono-Regular, Menlo, monospace;
  }}
  .pill {{
    display: inline-block;
    min-width: 70px;
    text-align: center;
    border-radius: 999px;
    padding: 3px 8px;
    color: white;
    font-size: 12px;
  }}
  .pill.loop {{ background: var(--loop); }}
  .pill.transition {{ background: var(--transition); }}
</style>
</head>
<body>
<main>
  <h1>Masko Playback Timeline</h1>
  <div class="meta">
    Window: {escape(format_time(window_start, tz))} - {escape(format_time(window_end, tz))}
    local ({escape(getattr(tz, 'key', str(tz)))}) / {escape(format_time(window_start, timezone.utc))} - {escape(format_time(window_end, timezone.utc))} UTC.
    Content played = wall duration x playback speed.
  </div>
  <div class="meta">
    Timeline: <code>{escape(timeline_path)}</code><br>
    Markers: <code>{escape(marker_path or 'not loaded')}</code><br>
    Run: <code>{escape(run_id or 'all runs')}</code>
  </div>
  <div class="cards">
    <div class="card"><strong>{len(visible)}</strong><span>visible segments</span></div>
    <div class="card"><strong>{loops}</strong><span>loops</span></div>
    <div class="card"><strong>{transitions}</strong><span>transitions</span></div>
    <div class="card"><strong>{cuts}</strong><span>potential cuts</span></div>
  </div>
  <div class="legend">
    <span><i class="swatch" style="background:var(--loop)"></i>Loop video</span>
    <span><i class="swatch" style="background:var(--transition)"></i>Transition video</span>
    <span><i class="swatch" style="background:var(--coffee)"></i>Coffee-related ({coffee})</span>
    <span><i class="swatch" style="border:3px solid var(--cut)"></i>Potential cut / incomplete</span>
    <span><i class="swatch" style="border-left:3px solid #6d5dfc"></i>Input/request marker</span>
  </div>
  <div class="wrap">
    <div class="axis">
      {''.join(ticks)}
      {''.join(marker_items)}
      {''.join(bars)}
    </div>
  </div>
  <section>
    <h2>Visible Segments</h2>
    <table>
      <thead>
        <tr>
          <th>Start</th><th>End</th><th>Type</th><th>Video</th>
          <th>Wall</th><th>Speed</th><th>Content</th><th>Authored</th>
          <th>Played</th><th>Status</th>
        </tr>
      </thead>
      <tbody>{''.join(table_rows)}</tbody>
    </table>
  </section>
</main>
<script>
  const hoverTip = document.createElement('div');
  hoverTip.className = 'hover-tip';
  document.body.appendChild(hoverTip);

  function moveTip(event) {{
    const margin = 14;
    const pad = 12;
    hoverTip.style.left = `${{event.clientX + margin}}px`;
    hoverTip.style.top = `${{event.clientY + margin}}px`;
    const rect = hoverTip.getBoundingClientRect();
    let left = event.clientX + margin;
    let top = event.clientY + margin;
    if (left + rect.width > window.innerWidth - pad) {{
      left = event.clientX - rect.width - margin;
    }}
    if (top + rect.height > window.innerHeight - pad) {{
      top = event.clientY - rect.height - margin;
    }}
    hoverTip.style.left = `${{Math.max(pad, left)}}px`;
    hoverTip.style.top = `${{Math.max(pad, top)}}px`;
  }}

  document.querySelectorAll('[data-tip]').forEach((node) => {{
    node.addEventListener('mouseenter', (event) => {{
      hoverTip.textContent = node.getAttribute('data-tip') || '';
      hoverTip.style.display = 'block';
      moveTip(event);
    }});
    node.addEventListener('mousemove', moveTip);
    node.addEventListener('mouseleave', () => {{
      hoverTip.style.display = 'none';
    }});
  }});

  function selectSegment(rowId) {{
    if (!rowId) return;
    document.querySelectorAll('[data-segment-row].selected').forEach((row) => {{
      row.classList.remove('selected');
    }});
    document.querySelectorAll('.bar.selected').forEach((bar) => {{
      bar.classList.remove('selected');
    }});
    const row = document.getElementById(rowId);
    const bar = document.querySelector(`.bar[data-row-id="${{CSS.escape(rowId)}}"]`);
    if (row) {{
      row.classList.add('selected');
      row.scrollIntoView({{ block: 'center', behavior: 'smooth' }});
    }}
    if (bar) {{
      bar.classList.add('selected');
    }}
  }}

  document.querySelectorAll('.bar[data-row-id]').forEach((bar) => {{
    bar.addEventListener('click', () => selectSegment(bar.getAttribute('data-row-id')));
    bar.addEventListener('keydown', (event) => {{
      if (event.key === 'Enter' || event.key === ' ') {{
        event.preventDefault();
        selectSegment(bar.getAttribute('data-row-id'));
      }}
    }});
  }});
</script>
</body>
</html>
'''


def main() -> None:
    args = parse_args()
    tz = local_timezone(args.timezone)
    center_local = parse_center_local(args.center_local, tz)
    center_utc = center_local.astimezone(timezone.utc)
    half_window = timedelta(minutes=args.window_minutes / 2)
    window_start = center_utc - half_window
    window_end = center_utc + half_window

    timeline_path = args.timeline or default_timeline_path(center_utc)
    if not timeline_path.exists():
        raise SystemExit(f'Timeline log not found: {timeline_path}')

    rows = load_jsonl(timeline_path)
    run_id = args.run_id or (None if args.all_runs else find_latest_run_id(rows))
    segments = build_segments(rows, run_id, args.all_runs)

    marker_path = args.inputs or timeline_path
    markers = load_markers(marker_path, window_start, window_end)

    output = args.output or default_output_path(center_local)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(
        render_html(
            segments,
            markers,
            window_start,
            window_end,
            tz,
            timeline_path,
            marker_path,
            None if args.all_runs else run_id
        ),
        encoding='utf-8'
    )
    visible_count = sum(1 for item in segments if item.end > window_start and item.start < window_end)
    print(f'Wrote {output}')
    print(f'Visible segments: {visible_count}')
    print(f'Run: {run_id or "all runs"}')


if __name__ == '__main__':
    main()
