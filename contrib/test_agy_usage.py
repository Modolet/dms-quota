"""End-to-end tests with a fake agy and an isolated DMS installation."""

import fcntl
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
        self.retry = self.cache / "antigravity-retry.json"
        self.proc = home / "proc"
        self.proc.mkdir()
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
        self.now = int(time.time())
        self.reset = self.now + 86400

    def process(self, executable, argv, *, tty=False, stdin="/dev/tty", state="S"):
        pid = self.proc / str(len(list(self.proc.iterdir())) + 100)
        pid.mkdir()
        (pid / "exe").symlink_to(executable)
        (pid / "cmdline").write_bytes(b"\0".join(arg.encode() for arg in argv) + b"\0")
        terminal = Path("/dev/tty").stat().st_rdev if tty else 0
        (pid / "stat").write_text(f"{pid.name} (name with ) space) {state} 1 1 1 {terminal}\n")
        (pid / "fd").mkdir()
        (pid / "fd/0").symlink_to(stdin)

    def launch_cli(self):
        self.process("/opt/antigravity-cli/bin/agy", ["agy", "-i", "hello"], tty=True)

    def write_snapshot(self, updated, windows):
        self.snapshot.write_text(json.dumps({"updatedAt": updated, "windows": windows}))
        self.snapshot.chmod(0o600)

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

    def invoke_helper(self, now=None):
        return subprocess.run(
            [sys.executable, "-B", "-c",
             "from pathlib import Path; from runpy import run_path; import sys, time\n"
             "time.time = lambda: int(sys.argv[3])\n"
             "run_path(sys.argv[1])['main'](Path(sys.argv[2]))",
             self.helper, self.proc, str(self.now if now is None else now)],
            env=self.env, capture_output=True, timeout=10,
        )

    def panel(self):
        result = self.invoke(self.plugin)
        result.check_returncode()
        return json.loads(result.stdout)["services"][0]

    def test_refresh_populates_panel_and_skips_fresh_cache(self):
        self.launch_cli()
        self.fake_cli(self.reply())
        for _ in range(2):
            result = self.invoke_helper()
            result.check_returncode()
            self.assertEqual(result.stdout, b"")
        self.assertEqual(self.events.read_text().splitlines(), ["--version", "--disable-slash-commands=false"])
        panel = self.panel()
        self.assertEqual(panel["status"], "ok")
        self.assertEqual(panel["windows"], [
            {"label": "3p-5h", "minutes": 300, "usedPercent": 100.0, "resetsAt": None},
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 25.0, "resetsAt": self.reset},
        ])
        self.assertEqual({p.name for p in self.cache.iterdir()}, {
            "antigravity.lock", "antigravity-refresh.lock", "antigravity.json",
        })
        self.assertEqual(self.snapshot.stat().st_mode & 0o777, 0o600)

    def test_only_interactive_cli_or_gui_main_can_trigger_refresh(self):
        self.fake_cli(self.reply())
        self.process("/usr/bin/python3", ["python3", "agy-usage.py", "antigravity", "agy"], tty=True)
        self.process("/usr/bin/agy-helper", ["agy"], tty=True)
        self.process("/opt/antigravity-cli/bin/agy", ["agy"], tty=True, state="T")
        self.process("/opt/antigravity-cli/bin/agy", ["agy", "--version"], tty=True)
        self.process("/opt/antigravity-cli/bin/agy", ["agy"])
        self.process("/opt/antigravity-cli/bin/agy", ["agy"], tty=True, stdin="/dev/null")
        for args in (["-p", "/usage"], ["-p=/usage"], ["--print", "/usage"], ["--print=/usage"]):
            self.process("/opt/antigravity-cli/bin/agy", ["agy", *args], tty=True)
        self.process("/opt/antigravity/antigravity", ["antigravity", "--type=renderer"])
        self.invoke_helper().check_returncode()
        self.assertFalse(self.events.exists())
        self.assertFalse(self.snapshot.exists())
        self.assertFalse(self.retry.exists())

        self.write_snapshot(self.now - 900, [{"label": "3p-5h", "usedPercent": 25}])
        original = self.snapshot.read_bytes()
        self.invoke_helper().check_returncode()
        self.assertFalse(self.events.exists())
        self.assertEqual(self.snapshot.read_bytes(), original)

        self.process("/opt/antigravity/antigravity", ["antigravity", "--ozone-platform-hint=auto"])
        self.invoke_helper().check_returncode()
        self.assertEqual(self.events.read_text().splitlines(), ["--version", "--disable-slash-commands=false"])
        self.assertEqual(json.loads(self.snapshot.read_bytes())["updatedAt"], self.now)

    def test_reset_boundary_refreshes_even_when_other_buckets_are_fresh(self):
        self.launch_cli()
        self.write_snapshot(self.now - 1, [
            {"label": "gemini-5h", "usedPercent": 20, "resetsAt": self.now + 1},
            {"label": "gemini-weekly", "usedPercent": 12, "resetsAt": self.reset},
        ])
        reply = self.reply()
        group = reply["command"]["data"]["groups"][0]
        group["buckets"] = group["buckets"][:1]
        self.fake_cli(reply)
        self.invoke_helper().check_returncode()
        self.assertFalse(self.events.exists())

        self.invoke_helper(self.now + 1).check_returncode()
        report = json.loads(self.snapshot.read_bytes())
        self.assertEqual(report["updatedAt"], self.now + 1)
        self.assertEqual([window["label"] for window in report["windows"]], ["gemini-weekly"])

        self.invoke_helper(self.now + 900).check_returncode()
        self.assertEqual(len(self.events.read_text().splitlines()), 2)
        self.invoke_helper(self.now + 901).check_returncode()
        self.assertEqual(len(self.events.read_text().splitlines()), 4)

    def test_concurrent_refresh_is_skipped(self):
        self.launch_cli()
        self.fake_cli(self.reply())
        path = self.cache / "antigravity-refresh.lock"
        path.touch(mode=0o600)
        with path.open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.invoke_helper().check_returncode()
        self.assertFalse(self.events.exists())

    def test_statusline_update_during_query_wins(self):
        self.launch_cli()
        self.fake_cli(self.reply(), statusline=json.dumps({
            "quota": {"gemini-weekly": {"remaining_fraction": 0.5}},
        }))
        self.invoke_helper().check_returncode()
        self.assertEqual(self.panel()["windows"], [
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 50.0, "resetsAt": None},
        ])

    def test_failed_query_preserves_stale_cache(self):
        self.launch_cli()
        self.write_snapshot(1, [
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 20, "resetsAt": self.reset},
        ])
        original = self.snapshot.read_bytes()
        reply = self.reply()
        now = self.now
        for attempt, (invalid, status, base_delay) in enumerate((
            (dict(reply, num_turns=1), 0, 300),
            (dict(reply, usage={"total_tokens": 5}), 0, 600),
            (dict(reply, command={"name": "model", "data": reply["command"]["data"]}), 0, 1200),
            (dict(reply, command={"name": "usage", "data": {"groups": []}}), 0, 1710),
            (reply, 2, 1710),
        ), start=1):
            with self.subTest(reply=invalid, status=status):
                self.fake_cli(invalid, status=status)
                self.assertNotEqual(self.invoke_helper(now).returncode, 0)
                retry = json.loads(self.retry.read_bytes())
                self.assertEqual(retry["failures"], min(attempt, 4))
                self.assertLessEqual(base_delay, retry["retryAt"] - now)
                self.assertLessEqual(retry["retryAt"] - now, base_delay + 90)
                now = retry["retryAt"]
                self.invoke_helper(now - 1).check_returncode()
                self.assertEqual(len(self.events.read_text().splitlines()), 2 * attempt)
                self.assertEqual(self.snapshot.read_bytes(), original)

        self.fake_cli(reply)
        self.invoke_helper(now).check_returncode()
        self.assertFalse(self.retry.exists())
        self.assertEqual(json.loads(self.snapshot.read_bytes())["updatedAt"], now)
        self.invoke_helper(now + 899).check_returncode()
        self.assertEqual(len(self.events.read_text().splitlines()), 12)

    def test_version_mismatch_stops_before_usage(self):
        self.launch_cli()
        self.fake_cli(self.reply(), version="1.5.14")
        self.assertNotEqual(self.invoke_helper().returncode, 0)
        self.assertEqual(self.events.read_text().splitlines(), ["--version"])
        self.assertFalse(self.snapshot.exists())


if __name__ == "__main__":
    unittest.main()
