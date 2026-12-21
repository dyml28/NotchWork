"""Optional Codex hook. Never log the input or return a decision."""
import fcntl
import json
import os
from pathlib import Path
import sys
import tempfile
import time

STATE = Path.home() / "Library/Caches/NotchWork/codex-running.json"
TTL = 30 * 60


def update(event, path=STATE):
    name = event.get("hook_event_name")
    session = event.get("session_id")
    turn = event.get("turn_id")
    if name not in ("UserPromptSubmit", "Stop", "Interrupt", "SessionEnd", "PreModelRequest"):
        return
    if event.get("agent_id") or not isinstance(session, str) or not session:
        return
    session_end = name == "SessionEnd" and turn is None
    if not session_end and (not isinstance(turn, str) or not turn):
        return

    # Each hook runs in a different process. Lock a stable file across atomic renames.
    at = time.time()
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with path.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            rows = json.loads(path.read_bytes())
        except (FileNotFoundError, ValueError):
            rows = {}
        active = {s: r for s, r in rows.items() if r["expires"] > at}
        current = active.get(session)
        if current and current["updated"] > at:
            return
        matches = current and current["turn"] == turn
        if name == "UserPromptSubmit" or (name == "PreModelRequest" and matches):
            active[session] = {"turn": turn, "updated": at, "expires": at + TTL}
        elif name != "PreModelRequest" and (matches or session_end):
            # Only SessionEnd may be session-scoped (no turn_id).
            active.pop(session, None)
        if active == rows:
            return
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
            tmp.write(json.dumps(active).encode())
        os.replace(tmp.name, path)


if __name__ == "__main__":
    try:
        update(json.load(sys.stdin))
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        pass  # A badge failure must never interfere with Codex.
