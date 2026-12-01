import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "Sources/CodeIsland/Resources/burrow-notifications/__init__.py"
spec = importlib.util.spec_from_file_location("burrow_hermes", SOURCE)
pet = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pet)


class HermesNotificationTests(unittest.TestCase):
    def test_local_turns_report_one_start_and_the_correct_outcome(self):
        with patch.object(pet.subprocess, "run") as bridge:
            pet.started(session_id="abc", platform="desktop", user_message="hello")
            pet.ended(session_id="abc", platform="desktop", completed=True)
            pet.ended(session_id="abc", platform="desktop", failed=True, completed=False)
            pet.ended(session_id="abc", platform="desktop", interrupted=True)
        events = [json.loads(call.kwargs["input"]) for call in bridge.call_args_list]
        self.assertEqual([e["hook_event_name"] for e in events],
                         ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt"])
        self.assertTrue(all(e["session_id"] == "hermes:abc" and e["_untracked_process"] for e in events))
        self.assertEqual(events[0]["prompt"], "hello")

    def test_remote_jobs_and_empty_session_ids_stay_quiet(self):
        with patch.object(pet.subprocess, "run") as bridge:
            for platform in ("cron", "subagent", "telegram"):
                pet.started(session_id="child", platform=platform)
                pet.ended(session_id="child", platform=platform)
            pet.ended(session_id="", platform="cli")
        bridge.assert_not_called()
