"""Pair this machine's Hermes with a Masko Agent on another computer.

    python3 ~/.hermes/plugins/masko-agent/pair.py ABCD-2345 [https://masko.ai]

The code comes from Masko Agent (ask an agent there to pair a remote agent).
The relay key is saved, owner-only, in ~/.hermes/masko-relay.json; Hermes's
Masko plugin then sends its state, questions and approvals through masko.ai.

Pairing also sets Hermes up, with Hermes's own commands:
- enables the masko-agent plugin and grants it tools.override (it answers
  Hermes questions on the mascot when Hermes allows it);
- sends approvals to the mascot (security.approval.transport: masko-agent),
  with Hermes's own prompt as the fallback when the Mac does not answer.
An approval transport the person already chose is left alone.
"""
import json, os, shutil, socket, subprocess, sys, urllib.error, urllib.request
from pathlib import Path

PLUGIN = "masko-agent"
MANUAL_STEPS = (
    f"  hermes plugins enable {PLUGIN} --allow-tool-override\n"
    "  hermes config set security.approval.transport masko-agent\n"
    "  hermes config set security.approval.transport_fallback builtin"
)


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    code = sys.argv[1]
    base = (sys.argv[2] if len(sys.argv) > 2 else os.environ.get("MASKO_RELAY_URL") or "https://masko.ai").rstrip("/")
    body = json.dumps({"code": code, "label": f"Hermes on {socket.gethostname()}"}).encode()
    request = urllib.request.Request(base + "/api/relay/pair", data=body, method="POST",
                                     headers={"Content-Type": "application/json",
                                              "User-Agent": "masko-agent-hermes-plugin/1.4"})
    try:
        reply = json.loads(urllib.request.urlopen(request, timeout=20).read().decode())
    except urllib.error.HTTPError as error:
        message = json.loads(error.read() or b"{}").get("error", {}).get("message", str(error))
        print(f"Not paired: {message}")
        return 1
    except (OSError, ValueError) as error:
        print(f"Not paired: {base} could not be reached ({error})")
        return 1
    key = reply.get("data", {}).get("relay_key")
    if not key:
        print("Not paired: no relay key in the answer")
        return 1
    path = Path.home() / ".hermes" / "masko-relay.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"base_url": base, "relay_key": key}))
    os.chmod(path, 0o600)
    print(f"Paired with Masko Agent through {base}.")
    return 0 if set_up_hermes() else 1


def set_up_hermes() -> bool:
    """Enable the plugin and route approvals to the mascot. Prints the manual
    steps and returns False when Hermes's own command cannot do it."""
    hermes = _hermes_command()
    if not hermes:
        return _manual("Hermes's command was not found")

    ok, output = _run(hermes, "plugins", "enable", PLUGIN, "--allow-tool-override")
    if not ok:
        return _manual(f"Could not enable the {PLUGIN} plugin ({output})")

    # `config get` prints the bare value, and fails when the key is unset.
    ok, current = _run(hermes, "config", "get", "security.approval.transport")
    current = current.strip() if ok else ""
    if current in ("", "builtin", "masko-agent"):
        for setting, value in (("security.approval.transport", "masko-agent"),
                               ("security.approval.transport_fallback", "builtin")):
            ok, output = _run(hermes, "config", "set", setting, value)
            if not ok:
                return _manual(f"Could not set {setting} ({output})")
        approvals = "Approvals show on the mascot; if the Mac does not answer, Hermes asks in its own prompt."
    else:
        approvals = (f"Approvals keep going to '{current}', which was chosen before. To show them on the "
                     "mascot instead: hermes config set security.approval.transport masko-agent")

    print("Hermes is set up: its state and questions show on the mascot. " + approvals)
    # Hermes's own approval mode decides which commands ask at all; it is the
    # person's choice, so it is explained, never changed.
    ok, mode = _run(hermes, "config", "get", "approvals.mode")
    mode = mode.strip() if ok else ""
    if mode in ("", "smart"):
        print("Hermes approves low-risk commands itself (approvals.mode: smart); risky ones show on the "
              "mascot. To send every approval to the mascot: hermes config set approvals.mode manual")
    elif mode == "off":
        print("Hermes approvals are off (approvals.mode: off), so none show on the mascot. "
              "To turn them on: hermes config set approvals.mode manual")
    # Hermes keeps the plugin loaded in its gateway process; `restart` can
    # hang when the gateway was started on demand, `stop` does not, and the
    # next `hermes chat` starts a fresh one.
    print("If Hermes is running, stop its gateway so it loads the plugin: hermes gateway stop")
    return True


def _manual(reason: str) -> bool:
    print(f"{reason}. Set Hermes up by hand:\n{MANUAL_STEPS}")
    return False


def _hermes_command() -> str | None:
    found = shutil.which("hermes")
    if found:
        return found
    for candidate in (Path.home() / ".hermes" / "bin" / "hermes", Path.home() / ".local" / "bin" / "hermes"):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    return None


def _run(*command: str) -> tuple[bool, str]:
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=60,
                              stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired) as error:
        return False, str(error)
    output = (done.stdout or "") + (done.stderr or "")
    return done.returncode == 0, output.strip()[-400:]


if __name__ == "__main__":
    sys.exit(main())
