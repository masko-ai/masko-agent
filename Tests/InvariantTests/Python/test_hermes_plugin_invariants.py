"""Invariants I23 to I26 of the bundled Hermes plugin, driven on the real
module with its network calls replaced. Run by HermesPluginInvariantTests
(swift test), or alone:

    python3 Tests/InvariantTests/Python/test_hermes_plugin_invariants.py
"""

from __future__ import annotations

import http.client
import importlib.util
import itertools
import json
import os
import random
import socket
import tempfile
import threading
import time
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

# The plugin reads ~/.masko-agent (token, port) and ~/.hermes (relay key,
# state.db). Point both at an empty folder so no check reads the owner's
# files or reaches a running Masko Agent or the production relay.
_HOME = tempfile.mkdtemp(prefix="masko-hermes-checks-")
os.environ["HOME"] = _HOME
os.environ["HERMES_HOME"] = os.path.join(_HOME, ".hermes")
for _name in ("MASKO_AGENT_API_TOKEN", "MASKO_AGENT_URL", "MASKO_AGENT_PORT",
              "MASKO_RELAY_URL", "MASKO_RELAY_KEY"):
    os.environ.pop(_name, None)

# The 6 s approval case runs only with SLOW_PROPERTIES (as the Swift
# property tests' full runs do).
APPROVAL_TIMEOUTS = (3, 6) if os.environ.get("SLOW_PROPERTIES") else (3,)

PLUGIN = (
    Path(__file__).resolve().parents[3]
    / "Sources" / "Resources" / "HermesPlugin" / "masko-agent" / "__init__.py"
)


def load_plugin():
    """A fresh copy of the plugin, so each test has its own worker and queue."""
    spec = importlib.util.spec_from_file_location(f"masko_agent_plugin_{time.time_ns()}", PLUGIN)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# Every way a network call can fail (I23): raised...
FAILURES = [
    urllib.error.URLError("refused"),
    TimeoutError("timed out"),
    http.client.BadStatusLine("garbage"),
    http.client.IncompleteRead(b"par", 10),
    ValueError("bad"),
    RuntimeError("anything else"),
]
# ...or answered with something that is not an answer.
BAD_REPLIES = [b"not json", b"[1, 2]", b'{"data": "pending"}', b'{"data": {"status": "pending", "id": "x"}}']


class FakeResponse:
    def __init__(self, data: bytes):
        self.data = data

    def read(self):
        return self.data


def raising(error):
    def urlopen(*_args, **_kwargs):
        raise error
    return urlopen


def replying(data: bytes):
    def urlopen(*_args, **_kwargs):
        return FakeResponse(data)
    return urlopen


class FakeApproval:
    def __init__(self, allowed, timeout_seconds=60, command="rm -rf build"):
        self.allowed_choices = allowed
        self.timeout_seconds = timeout_seconds
        self.command = command
        self.description = "clean"
        self.request_id = "r-1"
        self.session_key = "s-1"
        self.responses = []

    def respond(self, choice):
        self.responses.append(choice)
        return choice


class SilentServer:
    """Accepts connections and never answers: Masko holding a card forever."""

    def __init__(self):
        self.sock = socket.socket()
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen(16)
        self.port = self.sock.getsockname()[1]
        self.clients = []
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self):
        while True:
            try:
                client, _ = self.sock.accept()
            except OSError:
                return
            self.clients.append(client)

    def close(self):
        for client in self.clients:
            client.close()
        self.sock.close()


class LocalEnv:
    """The plugin talking to a local Masko Agent at `url`."""

    def __init__(self, url="http://127.0.0.1:9", interaction_timeout="1"):
        self.patch = mock.patch.dict(os.environ, {
            "MASKO_AGENT_API_TOKEN": "tok",
            "MASKO_AGENT_URL": url,
            "MASKO_AGENT_HERMES_INTERACTION_TIMEOUT": interaction_timeout,
        })

    def __enter__(self):
        self.patch.start()
        return self

    def __exit__(self, *exc):
        self.patch.stop()


class I23FailOpen(unittest.TestCase):
    """I23: no handler raises into Hermes or blocks it past its timeout, the
    worker never dies, clarify falls back and an approval is a deny.
    PROVED for the bound: every failure x every path below."""

    def test_post_never_raises_and_the_worker_survives_every_failure(self):
        for failure in FAILURES:
            with self.subTest(failure=type(failure).__name__), LocalEnv():
                plugin = load_plugin()
                calls = []

                def urlopen(*_args, **_kwargs):
                    calls.append(1)
                    raise failure

                with mock.patch.object(plugin.urllib.request, "urlopen", urlopen):
                    self.assertIsNone(plugin._post({"event": "pre_tool_call"}, "tok"))
                    for _ in range(3):
                        plugin._emit("pre_tool_call", {"session_id": "s"})
                    deadline = time.monotonic() + 3
                    while len(calls) < 4 and time.monotonic() < deadline:
                        time.sleep(0.01)
                    # One direct call plus three events: the worker handled all three.
                    self.assertEqual(len(calls), 4)

    def test_relay_post_never_raises(self):
        for failure in FAILURES:
            with self.subTest(failure=type(failure).__name__):
                plugin = load_plugin()
                with mock.patch.object(plugin, "_relay", return_value=("https://relay.test", "k")), \
                        mock.patch.object(plugin.urllib.request, "urlopen", raising(failure)):
                    self.assertIsNone(plugin._post({"event": "pre_tool_call"}, "relay"))

    def test_relay_interaction_ends_within_its_timeout(self):
        cases = [raising(f) for f in FAILURES] + [replying(r) for r in BAD_REPLIES]

        def hangs(*_args, **_kwargs):
            time.sleep(10)
            return FakeResponse(b"{}")

        cases.append(hangs)
        for urlopen in cases:
            with self.subTest(urlopen=urlopen):
                plugin = load_plugin()
                with mock.patch.object(plugin, "_relay", return_value=("https://relay.test", "k")), \
                        mock.patch.object(plugin.urllib.request, "urlopen", urlopen):
                    started = time.monotonic()
                    result = plugin._relay_interaction({"kind": "clarify", "question": "Q?"}, timeout=0.3)
                    self.assertEqual(result, {})
                    self.assertLess(time.monotonic() - started, 0.3 + 2.0)

    def test_clarify_falls_back_to_hermes_on_every_failure(self):
        def native(args):
            return "native"

        for failure in FAILURES:
            with self.subTest(failure=type(failure).__name__), LocalEnv():
                plugin = load_plugin()
                connection = mock.MagicMock()
                connection.getresponse.side_effect = failure
                with mock.patch.object(plugin.http.client, "HTTPConnection", return_value=connection):
                    result = plugin._tool_execution_middleware(
                        "clarify", {"question": "Which branch?"}, native, session_id="s", tool_call_id="t"
                    )
                self.assertEqual(result, "native")
        # Nobody listening at all.
        with LocalEnv():
            plugin = load_plugin()
            self.assertEqual(plugin._tool_execution_middleware("clarify", {"question": "Q?"}, native), "native")
        # Remote Hermes: the relay fails or never answers.
        for urlopen in [raising(f) for f in FAILURES] + [replying(r) for r in BAD_REPLIES]:
            plugin = load_plugin()
            with mock.patch.dict(os.environ, {"MASKO_AGENT_HERMES_INTERACTION_TIMEOUT": "1"}), \
                    mock.patch.object(plugin, "_token", return_value="relay"), \
                    mock.patch.object(plugin, "_relay", return_value=("https://relay.test", "k")), \
                    mock.patch.object(plugin.urllib.request, "urlopen", urlopen):
                self.assertEqual(plugin._tool_execution_middleware("clarify", {"question": "Q?"}, native), "native")

    def test_approval_is_one_deny_on_every_failure(self):
        for urlopen in [raising(f) for f in FAILURES] + [replying(r) for r in BAD_REPLIES]:
            with self.subTest(urlopen=urlopen):
                plugin = load_plugin()
                request = FakeApproval(["once", "deny"], timeout_seconds=1)
                with mock.patch.object(plugin, "_token", return_value="relay"), \
                        mock.patch.object(plugin, "_relay", return_value=("https://relay.test", "k")), \
                        mock.patch.object(plugin.urllib.request, "urlopen", urlopen):
                    plugin._approval_transport(request)
                self.assertEqual(request.responses, ["deny"])
        # A request object missing fields, or an interaction that raises.
        plugin = load_plugin()
        broken = mock.MagicMock(spec=["allowed_choices", "respond"])
        broken.allowed_choices = ["once"]
        with mock.patch.object(plugin, "_token", return_value="tok"), \
                mock.patch.object(plugin, "_request_interaction", side_effect=RuntimeError("x")):
            plugin._approval_transport(broken)
        broken.respond.assert_called_once_with("deny")


class I24ApprovalChoices(unittest.TestCase):
    """I24: one answer, inside allowed_choices or deny, and only an exact
    label counts (surrounding whitespace aside, as the card trims it).
    PROVED: all 16 subsets x 12 answers, plus allowed lists with unknown
    values; timing on the stated cases."""

    LABELS = {"once": "Allow once", "session": "Allow for this session", "always": "Always allow", "deny": "Deny"}

    def answers(self):
        values = []
        for label in self.LABELS.values():
            values += [label, f"  {label} ", label.lower()]
        return values + ["yes", "", None, {"answer": "Allow once"}]

    def test_every_subset_and_answer(self):
        plugin = load_plugin()
        for size in range(5):
            for allowed in itertools.combinations(self.LABELS, size):
                for extra in ([], ["maybe"]):
                    for answer in self.answers():
                        request = FakeApproval(list(allowed) + extra)
                        reply = {"answer": answer} if answer is not None else {}
                        with mock.patch.object(plugin, "_token", return_value="tok"), \
                                mock.patch.object(plugin, "_request_interaction", return_value=reply):
                            plugin._approval_transport(request)
                        self.assertEqual(len(request.responses), 1, (allowed, answer))
                        choice = request.responses[0]
                        self.assertIn(choice, set(allowed) | {"deny"}, (allowed, answer))
                        expected = "deny"
                        for key in allowed:
                            if isinstance(answer, str) and answer.strip() == self.LABELS[key]:
                                expected = key
                        self.assertEqual(choice, expected, (allowed, answer))

    def test_the_answer_comes_before_hermes_deadline_even_with_a_backed_up_queue(self):
        server = SilentServer()
        try:
            for timeout_seconds in APPROVAL_TIMEOUTS:
                with self.subTest(timeout_seconds=timeout_seconds), \
                        LocalEnv(url=f"http://127.0.0.1:{server.port}"):
                    plugin = load_plugin()
                    released = threading.Event()
                    # Each queued event takes 1 s to send until the check ends.
                    with mock.patch.object(plugin, "_post", side_effect=lambda *_: released.wait(1)):
                        for _ in range(8):
                            plugin._emit("pre_tool_call", {"session_id": "s"})
                        request = FakeApproval(["once", "deny"], timeout_seconds=timeout_seconds)
                        started = time.monotonic()
                        plugin._approval_transport(request)
                        elapsed = time.monotonic() - started
                        # Drain the queue while _post and the environment are
                        # still replaced: no leftover event is really sent.
                        released.set()
                        plugin._PENDING.join()
                    self.assertEqual(request.responses, ["deny"])
                    self.assertLess(elapsed, timeout_seconds)
        finally:
            server.close()


class I25RelaySize(unittest.TestCase):
    """I25: a relay message is at most RELAY_MAX_BYTES and keeps its ids.
    HELD on 600 random (150 by default, 600 with SLOW_PROPERTIES) field-size combinations (sizes 0, 100, 20000, ASCII
    and non-ASCII text, both message shapes), plus every single-big-field case."""

    FIELDS = ["payload", "tool_response", "tool_input", "message", "task_subject",
              "session_title", "question", "choices"]
    IDS = {"event": "pre_llm_call", "session_id": "session-1", "tool_use_id": "call-7"}

    def text(self, rng, size):
        alphabet = "abcdefghij " if rng.random() < 0.7 else "é中😀\"\\\n"
        return "".join(rng.choice(alphabet) for _ in range(size)) if size < 200 else rng.choice(alphabet) * size

    def body(self, rng, sizes):
        body = dict(self.IDS)
        for field, size in zip(self.FIELDS, sizes):
            if field == "choices":
                body[field] = [self.text(rng, size) for _ in range(4)]
            elif field == "payload":
                body[field] = {"user_message": self.text(rng, size)}
            else:
                body[field] = self.text(rng, size)
        return body

    def check(self, plugin, body, wrapped):
        message = {"body": body, "wait": 25000} if wrapped else {"body": body}
        data = plugin._fit_relay(message)
        self.assertLessEqual(len(data), plugin.RELAY_MAX_BYTES)
        inner = json.loads(data)["body"]
        for key, value in self.IDS.items():
            self.assertEqual(inner[key], value)

    def test_random_bodies_fit(self):
        plugin = load_plugin()
        rng = random.Random(0x5EED)
        for _ in range(600 if os.environ.get("SLOW_PROPERTIES") else 150):
            sizes = [rng.choice([0, 100, 20000]) for _ in self.FIELDS]
            self.check(plugin, self.body(rng, sizes), rng.random() < 0.5)

    def test_one_big_field_fits(self):
        plugin = load_plugin()
        rng = random.Random(7)
        for index in range(len(self.FIELDS)):
            sizes = [100] * len(self.FIELDS)
            sizes[index] = 20000
            for wrapped in (False, True):
                self.check(plugin, self.body(rng, sizes), wrapped)

    def test_suspected_counterexample_a_long_prompt(self):
        """Was: pre_llm_call with a 20,000 character prompt stayed ~20 KB."""
        plugin = load_plugin()
        prompt = "x" * 20000
        body = {**self.IDS, "message": prompt, "task_subject": prompt, "payload": {"user_message": prompt}}
        self.check(plugin, body, False)


class I26RelayCoalescing(unittest.TestCase):
    """I26: through the relay, an event goes only when the mascot's state
    changes, at most one per session per interval, and the latest state
    always arrives; a card's events and questions are never held back, and
    local delivery is unchanged.
    HELD on 20 random event sequences over two sessions (120 with
    SLOW_PROPERTIES), plus the stated cases."""

    INTERVAL = 0.2

    def coalescer(self, plugin):
        sent = []
        lock = threading.Lock()

        def send(body):
            with lock:
                sent.append((time.monotonic(), body["session_id"], body["event"], plugin._mascot_state(body)))
            return {}

        return plugin._RelayCoalescer(send, interval=self.INTERVAL), sent

    def settle(self, coalescer):
        deadline = time.monotonic() + 5
        while coalescer.outstanding() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(coalescer.outstanding(), 0)

    def test_the_same_state_goes_once(self):
        plugin = load_plugin()
        coalescer, sent = self.coalescer(plugin)
        for event in ("pre_llm_call", "pre_api_request", "post_api_request", "subagent_stop"):
            coalescer.offer({"event": event, "session_id": "s"})
            time.sleep(self.INTERVAL * 1.5)
        self.settle(coalescer)
        self.assertEqual([e[2] for e in sent], ["pre_llm_call"])

    def test_a_burst_sends_the_first_and_then_only_the_latest(self):
        plugin = load_plugin()
        coalescer, sent = self.coalescer(plugin)
        coalescer.offer({"event": "pre_llm_call", "session_id": "s"})
        for event, tool in (("pre_tool_call", "a"), ("post_tool_call", "a"), ("pre_tool_call", "b"), ("post_llm_call", None)):
            coalescer.offer({"event": event, "session_id": "s", "tool_name": tool})
        self.settle(coalescer)
        self.assertEqual([e[3] for e in sent], ["working", "idle"])
        self.assertGreaterEqual(sent[1][0] - sent[0][0], self.INTERVAL * 0.9)

    def test_a_state_back_to_the_one_shown_sends_nothing(self):
        plugin = load_plugin()
        coalescer, sent = self.coalescer(plugin)
        coalescer.offer({"event": "pre_llm_call", "session_id": "s"})
        coalescer.offer({"event": "pre_tool_call", "session_id": "s", "tool_name": "a"})
        coalescer.offer({"event": "post_tool_call", "session_id": "s"})
        time.sleep(self.INTERVAL * 2)
        self.settle(coalescer)
        self.assertEqual([e[3] for e in sent], ["working"])

    def test_a_card_event_goes_at_once_after_the_held_state(self):
        plugin = load_plugin()
        coalescer, sent = self.coalescer(plugin)
        coalescer.offer({"event": "pre_llm_call", "session_id": "s"})
        coalescer.offer({"event": "pre_tool_call", "session_id": "s", "tool_name": "terminal"})
        started = time.monotonic()
        coalescer.offer({"event": "pre_approval_request", "session_id": "s"})
        self.assertLess(time.monotonic() - started, self.INTERVAL / 2)
        self.assertEqual([e[2] for e in sent], ["pre_llm_call", "pre_tool_call", "pre_approval_request"])
        for event in ("on_human_input_request", "on_human_input_resolved"):
            coalescer.offer({"event": event, "session_id": "s"})
        self.assertEqual(sent[-2][2], "on_human_input_request")
        self.assertEqual(sent[-1][2], "on_human_input_resolved")

    def test_random_sequences_keep_the_rate_and_the_latest_state(self):
        plugin = load_plugin()
        rng = random.Random(0xC0A1)
        events = ["pre_llm_call", "post_llm_call", "pre_tool_call", "post_tool_call",
                  "pre_api_request", "api_request_error", "subagent_start", "on_session_start"]
        for _ in range(120 if os.environ.get("SLOW_PROPERTIES") else 20):
            coalescer, sent = self.coalescer(plugin)
            last = {}
            for _ in range(rng.randint(1, 25)):
                session = rng.choice(["a", "b"])
                body = {"event": rng.choice(events), "session_id": session, "tool_name": rng.choice(["x", "y"])}
                coalescer.offer(body)
                last[session] = plugin._mascot_state(body)
                time.sleep(rng.choice([0, 0, 0.01, 0.05]))
            self.settle(coalescer)
            for session, state in last.items():
                mine = [e for e in sent if e[1] == session]
                self.assertTrue(mine, session)
                self.assertEqual(mine[-1][3], state, (session, mine))
                for before, after in zip(mine, mine[1:]):
                    self.assertNotEqual(before[3], after[3], mine)
                    self.assertGreaterEqual(after[0] - before[0], self.INTERVAL * 0.9, mine)

    def test_a_question_goes_after_the_held_state_and_is_never_held(self):
        plugin = load_plugin()
        calls = []

        def relay_call(path, body, timeout):
            calls.append((path, (body.get("body") or {}).get("event")))
            return {"status": "answered", "answer": {"answer": "ok"}} if path == "/api/relay/interactions" else {}

        with mock.patch.object(plugin, "_relay_call", side_effect=relay_call):
            plugin._post({"event": "pre_llm_call", "session_id": "s"}, "relay")
            plugin._post({"event": "pre_tool_call", "session_id": "s", "tool_name": "a"}, "relay")
            for _ in range(3):
                plugin._request_interaction({"kind": "clarify", "question": "Q?", "session_id": "s"}, "relay", timeout=2)
        self.assertEqual(calls[:3], [
            ("/api/relay/events", "pre_llm_call"),
            ("/api/relay/events", "pre_tool_call"),
            ("/api/relay/interactions", None),
        ])
        self.assertEqual([c[0] for c in calls].count("/api/relay/interactions"), 3)

    def test_local_delivery_is_not_coalesced(self):
        with LocalEnv():
            plugin = load_plugin()
            with mock.patch.object(plugin.urllib.request, "urlopen", return_value=FakeResponse(b"{}")) as urlopen:
                for _ in range(3):
                    plugin._post({"event": "pre_api_request", "session_id": "s"}, "tok")
            self.assertEqual(urlopen.call_count, 3)


if __name__ == "__main__":
    unittest.main()
