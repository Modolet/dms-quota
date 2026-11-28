import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import quota


class QuotaTest(unittest.TestCase):
    def test_codex_ignores_model_buckets_and_accepts_legacy_snapshot(self):
        primary = {"windowDurationMins": 300, "usedPercent": 12, "resetsAt": None}
        other = {"limitId": "codex_other", "primary": primary}
        base = {"limitId": "codex", "primary": primary}
        self.assertEqual(quota.codex_windows({"rateLimits": other}), [])
        self.assertEqual(quota.codex_windows({"rateLimits": base}), [quota.window(300, 12, None)])
        self.assertEqual(quota.codex_windows({
            "rateLimits": other,
            "rateLimitsByLimitId": {"codex_other": other, "codex": base},
        }), [quota.window(300, 12, None)])

    def test_codex_caches_results_and_backs_off_errors(self):
        with tempfile.TemporaryDirectory() as directory:
            now = int(time.time())
            error = quota.service("codex", "unavailable", "Timeout")
            with patch.object(quota, "fetch_codex", return_value=error) as fetch:
                fetch_path = Path(directory)
                self.assertEqual(quota.cached_codex(fetch_path, "/codex", now), error)
                self.assertEqual(quota.cached_codex(fetch_path, "/codex", now + 90), error)
                fetch.assert_called_once()
                quota.cached_codex(fetch_path, "/codex", now + 181)
                self.assertEqual(fetch.call_count, 2)

    def test_claude_replaces_snapshot_and_stores_only_quota(self):
        with tempfile.TemporaryDirectory() as directory:
            env = {"XDG_CACHE_HOME": directory}
            path = Path(directory) / "dms-quota/claude.json"
            now = int(time.time())

            def statusline(limits):
                result = subprocess.run(
                    [sys.executable, str(Path(quota.__file__)), "claude-statusline"],
                    input=json.dumps({"session_id": "discard", "rate_limits": limits}),
                    text=True, capture_output=True, env=env, check=True,
                )
                return result.stdout.strip()

            limits = {"five_hour": {"used_percentage": 25, "resets_at": now + 7200}}
            self.assertEqual(statusline(limits), "Claude remaining: 5h 75%")
            snapshot = json.loads(path.read_text())
            self.assertEqual(set(snapshot), {"windows", "updatedAt"})
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            snapshot["updatedAt"] -= quota.STATUSLINE_TTL
            quota.write_cache(path, snapshot)
            self.assertEqual(statusline(limits), "Claude remaining: 5h 75% (stale)")
            self.assertEqual(quota.cached_statusline("claude", path, now + 1)["status"], "stale")
            self.assertEqual(quota.cached_statusline("claude", path, now + 7200)["status"], "unavailable")
            self.assertEqual(statusline({}), "Claude quota unavailable")
            self.assertEqual(quota.cached_statusline("claude", path, now + 1)["windows"], [])

    def test_antigravity_statusline_publishes_only_percentage_buckets(self):
        with tempfile.TemporaryDirectory() as directory:
            env = {"XDG_CACHE_HOME": directory, "PATH": ""}
            command = [sys.executable, str(Path(quota.__file__))]
            payload = {
                "email": "discard",
                "quota": {
                    "gemini-weekly": {
                        "remaining_fraction": 0.75,
                        "reset_time": "2099-01-01T00:00:00Z",
                    },
                    "another-bucket": {"remaining_fraction": 0, "reset_in_seconds": 300},
                    "credits": {"remaining_amount": 50},
                    "disabled": {"remaining_fraction": 0.9, "disabled": True},
                },
            }
            result = subprocess.run(
                [*command, "antigravity-statusline"], input=json.dumps(payload),
                text=True, capture_output=True, env=env, check=True,
            )
            self.assertEqual(
                result.stdout.strip(), "Antigravity remaining: another-bucket 0% · gemini-weekly 75%",
            )
            path = Path(directory) / "dms-quota/antigravity.json"
            snapshot = json.loads(path.read_text())
            self.assertEqual(set(snapshot), {"windows", "updatedAt"})
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(snapshot["windows"], [
                {"label": "another-bucket", "minutes": None, "usedPercent": 100, "resetsAt": None},
                {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 25, "resetsAt": 4070908800},
            ])
            result = subprocess.run(command, text=True, capture_output=True, env=env, check=True)
            self.assertEqual(json.loads(result.stdout)["services"], [
                quota.service("antigravity", "ok", "Subscription usage",
                              snapshot["updatedAt"], snapshot["windows"]),
            ])

            snapshot["updatedAt"] -= 22 * 60
            quota.write_cache(path, snapshot)
            subprocess.run(command, capture_output=True, env=env, check=True)
            self.assertEqual(json.loads(path.read_text()), snapshot)
            subprocess.run([*command, "antigravity-statusline"], input=json.dumps(payload),
                           text=True, capture_output=True, env=env, check=True)
            refreshed = json.loads(path.read_text())
            self.assertGreater(refreshed["updatedAt"], snapshot["updatedAt"])
            self.assertEqual(refreshed["windows"], snapshot["windows"])
            idle = quota.cached_statusline("antigravity", path, refreshed["updatedAt"] + 7200)
            self.assertEqual(idle["status"], "stale")
            self.assertEqual([w["label"] for w in idle["windows"]], ["gemini-weekly"])
            self.assertEqual(quota.cached_statusline("antigravity", path, 4070908800)["windows"], [])

    def test_antigravity_waits_for_statusline_when_agy_is_installed(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(
            quota.shutil, "which", return_value="/bin/agy",
        ) as which:
            path = Path(directory) / "antigravity.json"
            result = quota.cached_statusline("antigravity", path, int(time.time()))
            self.assertEqual(result["status"], "unavailable")
            which.assert_called_once_with("agy")


if __name__ == "__main__":
    unittest.main()
