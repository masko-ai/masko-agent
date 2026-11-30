"""Masko Agent integration plugin for Hermes Agent.

Observer callbacks remain fail-open and dependency-free. On Hermes versions
that expose tool middleware, clarify calls can wait for Masko's answer before
falling back to Hermes' native question UI. On Hermes versions with approval
transports, approvals can be answered on Masko's card once the config selects
it (security.approval.transport: masko-agent); anything unclear is a denial.
"""

from __future__ import annotations

import json
import http.client
import os
import queue
import sqlite3
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict

MAX_PENDING_EVENTS = 256
# Python's default User-Agent is refused by some proxies in front of masko.ai.
RELAY_USER_AGENT = "masko-agent-hermes-plugin/1.4"
HOOKS = (
    "on_session_start",
    "on_session_end",
    "on_session_finalize",
    "on_session_reset",
    "pre_llm_call",
    "post_llm_call",
    "pre_api_request",
    "post_api_request",
    "api_request_error",
    "pre_tool_call",
    "post_tool_call",
    "pre_approval_request",
    "post_approval_response",
    "subagent_start",
    "subagent_stop",
)
# Hermes asks a question in its own UI (clarify). Plugins can only watch it,
# so Masko shows it with "Answer in Hermes" and closes it once answered.
HUMAN_INPUT_HOOKS = ("on_human_input_request", "on_human_input_resolved")
# Events after which Hermes may have named the conversation. The title goes
# with them, so a Masko Agent on another computer can show it too.
TITLE_HOOKS = frozenset({
    "on_session_start", "pre_llm_call", "post_llm_call",
    "on_session_end", "on_session_finalize",
})
_PENDING: "queue.Queue[tuple[Dict[str, Any], str]]" = queue.Queue(maxsize=MAX_PENDING_EVENTS)
_WORKER_LOCK = threading.Lock()
_WORKER_STARTED = False


def register(ctx):
    for hook_name in HOOKS:
        ctx.register_hook(hook_name, _make_handler(hook_name))
    for hook_name in HUMAN_INPUT_HOOKS:
        # Hermes versions before these hooks only warn; never fail the load.
        try:
            ctx.register_hook(hook_name, _make_human_input_handler(hook_name))
        except Exception:
            pass
    register_middleware = getattr(ctx, "register_middleware", None)
    if callable(register_middleware):
        register_middleware("tool_execution", _tool_execution_middleware)
    register_approval_transport = getattr(ctx, "register_approval_transport", None)
    if callable(register_approval_transport):
        # Only in-process plugins may hold an approval channel; in the plugin
        # host this is refused, and the rest of the plugin must still load.
        try:
            register_approval_transport("masko-agent", _approval_transport)
        except Exception:
            pass


APPROVAL_LABELS = {
    "once": "Allow once",
    "session": "Allow for this session",
    "always": "Always allow",
    "deny": "Deny",
}


def _approval_transport(request):
    """Show a Hermes approval on Masko's card and return the person's choice.
    Only the choices Hermes allows are offered; no answer, no Masko, or an
    answer that is not one of them is a denial. Hermes gets exactly one
    answer, before its own deadline, whatever fails here."""
    try:
        choice = _approval_choice(request)
    except KeyboardInterrupt:
        raise
    except Exception:
        choice = "deny"
    return request.respond(choice)


def _approval_budget(timeout_seconds: Any) -> float:
    """How long the card may wait: inside Hermes's own deadline, with a
    margin for the answer to travel back."""
    try:
        total = float(timeout_seconds or 60)
    except (TypeError, ValueError):
        total = 60.0
    if total <= 0:
        return 0.0
    return max(0.0, total - min(2.0, total / 4))


def _approval_choice(request) -> str:
    token = _token()
    try:
        allowed = [c for c in getattr(request, "allowed_choices", ()) or () if c in APPROVAL_LABELS]
    except TypeError:
        allowed = []
    if not token or not allowed:
        return "deny"
    description = str(getattr(request, "description", "") or "").strip()
    question = f"Hermes wants to run: {getattr(request, 'command', '')}"
    if description:
        question += f" ({description})"
    payload = {
        "kind": "clarify",
        "request_id": str(getattr(request, "request_id", "") or "") or None,
        "session_id": str(getattr(request, "session_key", "") or "") or None,
        "cwd": os.environ.get("TERMINAL_CWD") or os.getcwd(),
        "question": question[:600],
        "choices": [APPROVAL_LABELS[c] for c in allowed],
    }
    timeout = _approval_budget(getattr(request, "timeout_seconds", 60))
    if timeout <= 0:
        return "deny"
    response = _request_interaction(payload, token, timeout=timeout)
    answer = response.get("answer") if isinstance(response, dict) else None
    for choice in allowed:
        if isinstance(answer, str) and answer.strip() == APPROVAL_LABELS[choice]:
            return choice
    return "deny"


def _make_handler(hook_name: str):
    def _handler(**kwargs):
        _emit(hook_name, kwargs)
        return None

    return _handler


def _make_human_input_handler(hook_name: str):
    def _handler(**kwargs):
        # Approvals already reach the card through the approval transport and
        # pre_approval_request; sudo asks for a password, which stays in Hermes.
        if kwargs.get("kind") == "clarify":
            _emit(hook_name, kwargs)
        return None

    return _handler


def _emit(hook_name: str, payload: Dict[str, Any]) -> None:
    token = _token()
    if not token:
        return

    body = {
        "event": hook_name,
        "session_id": payload.get("session_id") or payload.get("session_key"),
        "cwd": payload.get("cwd") or payload.get("working_directory"),
        "tool_name": payload.get("tool_name"),
        "tool_input": payload.get("args"),
        "tool_response": payload.get("result"),
        "tool_use_id": payload.get("tool_call_id"),
        "message": _message_for(hook_name, payload),
        "status": payload.get("status"),
        "model": payload.get("model") or payload.get("response_model"),
        "agent_id": payload.get("child_subagent_id") or payload.get("parent_subagent_id"),
        "agent_type": payload.get("subagent_type"),
        "task_id": payload.get("task_id") or payload.get("turn_id"),
        "task_subject": payload.get("task_subject") or payload.get("user_message"),
        "payload": payload,
    }
    _post_async(body, token)


def _tool_execution_middleware(
    tool_name: str,
    args: Dict[str, Any],
    next_call,
    **context: Any,
):
    """Route Hermes clarify through Masko, with native UI as the fallback.

    Hermes 0.23 and later send `questions` (a list); older ones one
    `question`. Each question is one card on the mascot; if any is not
    answered there, Hermes asks in its own UI instead.
    """
    if tool_name != "clarify" or not isinstance(args, dict):
        return next_call(args)
    token = _token()
    if not token:
        return next_call(args)
    context_payload = {
        "session_id": str(context.get("session_id") or "").strip() or None,
        "cwd": os.environ.get("TERMINAL_CWD") or os.getcwd(),
    }
    request_id = str(context.get("tool_call_id") or "").strip() or None

    def ask(question: str, choices: list[str], suffix: str = "") -> str | None:
        payload = {
            "kind": "clarify",
            "request_id": f"{request_id}{suffix}" if request_id else None,
            "question": question,
            "choices": choices,
            **context_payload,
        }
        try:
            response = _request_interaction(payload, token)
        except KeyboardInterrupt:
            raise
        except Exception:
            # Fail open: Hermes asks in its own UI instead (I23).
            return None
        answer = response.get("answer") if isinstance(response, dict) else None
        return answer.strip() if isinstance(answer, str) and answer.strip() else None

    questions = args.get("questions")
    if isinstance(questions, list):
        responses = []
        for index, item in enumerate(questions):
            if not isinstance(item, dict) or item.get("multi_select"):
                return next_call(args)
            question = str(item.get("question") or "").strip()
            choices = _normalize_choices(item.get("choices"))
            answer = ask(question, choices, f"-q{index}") if question else None
            if answer is None:
                return next_call(args)
            responses.append({
                "question": question,
                "choices_offered": choices or None,
                "status": "answered",
                "user_response": answer,
            })
        if not responses:
            return next_call(args)
        return json.dumps({"responses": responses, "outcome": "answered"}, ensure_ascii=False)

    question = str(args.get("question") or "").strip()
    if not question:
        return next_call(args)
    choices = _normalize_choices(args.get("choices"))
    answer = ask(question, choices)
    if answer is None:
        return next_call(args)
    return json.dumps(
        {
            "question": question,
            "choices_offered": choices or None,
            "user_response": answer,
        },
        ensure_ascii=False,
    )


def _normalize_choices(value: Any) -> list[str]:
    if not isinstance(value, list):
        return []
    choices: list[str] = []
    for item in value:
        text = ""
        if isinstance(item, str):
            text = item.strip()
        elif isinstance(item, dict):
            for key in ("label", "description", "text", "title"):
                candidate = item.get(key)
                if isinstance(candidate, str) and candidate.strip():
                    text = candidate.strip()
                    break
        if text:
            choices.append(text)
        if len(choices) == 4:
            break
    return choices


def _request_interaction(body: Dict[str, Any], token: str, timeout: float | None = None) -> Dict[str, Any]:
    if timeout is None:
        try:
            timeout = max(
                1.0,
                float(os.environ.get("MASKO_AGENT_HERMES_INTERACTION_TIMEOUT") or "600"),
            )
        except ValueError:
            timeout = 600.0
    # Events queued before this question must reach Masko first: a late
    # "turn started" would close the question's card as soon as it opens.
    # The flush counts against the timeout, so the whole call never takes
    # longer than `timeout` (invariant I24).
    started = time.monotonic()
    _flush_pending_events(min(3.0, timeout / 2))
    timeout = max(0.1, timeout - (time.monotonic() - started))
    if _uses_relay(token):
        return _relay_interaction(body, timeout)

    completed = threading.Event()
    cancelled = threading.Event()
    state: Dict[str, Any] = {"connection": None, "result": {}}
    state_lock = threading.Lock()

    def _perform_request() -> None:
        connection = None
        try:
            endpoint = urllib.parse.urlsplit(_endpoint("/v1/hermes/interactions"))
            if endpoint.scheme not in ("http", "https") or not endpoint.hostname:
                return
            connection_type = (
                http.client.HTTPSConnection
                if endpoint.scheme == "https"
                else http.client.HTTPConnection
            )
            connection = connection_type(
                endpoint.hostname,
                endpoint.port,
                timeout=timeout,
            )
            with state_lock:
                state["connection"] = connection
            if cancelled.is_set():
                return

            data = json.dumps(_json_safe(body), separators=(",", ":")).encode("utf-8")
            path = endpoint.path or "/"
            if endpoint.query:
                path += "?" + endpoint.query
            connection.request(
                "POST",
                path,
                body=data,
                headers={
                    "Authorization": f"Bearer {token}",
                    "Content-Type": "application/json",
                },
            )
            response = connection.getresponse()
            decoded = json.loads(response.read().decode("utf-8"))
            if (
                not cancelled.is_set()
                and isinstance(decoded, dict)
                and decoded.get("status") == "answered"
            ):
                state["result"] = decoded
        except Exception:
            # Fail open: any network or HTTP error is "no answer" (I23).
            pass
        finally:
            if connection is not None:
                connection.close()
            completed.set()

    thread = threading.Thread(target=_perform_request, daemon=True)
    thread.start()

    try:
        from tools.environments.base import touch_activity_if_due
    except Exception:
        touch_activity_if_due = None
    try:
        from tools.interrupt import is_interrupted
    except Exception:
        is_interrupted = lambda: False

    now = time.monotonic()
    deadline = now + timeout
    activity_state = {"last_touch": now, "start": now}

    def _cancel_request() -> None:
        cancelled.set()
        with state_lock:
            connection = state["connection"]
        if connection is not None:
            connection.close()

    try:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            if completed.wait(timeout=min(1.0, remaining)):
                return state["result"]
            if is_interrupted():
                _cancel_request()
                raise KeyboardInterrupt
            if touch_activity_if_due is not None:
                touch_activity_if_due(activity_state, "waiting for Masko answer")
    except KeyboardInterrupt:
        _cancel_request()
        raise

    _cancel_request()
    return {}


def _token() -> str | None:
    """The local Masko Agent token, or "relay" when this machine has no Masko
    Agent but is paired with one through masko.ai."""
    value = os.environ.get("MASKO_AGENT_API_TOKEN")
    if value:
        return value
    try:
        value = (Path.home() / ".masko-agent" / "http-api-token").read_text(encoding="utf-8").strip()
        if value:
            return value
    except OSError:
        pass
    return "relay" if _relay() else None


def _relay() -> tuple[str, str] | None:
    """masko.ai relay settings from pairing (~/.hermes/masko-relay.json) or
    MASKO_RELAY_URL / MASKO_RELAY_KEY: (base URL, relay key)."""
    url, key = os.environ.get("MASKO_RELAY_URL"), os.environ.get("MASKO_RELAY_KEY")
    if not (url and key):
        try:
            saved = json.loads((Path.home() / ".hermes" / "masko-relay.json").read_text(encoding="utf-8"))
            url, key = saved.get("base_url"), saved.get("relay_key")
        except (OSError, ValueError):
            return None
    if not (isinstance(url, str) and isinstance(key, str) and url and key):
        return None
    return url.rstrip("/"), key


def _uses_relay(token: str) -> bool:
    return token == "relay" or (not os.environ.get("MASKO_AGENT_URL") and not os.environ.get("MASKO_AGENT_PORT")
                                and not _read_masko_port() and _relay() is not None)


# masko.ai refuses relay messages over 16 KB. The mascot only needs the
# event's kind and short texts, so big raw fields are shortened first, then
# the texts a card shows, then anything else but the ids.
RELAY_MAX_BYTES = 15_000
RELAY_SHRINK_ORDER = (
    "payload", "tool_response", "tool_input", "message",
    "task_subject", "session_title", "question", "choices",
)
RELAY_KEPT_FIELDS = frozenset({"event", "kind", "session_id", "tool_use_id", "request_id"})


def _encoded(value: Any) -> bytes:
    return json.dumps(_json_safe(value), separators=(",", ":")).encode("utf-8")


def _shortened(value: Any) -> Any:
    if isinstance(value, str):
        return value[:500] + "..." if len(value) > 500 else value
    if isinstance(value, list) and all(isinstance(item, str) for item in value):
        return [_shortened(item) for item in value[:4]]
    return None


def _fit_relay(body: Dict[str, Any]) -> bytes:
    """The relay message, at most RELAY_MAX_BYTES unless its ids alone are
    bigger; event, kind, session, tool and request ids are never changed."""
    data = _encoded(body)
    if len(data) <= RELAY_MAX_BYTES:
        return data
    body = json.loads(data.decode("utf-8"))
    inner = body.get("body") if isinstance(body.get("body"), dict) else body
    for field in RELAY_SHRINK_ORDER:
        if field not in inner:
            continue
        inner[field] = _shortened(inner[field])
        data = _encoded(body)
        if len(data) <= RELAY_MAX_BYTES:
            return data
    # Still too big: drop every other field, biggest first.
    for field in sorted(
        (key for key in inner if key not in RELAY_KEPT_FIELDS and inner[key] is not None),
        key=lambda key: -len(_encoded(inner[key])),
    ):
        inner[field] = None
        data = _encoded(body)
        if len(data) <= RELAY_MAX_BYTES:
            return data
    return data


def _relay_call(path: str, body: Dict[str, Any], timeout: float) -> Dict[str, Any] | None:
    relay = _relay()
    if not relay:
        return None
    base, key = relay
    request = urllib.request.Request(
        base + path,
        data=_fit_relay(body),
        method="POST",
        headers={"x-masko-relay": key, "Content-Type": "application/json", "User-Agent": RELAY_USER_AGENT},
    )
    try:
        decoded = json.loads(urllib.request.urlopen(request, timeout=timeout).read().decode("utf-8"))
    except Exception:
        # http.client.HTTPException (BadStatusLine, IncompleteRead) is neither
        # an OSError nor a ValueError; nothing may escape into Hermes (I23).
        return None
    data = decoded.get("data") if isinstance(decoded, dict) else None
    return data if isinstance(data, dict) else None


def _relay_interaction(body: Dict[str, Any], timeout: float) -> Dict[str, Any]:
    """Sends a question or approval through masko.ai and waits for the answer
    in rounds of up to 25 s, for at most `timeout` seconds. Each round runs on
    a thread, so Hermes's Ctrl+C still stops the wait at once. When the wait
    ends without an answer, the Mac is told to close the card."""
    body = dict(body)
    body["request_id"] = body.get("request_id") or f"masko-{time.time_ns()}"
    try:
        from tools.environments.base import touch_activity_if_due
    except Exception:
        touch_activity_if_due = None
    try:
        from tools.interrupt import is_interrupted
    except Exception:
        is_interrupted = lambda: False

    now = time.monotonic()
    deadline = now + timeout
    activity_state = {"last_touch": now, "start": now}
    request: Dict[str, Any] = {"body": body, "wait": _relay_wait_ms(deadline)}
    reply: Dict[str, Any] | None = None
    try:
        while time.monotonic() < deadline:
            result: Dict[str, Any] = {}
            done = threading.Event()

            def _round(payload=request) -> None:
                try:
                    result["reply"] = _relay_call("/api/relay/interactions", payload, timeout=40)
                finally:
                    done.set()

            threading.Thread(target=_round, daemon=True).start()
            # The round may hang past the deadline; the wait never does.
            while not done.wait(timeout=max(0.01, min(1.0, deadline - time.monotonic()))):
                if time.monotonic() >= deadline:
                    break
                if is_interrupted():
                    raise KeyboardInterrupt
                if touch_activity_if_due is not None:
                    touch_activity_if_due(activity_state, "waiting for Masko answer")
            reply = result.get("reply")
            if not isinstance(reply, dict) or reply.get("status") != "pending":
                break
            request = {"id": reply.get("id"), "wait": _relay_wait_ms(deadline)}
    except KeyboardInterrupt:
        _cancel_on_mac_later(body)
        raise
    if isinstance(reply, dict) and reply.get("status") == "answered" and isinstance(reply.get("answer"), dict):
        return reply["answer"]
    _cancel_on_mac_later(body)
    return {}


def _relay_wait_ms(deadline: float) -> int:
    """How long masko.ai may hold one round: at most 25 s, never past the deadline."""
    return int(max(0.1, min(25.0, deadline - time.monotonic())) * 1000)


def _cancel_on_mac_later(body: Dict[str, Any]) -> None:
    """Closes the card off the caller's thread, so the caller's deadline holds."""
    threading.Thread(target=_cancel_on_mac, args=(body,), daemon=True).start()


def _flush_pending_events(limit: float) -> None:
    """Waits, at most `limit` seconds, until the events already queued are
    sent, the relay's held mascot states included."""
    deadline = time.monotonic() + limit
    while _PENDING.unfinished_tasks and time.monotonic() < deadline:
        time.sleep(0.05)
    _RELAY_EVENTS.release()
    while _RELAY_EVENTS.outstanding() and time.monotonic() < deadline:
        time.sleep(0.05)


def _cancel_on_mac(body: Dict[str, Any]) -> None:
    """Closes the card of a question Hermes stopped waiting for."""
    _relay_call("/api/relay/events", {"body": {
        "event": "masko_interaction_cancelled",
        "session_id": body.get("session_id"),
        "payload": {"request_id": body.get("request_id")},
    }}, timeout=5)


def _message_for(hook_name: str, payload: Dict[str, Any]) -> str | None:
    if hook_name in HUMAN_INPUT_HOOKS:
        return payload.get("prompt")
    if hook_name == "pre_approval_request":
        return payload.get("description") or payload.get("command")
    if hook_name == "post_approval_response":
        choice = payload.get("choice")
        return f"Hermes approval: {choice}" if choice else None
    return (
        payload.get("user_message")
        or payload.get("assistant_response")
        or payload.get("error_message")
        or payload.get("reason")
    )


def _post_async(body: Dict[str, Any], token: str) -> None:
    _ensure_worker()
    try:
        _PENDING.put_nowait((body, token))
    except queue.Full:
        return


def _ensure_worker() -> None:
    global _WORKER_STARTED
    if _WORKER_STARTED:
        return
    with _WORKER_LOCK:
        if _WORKER_STARTED:
            return
        thread = threading.Thread(target=_worker, daemon=True)
        thread.start()
        _WORKER_STARTED = True


def _worker() -> None:
    while True:
        body, token = _PENDING.get()
        try:
            _post(body, token)
        except Exception:
            # The one worker must never die: later events would be dropped (I23).
            pass
        finally:
            _PENDING.task_done()


def _post(body: Dict[str, Any], token: str) -> None:
    if body.get("event") in TITLE_HOOKS and body.get("session_id"):
        title = _session_title(str(body["session_id"]))
        if title:
            body["session_title"] = title
    if _uses_relay(token):
        _RELAY_EVENTS.offer(body)
        return
    try:
        data = json.dumps(_json_safe(body), separators=(",", ":")).encode("utf-8")
        request = urllib.request.Request(
            _endpoint("/v1/hermes/events"),
            data=data,
            method="POST",
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
            },
        )
        urllib.request.urlopen(request, timeout=0.4).read()
    except Exception:
        return


# Events that open or close a card on the Mac: never held back.
RELAY_IMMEDIATE_EVENTS = frozenset({
    "pre_approval_request", "post_approval_response",
    "on_human_input_request", "on_human_input_resolved",
})
SESSION_END_EVENTS = frozenset({"on_session_end", "on_session_finalize", "on_session_reset"})
# At most one relay event per session in this many seconds.
RELAY_EVENT_INTERVAL = 1.0
RELAY_REMEMBERED_SESSIONS = 256


def _mascot_state(body: Dict[str, Any]) -> str:
    """What the mascot shows for this event: an event that leaves it the same
    is not sent through the relay. The running tool is part of the state, as
    a canvas can react to a tool by name."""
    event = body.get("event")
    if event == "on_session_start":
        return "started"
    if event in SESSION_END_EVENTS:
        return "ended"
    if event == "post_llm_call":
        return "idle"
    if event == "api_request_error":
        return "error"
    if event == "pre_tool_call":
        return f"tool:{body.get('tool_name') or ''}"
    if event == "post_tool_call":
        payload = body.get("payload") if isinstance(body.get("payload"), dict) else {}
        status = str(body.get("status") or "").lower()
        if status in ("error", "failed", "failure", "cancelled", "canceled") or payload.get("error") is not None:
            return "tool_failed"
        return "working"
    if event == "subagent_start":
        return "subagent"
    if event in RELAY_IMMEDIATE_EVENTS:
        return str(event)
    # pre_llm_call, the api requests and subagent_stop: working on the turn.
    return "working"


class _RelayCoalescer:
    """Sends relay events only when the mascot's state changes, at most one
    per session every `interval` seconds; the latest state wins. A card's
    events go at once, after the state held before them. Local delivery to
    the Mac's own app never comes here.

    Thread-safe: `offer` runs on the plugin's worker, `release` on Hermes's
    thread before a question, and held events are sent by one daemon thread.
    One send at a time per session, so a session's events keep their order."""

    def __init__(self, send, interval: float = RELAY_EVENT_INTERVAL, clock=time.monotonic):
        self._send = send
        self._interval = interval
        self._clock = clock
        self._lock = threading.Condition()
        self._sent_state: Dict[str, str] = {}
        self._sent_at: Dict[str, float] = {}
        self._held: Dict[str, Dict[str, Any]] = {}
        self._busy: set[str] = set()
        self._thread_started = False

    def offer(self, body: Dict[str, Any]) -> None:
        session = str(body.get("session_id") or "")
        state = _mascot_state(body)
        with self._lock:
            if body.get("event") in RELAY_IMMEDIATE_EVENTS:
                while session in self._busy:
                    self._lock.wait()
                batch = [b for b in (self._held.pop(session, None), body) if b is not None]
            elif state == self._sent_state.get(session) and session not in self._busy:
                # Back to what the Mac already shows: nothing to send.
                self._held.pop(session, None)
                return
            elif (session in self._held or session in self._busy
                  or self._clock() - self._sent_at.get(session, float("-inf")) < self._interval):
                self._held[session] = body
                self._start_thread()
                self._lock.notify_all()
                return
            else:
                batch = [body]
            self._busy.add(session)
            self._sent_at[session] = self._clock()
        self._deliver(session, batch)

    def release(self) -> None:
        """Sends every held event now (before a question goes out)."""
        with self._lock:
            for session in self._held:
                self._sent_at[session] = float("-inf")
            if self._held:
                self._start_thread()
                self._lock.notify_all()

    def outstanding(self) -> int:
        with self._lock:
            return len(self._held) + len(self._busy)

    def _deliver(self, session: str, batch: list) -> None:
        try:
            for body in batch:
                try:
                    sent = self._send(body) is not None
                except Exception:
                    sent = False
                with self._lock:
                    if body.get("event") in SESSION_END_EVENTS:
                        self._sent_state.pop(session, None)
                    elif sent:
                        # A failed send is not remembered, so the state goes again.
                        self._sent_state[session] = _mascot_state(body)
                        while len(self._sent_state) > RELAY_REMEMBERED_SESSIONS:
                            self._sent_state.pop(next(iter(self._sent_state)))
        finally:
            with self._lock:
                self._busy.discard(session)
                self._sent_at[session] = self._clock()
                while len(self._sent_at) > RELAY_REMEMBERED_SESSIONS and not self._held:
                    self._sent_at.pop(next(iter(self._sent_at)))
                self._lock.notify_all()

    def _start_thread(self) -> None:
        if not self._thread_started:
            self._thread_started = True
            threading.Thread(target=self._run, daemon=True).start()

    def _run(self) -> None:
        while True:
            with self._lock:
                due = None
                while due is None:
                    now = self._clock()
                    wait = None
                    for session in self._held:
                        if session in self._busy:
                            continue
                        left = self._sent_at.get(session, float("-inf")) + self._interval - now
                        if left <= 0:
                            due = session
                            break
                        wait = left if wait is None else min(wait, left)
                    if due is None:
                        self._lock.wait(timeout=wait)
                body = self._held.pop(due)
                if _mascot_state(body) == self._sent_state.get(due):
                    continue
                self._busy.add(due)
                self._sent_at[due] = now
            try:
                self._deliver(due, [body])
            except Exception:
                pass


_RELAY_EVENTS = _RelayCoalescer(lambda body: _relay_call("/api/relay/events", {"body": body}, timeout=5))


def _session_title(session_id: str) -> str | None:
    """The title Hermes gave this conversation, read-only from its state.db.
    Runs on the worker thread, never on Hermes's own."""
    home = os.environ.get("HERMES_HOME") or str(Path.home() / ".hermes")
    path = Path(home) / "state.db"
    if not path.is_file():
        return None
    try:
        connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=0.2)
        try:
            row = connection.execute(
                "SELECT title FROM sessions WHERE (id = ? OR session_key = ?) AND title != '' "
                "ORDER BY started_at DESC LIMIT 1",
                (session_id, session_id),
            ).fetchone()
        finally:
            connection.close()
    except sqlite3.Error:
        return None
    title = row[0].strip() if row and isinstance(row[0], str) else ""
    return title[:200] or None


def _endpoint(path: str) -> str:
    base_url = os.environ.get("MASKO_AGENT_URL")
    if base_url:
        return base_url.rstrip("/") + path

    port = os.environ.get("MASKO_AGENT_PORT") or _read_masko_port()
    if not port:
        # No guessed port: another user's program could be listening there
        # while Masko is not running, and would get the token.
        raise ValueError("Masko Agent is not running")
    return f"http://127.0.0.1:{port}{path}"


def _read_masko_port() -> str:
    try:
        value = (Path.home() / ".masko-agent" / "port").read_text(encoding="utf-8").strip()
        if value.isdigit() and 1 <= int(value) <= 65535:
            return value
        return ""
    except OSError:
        return ""


def _json_safe(value: Any) -> Any:
    if value is None or isinstance(value, (str, int, float, bool)):
        return value
    if isinstance(value, dict):
        return {str(key): _json_safe(val) for key, val in value.items()}
    if isinstance(value, (list, tuple)):
        return [_json_safe(item) for item in value]
    return str(value)
