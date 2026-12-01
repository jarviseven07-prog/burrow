"""Forward a foreground visit from the Hermes desktop plugin to Burrow."""
import json
from pathlib import Path
import subprocess
import time

from fastapi import APIRouter
from pydantic import BaseModel, Field

router = APIRouter()


class DesktopVisit(BaseModel):
    session_id: str = Field(min_length=1, max_length=128, pattern=r"^[A-Za-z0-9_-]+$")
    viewed_at: int = Field(gt=0)


@router.post("/viewed")
def viewed(visit: DesktopVisit):
    now = int(time.time() * 1000)
    payload = {
        "hook_event_name": "BurrowConversationViewed",
        "session_id": "hermes:" + visit.session_id,
        "_untracked_process": True,
        "_viewed_at": min(visit.viewed_at, now),
    }
    bridge = Path.home() / ".codeisland" / "codeisland-bridge"
    try:
        subprocess.run([str(bridge), "--source", "hermes"], input=json.dumps(payload).encode(),
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1, check=False)
    except (OSError, subprocess.TimeoutExpired):
        pass
    return {"ok": True}
