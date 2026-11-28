"""Refresh the DMS Antigravity cache with the CLI's headless quota command."""

import fcntl
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time


APPROVED_VERSION = b"1.5.13"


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
        raise SystemExit("Antigravity CLI was not found on PATH.")
    cli = Path(cli).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="agy-usage-", dir="/tmp") as work:
        options = {
            "cwd": work, "stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE,
            "stderr": subprocess.DEVNULL, "check": True,
        }
        version = subprocess.run([cli, "--version"], timeout=5, **options)
        if version.stdout.strip() != APPROVED_VERSION:
            raise SystemExit("Antigravity CLI version 1.5.13 is required.")
        result = subprocess.run(
            [cli, "--disable-slash-commands=false", "--output-format", "json", "-p", "/usage"],
            timeout=30, **options,
        )
        return result.stdout


def cache_generation(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    return info.st_dev, info.st_ino, info.st_mtime_ns, info.st_ctime_ns


def refresh(quota):
    directory = quota.cache_directory()
    path = directory / "antigravity.json"
    lock_fd = quota.open_private(directory / "antigravity.lock", os.O_CREAT | os.O_RDWR)
    with os.fdopen(lock_fd, "rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_SH)
        current = quota.cached_statusline("antigravity", path, int(time.time()))
        if current and current["status"] == "ok":
            return
        before = cache_generation(path)
        fcntl.flock(lock, fcntl.LOCK_UN)

        payload = statusline_payload(run_usage(), quota.MAX_PAYLOAD)
        fcntl.flock(lock, fcntl.LOCK_EX)
        # The statusLine handler replaces the cache atomically under this lock.
        if cache_generation(path) != before:
            return
        now = int(time.time())
        windows = quota.active_windows(quota.antigravity_windows(payload), now)
        if not windows:
            raise ValueError
        quota.write_cache(path, {"updatedAt": now, "windows": windows})


if __name__ == "__main__":
    try:
        refresh(load_quota())
    except (OSError, subprocess.SubprocessError, ValueError, RecursionError):
        raise SystemExit("The headless Antigravity quota refresh failed.") from None
