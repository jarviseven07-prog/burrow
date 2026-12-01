"""Show locally driven Hermes turns in Burrow. No model or network calls."""
import json
import os
from pathlib import Path
import subprocess
import time

BRIDGE = Path.home() / ".codeisland" / "codeisland-bridge"
LOCAL_PLATFORMS = {"cli", "tui", "desktop", "acp", ""}


def notify(event, session_id, platform, **fields):
    if not session_id or (platform or "").lower() not in LOCAL_PLATFORMS:
        return
    payload = {
        "hook_event_name": event,
        "session_id": f"hermes:{session_id}",
        # Hermes Desktop shares its long-lived backend across chats.
        "_untracked_process": True,
        **fields,
    }
    if platform in ("cli", "tui", "acp"):
        payload["cwd"] = os.getcwd()
    if platform == "desktop":
        payload["_term_bundle"] = "com.nousresearch.hermes-bundled"
    try:
        subprocess.run(
            [str(BRIDGE), "--source", "hermes"],
            input=json.dumps(payload).encode(), timeout=1,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        pass  # Burrow can be quit or uninstalled during a turn.


def started(session_id=None, platform=None, user_message=None, **kwargs):
    prompt = user_message[:240] if isinstance(user_message, str) else ""
    notify("UserPromptSubmit", session_id, platform, prompt=prompt)


def ended(session_id=None, platform=None, interrupted=False, failed=False, completed=True, **kwargs):
    if interrupted or (not failed and not completed):
        event = "Interrupt"
    else:
        event = "StopFailure" if failed else "Stop"
    notify(event, session_id, platform, _burrow_finished_at=int(time.time() * 1000))


def register(ctx):
    ctx.register_hook("pre_llm_call", started)
    ctx.register_hook("on_session_end", ended)
