"""Refresh the DMS Antigravity cache with the CLI's headless quota command."""

import fcntl
import importlib.util
import json
import os
from pathlib import Path
import random
import shutil
import subprocess
import tempfile
import time


APPROVED_VERSION = b"1.5.13"
RETRY_DELAYS = (300, 600, 1200, 1710)
RETRY_JITTER = 90


class UsageError(Exception):
    pass


def load_quota():
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    for relative in (
        "DankMaterialShell/plugins/QuotaMonitor/quota.py",
        "dms/plugins/quotaMonitor/quota.py",
        "dms/plugins/QuotaMonitor/quota.py",
    ):
        path = config / relative
        if path.is_file():
            break
    else:
        raise SystemExit("Install the DMS Quota Monitor plugin first.")
    spec = importlib.util.spec_from_file_location("dms_quota", path)
    quota = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(quota)
    return quota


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
    with tempfile.TemporaryDirectory(prefix="agy-usage-", dir="/tmp") as work:
        options = {
            "cwd": work, "stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE,
            "stderr": subprocess.DEVNULL, "check": True,
        }
        version = subprocess.run([cli, "--version"], timeout=5, **options)
        if version.stdout.strip() != APPROVED_VERSION:
            raise UsageError("Antigravity CLI version 1.5.13 is required.")
        result = subprocess.run(
            [cli, "--disable-slash-commands=false", "--output-format", "json", "-p", "/usage"],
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
            if executable not in {"agy", "antigravity"}:
                continue
            # The command name in stat can contain spaces or parentheses.
            fields = (process / "stat").read_bytes().rsplit(b")", 1)[-1].split()
            if len(fields) < 5 or fields[0] in {b"T", b"t", b"Z", b"X", b"x"}:
                continue
            argv = (process / "cmdline").read_bytes().rstrip(b"\0").split(b"\0")
            if executable == "agy":
                terminal = int(fields[4])
                stdin = process / "fd/0"
                # A piped prompt can still have a controlling terminal.
                if not terminal or (
                    stdin.stat().st_rdev != terminal and stdin.readlink() != Path("/dev/tty")
                ):
                    continue
        except OSError:
            # Process exit and permission changes can race with the scan.
            continue
        if not argv[0]:
            continue
        if executable == "antigravity":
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


def cache_is_fresh(quota, path, now):
    cached = quota.read_cache(path)
    updated = quota.positive_int(cached.get("updatedAt"))
    items = cached.get("windows")
    if updated is None or not 0 <= now - updated < quota.STATUSLINE_TTL or not isinstance(items, list):
        return False
    windows = []
    for value in items:
        item = quota.obj(value)
        window = quota.antigravity_window(item.get("label"), item.get("usedPercent"), item.get("resetsAt"))
        if window is not None:
            windows.append(window)
    # cached_statusline hides expired buckets, which can leave a partial report marked ok.
    return bool(windows) and len(quota.active_windows(windows, now)) == len(windows)


def cache_generation(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    return info.st_dev, info.st_ino, info.st_mtime_ns, info.st_ctime_ns


def refresh(quota, proc):
    directory = quota.cache_directory()
    path = directory / "antigravity.json"
    retry_path = directory / "antigravity-retry.json"
    flags = os.O_CREAT | os.O_RDWR
    refresh_fd = quota.open_private(directory / "antigravity-refresh.lock", flags)
    with os.fdopen(refresh_fd, "rb") as refresh_lock:
        try:
            fcntl.flock(refresh_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        lock_fd = quota.open_private(directory / "antigravity.lock", flags)
        with os.fdopen(lock_fd, "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_SH)
            now = int(time.time())
            if cache_is_fresh(quota, path, now):
                return
            before = cache_generation(path)
            fcntl.flock(lock, fcntl.LOCK_UN)

            retry = quota.read_cache(retry_path)
            retry_at = quota.positive_int(retry.get("retryAt")) or 0
            if 0 < retry_at - now <= RETRY_DELAYS[-1] + RETRY_JITTER or not antigravity_running(proc):
                return

            try:
                payload = statusline_payload(run_usage(), quota.MAX_PAYLOAD)
                now = int(time.time())
                windows = quota.active_windows(quota.antigravity_windows(payload), now)
                if not windows:
                    raise ValueError
                fcntl.flock(lock, fcntl.LOCK_EX)
                # The statusLine handler replaces the cache atomically under this lock.
                if cache_generation(path) == before:
                    quota.write_cache(path, {"updatedAt": now, "windows": windows})
            except (OSError, subprocess.SubprocessError, ValueError, RecursionError, UsageError):
                previous = quota.positive_int(retry.get("failures")) or 0
                failures = min(previous + 1, len(RETRY_DELAYS))
                delay = RETRY_DELAYS[failures - 1] + random.randint(0, RETRY_JITTER)
                quota.write_cache(retry_path, {"failures": failures, "retryAt": int(time.time()) + delay})
                raise
            retry_path.unlink(missing_ok=True)


def main(proc=Path("/proc")):
    try:
        refresh(load_quota(), proc)
    except UsageError as error:
        raise SystemExit(str(error)) from None
    except (OSError, subprocess.SubprocessError, ValueError, RecursionError):
        raise SystemExit("The headless Antigravity quota refresh failed.") from None


if __name__ == "__main__":
    main()
