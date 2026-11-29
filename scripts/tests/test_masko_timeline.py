import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).parents[1] / 'masko-timeline'


class MaskoTimelineQueryTests(unittest.TestCase):
    def test_latest_reads_rotations_in_chronological_order(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            current = root / 'timeline-20260713.jsonl'
            rotated = root / 'timeline-20260713.jsonl.1'
            rotated.write_text(json.dumps(self.row(1, 'runtime.started')) + '\n')
            current.write_text(json.dumps(self.row(2, 'runtime.ready')) + '\n')

            rows = self.run_query(root, '--format', 'json')

            self.assertEqual([row['seq'] for row in rows], [1, 2])

    def test_surface_filter_returns_queryable_geometry(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            current = root / 'timeline-20260713.jsonl'
            geometry = self.row(1, 'surface.host.observed')
            geometry.update({'app_id': 'masko-update', 'surface_id': 'app-update'})
            current.write_text(json.dumps(geometry) + '\n')

            rows = self.run_query(
                root,
                '--surface',
                'masko-update:app-update',
                '--format',
                'json',
            )

            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]['event'], 'surface.host.observed')

    def test_presentation_filter_keeps_one_surface_lifecycle(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            current = root / 'timeline-20260713.jsonl'
            first = self.row(1, 'surface.requested')
            first['surface_presentation_id'] = 'presentation-a'
            second = self.row(2, 'surface.requested')
            second['surface_presentation_id'] = 'presentation-b'
            current.write_text(
                json.dumps(first) + '\n' + json.dumps(second) + '\n'
            )

            rows = self.run_query(
                root,
                '--presentation',
                'presentation-b',
                '--format',
                'json',
            )

            self.assertEqual([row['seq'] for row in rows], [2])

    def test_table_delta_resets_between_runtime_runs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            current = root / 'timeline-20260713.jsonl'
            first = self.row(1, 'runtime.ready')
            first['monotonic_ms'] = 900
            second = self.row(2, 'runtime.ready')
            second['run_id'] = 'next-run'
            second['monotonic_ms'] = 10
            current.write_text(json.dumps(first) + '\n' + json.dumps(second) + '\n')

            environment = dict(os.environ)
            environment['MASKO_TIMELINE_DIRECTORY'] = str(root)
            output = subprocess.check_output(
                [str(SCRIPT)],
                env=environment,
                text=True,
            )

            self.assertNotIn('-890', output)

    def run_query(self, directory: Path, *arguments: str):
        environment = dict(os.environ)
        environment['MASKO_TIMELINE_DIRECTORY'] = str(directory)
        output = subprocess.check_output(
            [str(SCRIPT), *arguments],
            env=environment,
            text=True,
        )
        return [json.loads(line) for line in output.splitlines() if line]

    @staticmethod
    def row(sequence: int, event: str):
        return {
            'schema_version': 1,
            'ts': f'2026-07-13T00:00:0{sequence}.000Z',
            'monotonic_ms': sequence,
            'seq': sequence,
            'run_id': 'run',
            'event_id': f'event-{sequence}',
            'trace_id': f'trace-{sequence}',
            'level': 'core',
            'event': event,
            'source': 'test',
            'outcome': 'success',
            'details': {},
        }


if __name__ == '__main__':
    unittest.main()
