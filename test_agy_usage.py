"""End-to-end tests with a fake agy and an isolated plugin installation."""

import fcntl
import hashlib
import json
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parent


class UsageTests(unittest.TestCase):
    def setUp(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.cache = home / "cache" / "dms-quota"
        self.cache.mkdir(mode=0o700, parents=True)
        self.snapshot = self.cache / "antigravity.json"
        self.retry = self.cache / "antigravity-retry.json"
        self.proc = home / "proc"
        self.proc.mkdir()
        self.plugin = home / "QuotaMonitor"
        self.plugin.mkdir()
        for name in ("quota.py", "agy_usage.py"):
            shutil.copyfile(ROOT / name, self.plugin / name)
        self.cli = home / "bin" / "agy"
        self.cli.parent.mkdir()
        self.events = home / "calls"
        self.env = {
            "HOME": str(home),
            "XDG_CACHE_HOME": str(self.cache.parent), "PATH": str(self.cli.parent),
            "DISPLAY": ":1", "WAYLAND_DISPLAY": "wayland-1", "DBUS_SESSION_BUS_ADDRESS": "test",
            "GEMINI_API_KEY": "test", "GOOGLE_API_KEY": "test",
            "GEMINI_HOME": str(home / "leaked-gemini"), "AGY_HOME": str(home / "leaked-agy"),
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

    def fake_cli(self, reply, *, version="1.5.13", status=0, statusline=None, interrupt=False, replies_by_home=None):
        self.cli.write_text(
            f"#!{sys.executable}\n"
            "import json, os, signal, subprocess, sys\nfrom pathlib import Path\n"
            "assert not any(key in os.environ for key in ('DISPLAY', 'WAYLAND_DISPLAY',\n"
            "    'DBUS_SESSION_BUS_ADDRESS', 'GEMINI_API_KEY', 'GOOGLE_API_KEY', 'GEMINI_HOME', 'AGY_HOME'))\n"
            "assert Path(os.environ['BROWSER']).name == 'false'\n"
            "assert os.environ.get('AGY_CLI_DISABLE_AUTO_UPDATE') == 'true'\n"
            f"with Path({str(self.events)!r}).open('a') as events:\n"
            "    print(sys.argv[1], file=events)\n"
            "if sys.argv[1:] == ['--version']:\n"
            f"    print({version!r})\n"
            "    sys.exit(0)\n"
            "if sys.argv[1:4] == ['--log-file', '/dev/null', 'usage']:\n"
            "    assert sys.argv[1:] == ['--log-file', '/dev/null', 'usage', '--json']\n"
            "else:\n"
            "    assert sys.argv[1:] == ['--disable-slash-commands=false', '--log-file', '/dev/null', '--output-format', 'json', '-p', '/usage']\n"
            "assert sys.stdin.read() == ''\n"
            f"if {interrupt!r}:\n"
            "    os.kill(os.getppid(), signal.SIGTERM)\n"
            "    sys.exit(0)\n"
            f"statusline = {statusline!r}\n"
            "if statusline is not None:\n"
            f"    hook = 'import time, quota; time.time = lambda: {self.now}; quota.main()'\n"
            f"    subprocess.run([sys.executable, '-c', hook, 'antigravity-statusline'], cwd={str(self.plugin)!r},\n"
            "                   input=statusline, text=True, stdout=subprocess.DEVNULL, check=True, timeout=5)\n"
            f"by_home = {replies_by_home!r}\n"
            "if by_home is not None:\n"
            "    selected = by_home[os.environ['HOME']]\n"
            "    if isinstance(selected, int):\n"
            "        sys.exit(selected)\n"
            "    assert 'XDG_CONFIG_HOME' not in os.environ and 'XDG_CACHE_HOME' not in os.environ\n"
            "    assert os.environ.get('AGY_ACP_FORCE_FILE_STORAGE') == '1'\n"
            "    assert os.environ.get('SSH_CONNECTION')\n"
            "    assert os.environ.get('USERPROFILE') == os.environ['HOME']\n"
            "    print(json.dumps(selected))\n"
            "    sys.exit(0)\n"
            f"print({json.dumps(reply)!r})\n"
            f"sys.exit({status})\n"
        )
        self.cli.chmod(0o700)

    def invoke(self, *args, now=None, payload=None):
        return subprocess.run(
            [sys.executable, "-B", "-c",
             "from pathlib import Path\nimport sys, time, quota\n"
             "proc = Path(sys.argv.pop(1))\nnow = int(sys.argv.pop(1))\n"
             "time.time = lambda: now\nquota.main(proc=proc)",
             self.proc, str(self.now if now is None else now), *args],
            cwd=self.plugin, env=self.env, input=payload, capture_output=True, timeout=10,
        )

    def services(self, result):
        result.check_returncode()
        self.assertEqual(len(result.stdout.splitlines()), 1)
        self.assertEqual(result.stderr, b"")
        return json.loads(result.stdout)["services"]

    def refresh(self, now=None):
        return self.services(self.invoke("--refresh-antigravity", now=now))

    def test_refresh_populates_panel_and_skips_fresh_cache(self):
        self.launch_cli()
        self.fake_cli(self.reply())
        panel, = self.refresh()
        self.assertEqual(self.refresh(), [panel])
        self.assertEqual(self.events.read_text().splitlines(), ["--version", "--disable-slash-commands=false"])
        self.assertEqual(panel["status"], "ok")
        self.assertEqual(panel["windows"], [
            {"label": "3p-5h", "minutes": 300, "usedPercent": 100.0, "resetsAt": None},
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 25.0, "resetsAt": self.reset},
        ])
        self.assertEqual({p.name for p in self.cache.iterdir()}, {
            "antigravity.lock", "antigravity-refresh.lock", "antigravity.json",
        })
        self.assertEqual(self.snapshot.stat().st_mode & 0o777, 0o600)

    def test_plain_read_and_statusline_do_not_launch_refresh(self):
        self.launch_cli()
        self.fake_cli(self.reply())
        panel, = self.services(self.invoke())
        self.assertEqual(panel["status"], "unavailable")
        result = self.invoke("antigravity-statusline", payload=b'{"quota": {}}')
        result.check_returncode()
        self.assertEqual(result.stdout, b"Antigravity quota unavailable\n")
        self.assertFalse(self.events.exists())

    def test_accounts_have_independent_windows_as_instances_change(self):
        home = Path(self.env["HOME"])
        config = home / "config"
        self.env["XDG_CONFIG_HOME"] = str(config)
        hub = config / "Antigravity" / "app_storage.json"
        hub.parent.mkdir(parents=True)
        hub.write_text(json.dumps({"agy.onboarding.lastLoginUsername": "One@example.com"}))
        self.env["T3CODE_HOME"] = str(home / "custom-t3")
        userdata = home / "custom-t3" / "userdata"
        instances = {}
        def add_instance(key, email, *, enabled=True):
            instances[key] = {"driver": "antigravity", "enabled": enabled}
            profile = hashlib.sha256(key.encode()).hexdigest()
            path = userdata / "providers" / "antigravity" / profile / "antigravity-acp"
            path.mkdir(parents=True)
            identity = path / "antigravity-oauth-token"
            identity.write_text(json.dumps({"id_token_email": email, "token": "secret"}))
            identity.chmod(0o600)

        add_instance("first", "one@example.com")
        add_instance("second", "two@example.com")
        add_instance("third", "three@example.com")
        add_instance("disabled", "old@example.com", enabled=False)
        settings = userdata / "settings.json"
        settings.write_text(json.dumps({"providerInstances": instances}))
        self.write_snapshot(self.now, [{"label": "gemini-weekly", "usedPercent": 99}])
        panels = self.services(self.invoke())
        self.assertEqual([panel["name"] for panel in panels], [
            "One@example.com", "two@example.com", "three@example.com",
        ])
        for panel in panels:
            self.assertEqual(panel["id"], "antigravity-" + hashlib.sha256(
                panel["name"].casefold().encode(),
            ).hexdigest())
            self.assertEqual(panel["status"], "inactive")
            self.assertEqual(panel["windows"], [])

        def report(email, quota, *, now=None):
            return self.invoke("antigravity-statusline", now=now, payload=json.dumps({
                "email": email, "quota": quota,
            }).encode())

        self.launch_cli()
        self.fake_cli(self.reply())
        report("ONE@example.com", {"gemini-weekly": {"remaining_fraction": 0.75}}).check_returncode()
        report("two@example.com", {"gemini-weekly": {"remaining_fraction": 0.5}}).check_returncode()
        failed = report("three@example.com", {"gemini-weekly": {"remaining_fraction": 2}})
        self.assertEqual(failed.stdout, b"Antigravity quota unavailable\n")
        first, second, third = self.refresh()
        self.assertEqual(first["windows"][0]["usedPercent"], 25)
        self.assertEqual(second["windows"][0]["usedPercent"], 50)
        self.assertEqual((third["status"], third["windows"]), ("unavailable", []))
        self.assertFalse(self.events.exists())
        self.assertEqual(json.loads(self.snapshot.read_bytes())["windows"][0]["usedPercent"], 99)
        for panel in (first, second):
            path = self.cache / f'{panel["id"]}.json'
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(set(json.loads(path.read_bytes())), {"windows", "updatedAt"})

        later = self.now + 120
        report("two@example.com", {}, now=later).check_returncode()
        report("three@example.com", {"3p-5h": {"remaining_fraction": 0.25}}, now=later).check_returncode()
        first, second, third = self.refresh(later)
        self.assertEqual(first["updatedAt"], self.now)
        self.assertEqual(second["updatedAt"], self.now)
        self.assertEqual(third["updatedAt"], later)
        self.assertEqual(third["windows"][0]["usedPercent"], 75)

        del instances["second"]
        add_instance("fourth", "four@example.com")
        settings.write_text(json.dumps({"providerInstances": instances}))
        panels = self.refresh(later)
        self.assertEqual([panel["name"] for panel in panels], [
            "One@example.com", "three@example.com", "four@example.com",
        ])
        self.assertEqual(panels[:2], [first, third])
        self.assertEqual(panels[2]["windows"], [])

    def test_acp_and_ide_entry_points(self):
        self.fake_cli(self.reply())
        self.process("/opt/agy", ["agy", "acp", "--login"])
        self.process("/opt/agy", ["agy", "acp", "--worker"])
        self.process("/opt/antigravity-ide", ["antigravity-ide", "--type=renderer"])
        self.assertEqual(self.refresh()[0]["status"], "inactive")
        self.process("/opt/antigravity-ide", ["antigravity-ide"])
        self.assertEqual(self.refresh()[0]["status"], "ok")
        shutil.rmtree(self.proc)
        self.proc.mkdir()
        self.snapshot.unlink()
        self.process("/opt/agy", ["agy", "acp", "--gemini-dir", "/profiles/test",
                                  "--app-data-dir", "antigravity-acp"])
        self.assertEqual(self.refresh()[0]["status"], "ok")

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
        inactive = {
            "id": "antigravity", "name": "Antigravity", "status": "inactive",
            "message": "", "updatedAt": None, "windows": [],
        }
        self.assertEqual(self.services(self.invoke()), [inactive])
        self.assertEqual(self.refresh(), [inactive])
        self.assertFalse(self.events.exists())
        self.assertFalse(self.snapshot.exists())
        self.assertFalse(self.retry.exists())

        self.write_snapshot(self.now - 900, [{"label": "3p-5h", "usedPercent": 25}])
        original = self.snapshot.read_bytes()
        self.refresh()
        self.assertFalse(self.events.exists())
        self.assertEqual(self.snapshot.read_bytes(), original)

        self.process("/opt/antigravity/antigravity", ["antigravity", "--ozone-platform-hint=auto"])
        panel, = self.refresh()
        self.assertEqual(panel["status"], "ok")
        self.assertEqual(self.events.read_text().splitlines(), ["--version", "--disable-slash-commands=false"])
        self.assertEqual(json.loads(self.snapshot.read_bytes())["updatedAt"], self.now)

    def test_inactive_panel_preserves_snapshot_until_windows_expire(self):
        weekly = {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 25,
                  "resetsAt": self.reset}
        no_reset = {"label": "3p-5h", "minutes": 300, "usedPercent": 50, "resetsAt": None}
        self.write_snapshot(self.now, [
            weekly, no_reset,
            {"label": "gemini-5h", "usedPercent": 20, "resetsAt": self.now},
        ])
        original = self.snapshot.read_bytes()
        for now, windows in ((self.now, [weekly, no_reset]), (self.now + 3600, [weekly]),
                             (self.reset, [])):
            with self.subTest(now=now):
                panel, = self.services(self.invoke(now=now))
                self.assertEqual(panel, {
                    "id": "antigravity", "name": "Antigravity", "status": "inactive",
                    "message": "", "updatedAt": self.now, "windows": windows,
                })
                self.assertEqual(self.refresh(now), [panel])
        self.assertEqual(self.snapshot.read_bytes(), original)

        self.launch_cli()
        for now, status in ((self.now, "ok"), (self.now + 3600, "stale"), (self.reset, "unavailable")):
            with self.subTest(status=status):
                panel, = self.services(self.invoke(now=now))
                self.assertEqual(panel["status"], status)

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
        self.refresh()
        self.assertFalse(self.events.exists())

        self.refresh(self.now + 1)
        report = json.loads(self.snapshot.read_bytes())
        self.assertEqual(report["updatedAt"], self.now + 1)
        self.assertEqual([window["label"] for window in report["windows"]], ["gemini-weekly"])

        self.refresh(self.now + 900)
        self.assertEqual(len(self.events.read_text().splitlines()), 2)
        self.refresh(self.now + 901)
        self.assertEqual(len(self.events.read_text().splitlines()), 4)

    def test_concurrent_refresh_is_skipped(self):
        self.launch_cli()
        self.fake_cli(self.reply())
        path = self.cache / "antigravity-refresh.lock"
        path.touch(mode=0o600)
        with path.open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.refresh()
        self.assertFalse(self.events.exists())

    def test_statusline_update_during_query_wins(self):
        self.launch_cli()
        self.fake_cli(self.reply(), statusline=json.dumps({
            "quota": {"gemini-weekly": {"remaining_fraction": 0.5}},
        }))
        panel, = self.refresh()
        self.assertEqual(panel["windows"], [
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 50.0, "resetsAt": None},
        ])

    def test_failed_query_preserves_stale_cache_and_other_services(self):
        self.launch_cli()
        self.write_snapshot(1, [
            {"label": "gemini-weekly", "minutes": 10080, "usedPercent": 20, "resetsAt": self.reset},
        ])
        original = self.snapshot.read_bytes()
        self.invoke("claude-statusline", payload=b'{"rate_limits": {"five_hour": {"used_percentage": 25}}}'
                    ).check_returncode()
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
                services = {item["id"]: item for item in self.refresh(now)}
                self.assertEqual(services["antigravity"]["status"], "stale")
                if attempt == 1:
                    self.assertEqual(services["claude"]["status"], "ok")
                retry = json.loads(self.retry.read_bytes())
                self.assertEqual(retry["failures"], min(attempt, 4))
                self.assertLessEqual(base_delay, retry["retryAt"] - now)
                self.assertLessEqual(retry["retryAt"] - now, base_delay + 90)
                now = retry["retryAt"]
                self.refresh(now - 1)
                self.assertEqual(len(self.events.read_text().splitlines()), 2 * attempt)
                self.assertEqual(self.snapshot.read_bytes(), original)

        self.fake_cli(reply)
        self.refresh(now)
        self.assertFalse(self.retry.exists())
        self.assertEqual(json.loads(self.snapshot.read_bytes())["updatedAt"], now)
        self.refresh(now + 899)
        self.assertEqual(len(self.events.read_text().splitlines()), 12)

    def test_version_mismatch_stops_before_usage(self):
        self.launch_cli()
        self.fake_cli(self.reply(), version="1.5.14")
        self.refresh()
        self.assertEqual(self.events.read_text().splitlines(), ["--version"])
        self.assertFalse(self.snapshot.exists())

    def test_modern_usage_subcommand_and_window_duration_inference(self):
        self.launch_cli()
        reset = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(self.reset))
        modern_reply = {
            "status": "SUCCESS",
            "command": {"name": "usage", "data": {"groups": [{"name": "New", "buckets": [
                {"id": "custom-short", "window": "5h", "remaining_fraction": 0.75, "reset_time": reset},
                {"id": "custom-week", "window": "weekly", "remaining_fraction": 0.5, "reset_time": reset},
            ]}]}},
        }
        self.fake_cli(modern_reply, version="1.5.26")
        panel, = self.refresh()
        self.assertEqual(self.events.read_text().splitlines(), ["--version", "--log-file"])
        self.assertEqual(panel["status"], "ok")
        self.assertEqual(panel["windows"], [
            {"label": "custom-short", "minutes": 300, "usedPercent": 25.0, "resetsAt": self.reset},
            {"label": "custom-week", "minutes": 10080, "usedPercent": 50.0, "resetsAt": self.reset},
        ])
        # Cached minutes persist across plain reads.
        plain_panel, = self.services(self.invoke())
        self.assertEqual(plain_panel["windows"], panel["windows"])

    def test_t3code_multi_account_usage_homes_refresh_independently(self):
        home = Path(self.env["HOME"])
        config = home / "config"
        self.env["XDG_CONFIG_HOME"] = str(config)
        hub = config / "Antigravity" / "app_storage.json"
        hub.parent.mkdir(parents=True)
        hub.write_text(json.dumps({"agy.onboarding.lastLoginUsername": "hubonly@example.com"}))

        self.env["T3CODE_HOME"] = str(home / "t3")
        userdata = home / "t3" / "userdata"
        instances = {}

        def add_t3(key, email, display_name, *, usage_email=None):
            instances[key] = {"driver": "antigravity", "enabled": True, "displayName": display_name}
            profile = hashlib.sha256(key.encode()).hexdigest()
            profile_dir = userdata / "providers" / "antigravity" / profile
            acp_dir = profile_dir / "antigravity-acp"
            acp_dir.mkdir(parents=True)
            acp_token = acp_dir / "antigravity-oauth-token"
            acp_token.write_text(json.dumps({"id_token_email": email, "token": "secret"}))
            acp_token.chmod(0o600)
            usage_home = profile_dir / "usage-home"
            if usage_email is not None:
                tok_dir = usage_home / ".gemini" / "antigravity-cli"
                tok_dir.mkdir(parents=True)
                tok = tok_dir / "antigravity-oauth-token"
                tok.write_text(json.dumps({"id_token_email": usage_email, "token": "secret"}))
                tok.chmod(0o600)
            return usage_home

        jp_home = add_t3("antigravity", "jp@example.com", "Antigravity_JP", usage_email="jp@example.com")
        us_home = add_t3("antigravity_secondary", "us@example.com", "Antigravity_US", usage_email="us@example.com")
        bad_home = add_t3("antigravity_mismatch", "mismatch@example.com", "Antigravity", usage_email="other@example.com")
        fail_home = add_t3("antigravity_fail", "fail@example.com", "Antigravity_Fail", usage_email="fail@example.com")
        (userdata / "settings.json").write_text(json.dumps({"providerInstances": instances}))

        reset = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(self.reset))

        def usage_reply(weekly_remaining):
            return {
                "conversation_id": "", "status": "SUCCESS", "num_turns": 0,
                "usage": {"total_tokens": 0},
                "command": {"name": "usage", "data": {"groups": [{"buckets": [
                    {"id": "gemini-weekly", "window": "weekly",
                     "remaining_fraction": weekly_remaining, "reset_time": reset},
                ]}]}},
            }

        self.fake_cli(
            self.reply(),
            version="1.5.26",
            replies_by_home={
                str(jp_home): usage_reply(0.75),
                str(us_home): usage_reply(0.25),
                str(bad_home): usage_reply(0.1),
                str(fail_home): 1,
            },
        )

        # Electron renderer/helper processes do not count as active T3 Code.
        self.process("/opt/t3code", ["t3code", "--type=renderer"])
        self.process("/opt/t3code", ["t3code", "--require", "server.mjs"])
        panels = {panel["name"]: panel for panel in self.refresh()}
        self.assertTrue(all(panel["status"] == "inactive" for panel in panels.values()))
        self.assertFalse(self.events.exists())

        # Launching T3 Code desktop activates only T3 accounts (not hub-only) and refreshes them.
        self.process("/opt/t3code", ["t3code"])
        panels = {panel["name"]: panel for panel in self.refresh()}
        self.assertEqual(panels["hubonly@example.com"]["status"], "inactive")
        self.assertEqual(panels["jp@example.com"]["status"], "ok")
        self.assertEqual(panels["jp@example.com"]["sources"], ["T3 Code (Antigravity_JP)"])
        self.assertEqual(panels["jp@example.com"]["t3Instances"], [{
            "providerInstanceId": "antigravity",
            "displayName": "Antigravity_JP",
            "driver": "antigravity",
        }])
        self.assertEqual(panels["jp@example.com"]["windows"][0]["usedPercent"], 25.0)
        self.assertEqual(panels["us@example.com"]["status"], "ok")
        self.assertEqual(panels["us@example.com"]["sources"], ["T3 Code (Antigravity_US)"])
        self.assertEqual(panels["us@example.com"]["t3Instances"], [{
            "providerInstanceId": "antigravity_secondary",
            "displayName": "Antigravity_US",
            "driver": "antigravity",
        }])
        self.assertEqual(panels["us@example.com"]["windows"][0]["usedPercent"], 75.0)
        # Mismatched usage-home email is never queried.
        self.assertEqual(panels["mismatch@example.com"]["status"], "unavailable")
        self.assertEqual(panels["mismatch@example.com"]["sources"], ["T3 Code"])
        # Failing account does not block healthy accounts, and records its own retry backoff.
        self.assertEqual(panels["fail@example.com"]["status"], "unavailable")
        fail_retry = self.cache / f'{panels["fail@example.com"]["id"]}-retry.json'
        self.assertTrue(fail_retry.exists())
        # --version is checked only once across parallel account queries.
        events = self.events.read_text().splitlines()
        self.assertEqual(events.count("--version"), 1)
        self.assertEqual(events.count("--log-file"), 3)

        # Fresh caches and backed-off accounts skip subsequent refreshes without running agy.
        self.refresh()
        self.assertEqual(self.events.read_text().splitlines(), events)

    def test_standalone_cli_account_discovery_and_refresh(self):
        home = Path(self.env["HOME"])
        cli_dir = home / ".gemini" / "antigravity-cli"
        cli_dir.mkdir(parents=True)
        tok = cli_dir / "antigravity-oauth-token"
        tok.write_text(json.dumps({"id_token_email": "cli@example.com", "token": "secret"}))
        tok.chmod(0o600)

        self.fake_cli(self.reply(), version="1.5.26")
        # T3 Code alone does not activate a CLI-only account.
        self.process("/opt/t3code", ["t3code"])
        panel, = self.refresh()
        self.assertEqual(panel["name"], "cli@example.com")
        self.assertEqual(panel["sources"], ["Antigravity CLI"])
        self.assertEqual(panel["status"], "inactive")
        self.assertFalse(self.events.exists())

        # Interactive agy CLI activates and refreshes the CLI account.
        self.launch_cli()
        panel, = self.refresh()
        self.assertEqual(panel["status"], "ok")
        self.assertEqual(panel["windows"][-1]["usedPercent"], 25.0)
        self.assertEqual(self.events.read_text().splitlines(), ["--version", "--log-file"])

    def test_retry_survives_interrupted_widget_process(self):
        self.launch_cli()
        self.fake_cli(self.reply(), interrupt=True)
        result = self.invoke("--refresh-antigravity")
        self.assertEqual(result.returncode, 128 + signal.SIGTERM)
        self.assertFalse(self.snapshot.exists())
        retry_at = json.loads(self.retry.read_bytes())["retryAt"]

        self.fake_cli(self.reply())
        self.refresh(retry_at - 1)
        self.assertEqual(len(self.events.read_text().splitlines()), 2)
        self.refresh(retry_at)
        self.assertTrue(self.snapshot.exists())
        self.assertFalse(self.retry.exists())


if __name__ == "__main__":
    unittest.main()
