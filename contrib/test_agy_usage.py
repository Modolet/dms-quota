"""End-to-end tests with a fake agy and an isolated DMS installation."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest


CONTRIB = Path(__file__).resolve().parent


class UsageTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        config = home / "config"
        self.cache = home / "cache" / "dms-quota"
        self.cache.mkdir(mode=0o700, parents=True)
        self.snapshot = self.cache / "antigravity.json"
        self.plugin = config / "DankMaterialShell/plugins/QuotaMonitor/quota.py"
        self.plugin.parent.mkdir(parents=True)
        shutil.copyfile(CONTRIB.parent / "quota.py", self.plugin)
        self.helper = home / ".local/libexec/dms-quota/agy-usage.py"
        self.helper.parent.mkdir(parents=True)
        shutil.copyfile(CONTRIB / "agy-usage.py", self.helper)
        self.cli = home / "bin" / "agy"
        self.cli.parent.mkdir()
        self.events = home / "calls"
        self.env = {
            "HOME": str(home), "XDG_CONFIG_HOME": str(config),
            "XDG_CACHE_HOME": str(self.cache.parent), "PATH": str(self.cli.parent),
        }
        self.reset = int(time.time()) + 3600

    def reply(self):
        reset = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(self.reset))
        return {
            "conversation_id": "", "status": "SUCCESS", "num_turns": 0,
            "usage": {"total_tokens": 0},
            "command": {"name": "usage", "data": {"groups": [{"buckets": [
                {"id": "gemini-weekly", "name": "Weekly", "remaining_fraction": 0.75,
                 "reset_time": reset},
                {"id": "3p-5h", "name": "Five hours", "remaining_fraction": 0.0,
                 "reset_time": "1970-01-01T00:00:00Z"},
                {"id": "disabled", "name": "Disabled", "disabled": True, "remaining_fraction": 0.5},
                {"id": "only-amount", "name": "Amount", "remaining_amount": 10},
            ]}]}},
        }

    def fake_cli(self, reply, *, version="1.5.13", status=0, statusline=None):
        self.cli.write_text(
            f"#!{sys.executable}\n"
            "import subprocess, sys\nfrom pathlib import Path\n"
            f"with Path({str(self.events)!r}).open('a') as events:\n"
            "    print(sys.argv[1], file=events)\n"
            "if sys.argv[1:] == ['--version']:\n"
            f"    print({version!r})\n"
            "    sys.exit(0)\n"
            "assert sys.argv[1:] == ['--disable-slash-commands=false', '--output-format', 'json', '-p', '/usage']\n"
            "assert sys.stdin.read() == ''\n"
            f"statusline = {statusline!r}\n"
            "if statusline is not None:\n"
            f"    subprocess.run([sys.executable, {str(self.plugin)!r}, 'antigravity-statusline'],\n"
            "                   input=statusline, text=True, stdout=subprocess.DEVNULL, check=True, timeout=5)\n"
            f"print({json.dumps(reply)!r})\n"
            f"sys.exit({status})\n"
        )
        self.cli.chmod(0o700)

    def invoke(self, script):
        return subprocess.run(
            [sys.executable, "-B", script], env=self.env, capture_output=True, timeout=10,
        )

    def panel(self):
        result = self.invoke(self.plugin)
        result.check_returncode()
        return json.loads(result.stdout)["services"][0]

    def test_refresh_populates_panel_and_skips_fresh_cache(self):
        self.fake_cli(self.reply())
        for _ in range(2):
            result = self.invoke(self.helper)
            result.check_returncode()
            self.assertEqual(result.stdout, b"")
        self.assertEqual(self.events.read_text().splitlines(), ["--version", "--disable-slash-commands=false"])
        panel = self.panel()
        self.assertEqual(panel["status"], "ok")
        self.assertEqual(panel["windows"], [
            {"label": "3p-5h", "minutes": 300, "usedPercent": 100.0, "resetsAt": None},
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 25.0, "resetsAt": self.reset},
        ])
        self.assertEqual({p.name for p in self.cache.iterdir()}, {"antigravity.lock", "antigravity.json"})
        self.assertEqual(self.snapshot.stat().st_mode & 0o777, 0o600)

    def test_statusline_update_during_query_wins(self):
        self.fake_cli(self.reply(), statusline=json.dumps({
            "quota": {"gemini-weekly": {"remaining_fraction": 0.5}},
        }))
        self.invoke(self.helper).check_returncode()
        self.assertEqual(self.panel()["windows"], [
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 50.0, "resetsAt": None},
        ])

    def test_failed_query_preserves_stale_cache(self):
        self.snapshot.write_text(json.dumps({
            "updatedAt": 1, "windows": [
                {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 20, "resetsAt": self.reset},
            ],
        }))
        self.snapshot.chmod(0o600)
        original = self.snapshot.read_bytes()
        reply = self.reply()
        for invalid, status in (
            (dict(reply, num_turns=1), 0),
            (dict(reply, usage={"total_tokens": 5}), 0),
            (dict(reply, command={"name": "model", "data": reply["command"]["data"]}), 0),
            (dict(reply, command={"name": "usage", "data": {"groups": []}}), 0),
            (reply, 2),
        ):
            with self.subTest(reply=invalid, status=status):
                self.fake_cli(invalid, status=status)
                self.assertNotEqual(self.invoke(self.helper).returncode, 0)
                self.assertEqual(self.snapshot.read_bytes(), original)
        self.assertEqual(len(self.events.read_text().splitlines()), 10)

    def test_version_mismatch_stops_before_usage(self):
        self.fake_cli(self.reply(), version="1.5.14")
        self.assertNotEqual(self.invoke(self.helper).returncode, 0)
        self.assertEqual(self.events.read_text().splitlines(), ["--version"])
        self.assertFalse(self.snapshot.exists())


if __name__ == "__main__":
    unittest.main()
