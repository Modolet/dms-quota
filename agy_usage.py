"""Refresh the DMS Antigravity cache with the CLI's headless quota command."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


APPROVED_VERSION = b"1.5.13"


class UsageError(Exception):
    pass


def statusline_payload(raw, max_bytes):
    if len(raw) > max_bytes:
        raise ValueError
    reply = json.loads(raw)
    if (
        not isinstance(reply, dict) or reply.get("status") != "SUCCESS" or reply.get("error")
        or reply.get("conversation_id") != "" or type(reply.get("num_turns")) is not int
        or reply["num_turns"] != 0
    ):
        raise ValueError
    usage = reply.get("usage")
    if (
        not isinstance(usage, dict) or type(usage.get("total_tokens")) is not int
        or usage["total_tokens"] != 0
    ):
        raise ValueError
    command = reply.get("command")
    if not isinstance(command, dict) or command.get("name") != "usage":
        raise ValueError
    data = command.get("data")
    if not isinstance(data, dict) or not isinstance(data.get("groups"), list):
        raise ValueError

    buckets = {}
    for group in data["groups"]:
        if not isinstance(group, dict) or not isinstance(group.get("buckets"), list):
            raise ValueError
        for bucket in group["buckets"]:
            if not isinstance(bucket, dict):
                raise ValueError
            label = bucket.get("id")
            if not isinstance(label, str) or not label.strip() or bucket.get("disabled"):
                continue
            item = {
                "remaining_fraction": bucket.get("remaining_fraction"),
                "reset_time": bucket.get("reset_time"),
            }
            if label in buckets and buckets[label] != item:
                raise ValueError
            buckets[label] = item
    return {"quota": buckets}


def run_usage():
    cli = shutil.which("agy")
    if not cli:
        raise UsageError("Antigravity CLI was not found on PATH.")
    cli = Path(cli).resolve(strict=True)
    env = os.environ.copy()
    for name in ("DISPLAY", "WAYLAND_DISPLAY", "DBUS_SESSION_BUS_ADDRESS", "GEMINI_API_KEY", "GOOGLE_API_KEY"):
        env.pop(name, None)
    env["BROWSER"] = shutil.which("false") or "/bin/false"
    with tempfile.TemporaryDirectory(prefix="agy-usage-", dir="/tmp") as work:
        options = {
            "cwd": work, "stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE,
            "stderr": subprocess.DEVNULL, "check": True, "env": env, "umask": 0o077,
        }
        version = subprocess.run([cli, "--version"], timeout=5, **options)
        if version.stdout.strip() != APPROVED_VERSION:
            raise UsageError("Antigravity CLI version 1.5.13 is required.")
        result = subprocess.run(
            [cli, "--disable-slash-commands=false", "--log-file", os.devnull, "--output-format", "json", "-p", "/usage"],
            timeout=30, **options,
        )
        return result.stdout


def antigravity_running(proc):
    uid = os.getuid()
    for process in proc.iterdir():
        if not process.name.isdecimal():
            continue
        try:
            if process.stat().st_uid != uid:
                continue
            executable = Path((process / "exe").readlink()).name
            if executable not in {"agy", "antigravity", "antigravity-ide"}:
                continue
            # The command name in stat can contain spaces or parentheses.
            fields = (process / "stat").read_bytes().rsplit(b")", 1)[-1].split()
            if len(fields) < 5 or fields[0] in {b"T", b"t", b"Z", b"X", b"x"}:
                continue
            argv = (process / "cmdline").read_bytes().rstrip(b"\0").split(b"\0")
            if executable == "agy" and argv[1:2] == [b"acp"]:
                # ACP servers use pipes, including those started by T3 Code.
                if not any(arg.split(b"=", 1)[0] in {
                    b"--help", b"-h", b"--login", b"--worker",
                } for arg in argv[2:]):
                    return True
                continue
            if executable == "agy":
                terminal = int(fields[4])
                stdin = process / "fd/0"
                # A piped prompt can still have a controlling terminal.
                if not terminal or (
                    stdin.stat().st_rdev != terminal and stdin.readlink() != Path("/dev/tty")
                ):
                    continue
        except (OSError, ValueError):
            # Process exit and permission changes can race with the scan.
            continue
        if not argv[0]:
            continue
        if executable in {"antigravity", "antigravity-ide"}:
            if not any(arg == b"--type" or arg.startswith(b"--type=") for arg in argv[1:]):
                return True
        else:
            # agy uses -p/--print for one-shot prompts, even inside a PTY.
            args = argv[1:]
            if b"--" in args:
                args = args[:args.index(b"--")]
            if not any(arg.startswith(b"-p") or arg.split(b"=", 1)[0] in {
                b"--print", b"--help", b"--version", b"-h",
            } for arg in args):
                return True
    return False
