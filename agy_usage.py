"""Refresh the DMS Antigravity cache with the CLI's headless quota command."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


USAGE_SUBCOMMAND_MIN_VERSION = (1, 5, 22)
LEGACY_APPROVED_VERSION = (1, 5, 13)
APPROVED_VERSION = b"1.5.13"
VERSION_PATTERN = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)(?:[-+].*)?$")


class UsageError(Exception):
    pass


def parse_version(raw):
    if isinstance(raw, bytes):
        text = raw.decode("utf-8", "ignore").strip()
    elif isinstance(raw, str):
        text = raw.strip()
    else:
        return None
    match = VERSION_PATTERN.match(text)
    if not match:
        return None
    return tuple(int(part) for part in match.groups())


def statusline_payload(raw, max_bytes, *, mode="legacy"):
    if len(raw) > max_bytes:
        raise ValueError
    reply = json.loads(raw)
    if not isinstance(reply, dict) or reply.get("status") != "SUCCESS" or reply.get("error"):
        raise ValueError
    strict_turn = mode != "usage"
    if strict_turn or "conversation_id" in reply:
        if reply.get("conversation_id") != "":
            raise ValueError
    if strict_turn or "num_turns" in reply:
        if type(reply.get("num_turns")) is not int or reply["num_turns"] != 0:
            raise ValueError
    if strict_turn or "usage" in reply:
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
            window_name = bucket.get("window")
            if isinstance(window_name, str) and window_name.strip():
                item["window"] = window_name.strip()
            if label in buckets and buckets[label] != item:
                raise ValueError
            buckets[label] = item
    return {"quota": buckets}


def find_cli():
    cli = shutil.which("agy")
    if not cli:
        candidate = Path.home() / ".gemini" / "bin" / "agy"
        if candidate.is_file() and os.access(candidate, os.X_OK):
            cli = str(candidate)
    if not cli:
        raise UsageError("Antigravity CLI was not found on PATH.")
    return Path(cli).resolve(strict=True)


def _clean_env(home=None):
    env = os.environ.copy()
    for name in (
        "DISPLAY",
        "WAYLAND_DISPLAY",
        "DBUS_SESSION_BUS_ADDRESS",
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
        "GEMINI_HOME",
        "AGY_HOME",
    ):
        env.pop(name, None)
    env["BROWSER"] = shutil.which("false") or "/bin/false"
    env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
    if home is not None:
        env["HOME"] = str(home)
        env["USERPROFILE"] = str(home)
        for name in ("XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"):
            env.pop(name, None)
        # Force agy to read the file-backed token under the private usage-home
        # rather than falling back to the desktop session keyring.
        env["SSH_CONNECTION"] = env.get("SSH_CONNECTION") or "127.0.0.1 0 127.0.0.1 0"
        env["AGY_ACP_FORCE_FILE_STORAGE"] = "1"
    return env


def resolve_cli():
    cli = find_cli()
    env = _clean_env()
    with tempfile.TemporaryDirectory(prefix="agy-usage-", dir="/tmp") as work:
        options = {
            "cwd": work, "stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE,
            "stderr": subprocess.DEVNULL, "check": True, "env": env, "umask": 0o077,
        }
        version_proc = subprocess.run([cli, "--version"], timeout=5, **options)
    version = parse_version(version_proc.stdout)
    if version is not None and version >= USAGE_SUBCOMMAND_MIN_VERSION:
        return cli, "usage"
    if version == LEGACY_APPROVED_VERSION:
        return cli, "legacy"
    raise UsageError("Antigravity CLI version 1.5.22 or newer (or 1.5.13) is required.")


def run_usage(*, home=None, resolved=None):
    cli, mode = resolved if resolved is not None else resolve_cli()
    env = _clean_env(home=home)
    if mode == "usage":
        command = [cli, "--log-file", os.devnull, "usage", "--json"]
    else:
        command = [
            cli, "--disable-slash-commands=false", "--log-file", os.devnull,
            "--output-format", "json", "-p", "/usage",
        ]
    with tempfile.TemporaryDirectory(prefix="agy-usage-", dir="/tmp") as work:
        options = {
            "cwd": work, "stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE,
            "stderr": subprocess.DEVNULL, "check": True, "env": env, "umask": 0o077,
        }
        result = subprocess.run(command, timeout=30, **options)
        return result.stdout


def _iter_active_processes(proc):
    uid = os.getuid()
    for process in proc.iterdir():
        if not process.name.isdecimal():
            continue
        try:
            if process.stat().st_uid != uid:
                continue
            executable = Path((process / "exe").readlink()).name
            # The command name in stat can contain spaces or parentheses.
            fields = (process / "stat").read_bytes().rsplit(b")", 1)[-1].split()
            if len(fields) < 5 or fields[0] in {b"T", b"t", b"Z", b"X", b"x"}:
                continue
            argv = (process / "cmdline").read_bytes().rstrip(b"\0").split(b"\0")
            if not argv or not argv[0]:
                continue
        except (OSError, ValueError):
            # Process exit and permission changes can race with the scan.
            continue
        yield process, executable, fields, argv


def antigravity_running(proc):
    for process, executable, fields, argv in _iter_active_processes(proc):
        if executable not in {"agy", "antigravity", "antigravity-ide"}:
            continue
        if executable == "agy" and argv[1:2] == [b"acp"]:
            # ACP servers use pipes, including those started by T3 Code.
            if not any(arg.split(b"=", 1)[0] in {
                b"--help", b"-h", b"--login", b"--worker",
            } for arg in argv[2:]):
                return True
            continue
        if executable == "agy":
            try:
                terminal = int(fields[4])
                stdin = process / "fd/0"
                # A piped prompt can still have a controlling terminal.
                if not terminal or (
                    stdin.stat().st_rdev != terminal and stdin.readlink() != Path("/dev/tty")
                ):
                    continue
            except (OSError, ValueError):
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


def t3code_running(proc):
    for _process, executable, _fields, argv in _iter_active_processes(proc):
        if executable == "t3code":
            if not any(
                arg == b"--type" or arg.startswith(b"--type=")
                or arg in {b"--require", b"--input-type=module"}
                for arg in argv[1:]
            ):
                return True
        elif executable == "t3":
            args = argv[1:]
            if not any(arg.split(b"=", 1)[0] in {b"--help", b"-h", b"--version", b"-v"} for arg in args):
                return True
    return False
