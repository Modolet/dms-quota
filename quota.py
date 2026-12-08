"""Collect subscription rate limits for the desktop widget on Linux."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import random
import re
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time

MAX_PAYLOAD = 1024 * 1024
CODEX_TTL = 60
CODEX_BACKOFF = 180
STATUSLINE_TTL = 15 * 60
STATUSLINE_MAX_AGE = 60 * 60
ANTIGRAVITY_RETRY_DELAYS = (300, 600, 1200, 1710)
ANTIGRAVITY_RETRY_JITTER = 90
CLAUDE_WINDOWS = {"five_hour": 300, "seven_day": 10080}
ANTIGRAVITY_WINDOWS = {
    "gemini-5h": 300,
    "gemini-weekly": 10080,
    "3p-5h": 300,
    "3p-weekly": 10080,
}
ANTIGRAVITY_WINDOW_NAMES = {"5h": 300, "weekly": 10080}
STATUSLINE_SERVICES = {"claude": "claude", "antigravity": "agy"}
SERVICE_NAMES = {"codex": "Codex", "claude": "Claude", "antigravity": "Antigravity"}


def obj(value):
    return value if isinstance(value, dict) else {}


def positive_int(value):
    return value if type(value) is int and 0 < value < 2**53 else None


def window(minutes, percent, reset, *, label=None):
    if (positive_int(minutes) or (minutes is None and label is not None)) and type(percent) in (int, float) and 0 <= percent <= 100:
        result = {"minutes": minutes, "usedPercent": percent, "resetsAt": positive_int(reset)}
        if label is not None:
            result["label"] = label
        return result
    return None


def service(service_id, status, message, updated=None, windows=()):
    return {
        "id": service_id,
        "name": SERVICE_NAMES[service_id],
        "status": status,
        "message": message,
        "updatedAt": updated,
        "windows": list(windows),
    }


def cache_directory():
    base = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    directory = base / "dms-quota"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = directory.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise OSError("Quota cache directory must be private")
    return directory


def open_private(path, flags):
    fd = os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        os.close(fd)
        raise OSError("Quota cache file must be private")
    return fd


def read_cache(path):
    try:
        with os.fdopen(open_private(path, os.O_RDONLY), "rb") as handle:
            return obj(json.loads(handle.read(MAX_PAYLOAD)))
    except (OSError, ValueError, RecursionError):
        return {}


def local_metadata(path):
    try:
        with path.open("rb") as stream:
            raw = stream.read(MAX_PAYLOAD + 1)
        return obj(json.loads(raw)) if len(raw) <= MAX_PAYLOAD else {}
    except (OSError, ValueError, RecursionError):
        return {}


def antigravity_email(value):
    if isinstance(value, str):
        email = value.strip()
        if email.isprintable() and len(email) <= 254 and re.fullmatch(r"[^@\s<>]+@[^@\s<>]+", email):
            return email
    return None


def antigravity_account_id(email):
    return "antigravity-" + hashlib.sha256(email.casefold().encode()).hexdigest()


def antigravity_accounts():
    accounts = {}

    def record(value, source, *, has_t3=False, usage_home=None, t3_instance=None):
        email = antigravity_email(value)
        if email is None:
            return
        account = accounts.setdefault(
            email.casefold(),
            {"email": email, "sources": [], "has_t3": False, "usage_homes": [], "t3_instances": []},
        )
        if source not in account["sources"]:
            account["sources"].append(source)
        if has_t3:
            account["has_t3"] = True
        if usage_home is not None and usage_home not in account["usage_homes"]:
            account["usage_homes"].append(usage_home)
        if t3_instance is not None and t3_instance not in account["t3_instances"]:
            account["t3_instances"].append(t3_instance)

    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    hub = local_metadata(config / "Antigravity" / "app_storage.json")
    record(hub.get("agy.onboarding.lastLoginUsername"), "Antigravity Hub")

    cli_home = Path.home()
    cli_token = cli_home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
    # Only the identity field is returned. Never forward or cache credential data.
    cli_email = antigravity_email(read_cache(cli_token).get("id_token_email"))
    if cli_email is not None:
        record(cli_email, "Antigravity CLI", usage_home=cli_home)

    userdata = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3") / "userdata"
    instances = obj(local_metadata(userdata / "settings.json").get("providerInstances"))
    for key, instance in {"antigravity": {"driver": "antigravity"}, **instances}.items():
        inst = obj(instance)
        if inst.get("driver") != "antigravity" or inst.get("enabled") is False:
            continue
        profile = hashlib.sha256(key.encode("utf-8", "surrogatepass")).hexdigest()
        profile_dir = userdata / "providers" / "antigravity" / profile
        acp_token = profile_dir / "antigravity-acp" / "antigravity-oauth-token"
        usage_home = profile_dir / "usage-home"
        usage_token = usage_home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
        # Only the identity field is returned. Never forward or cache credential data.
        acp_email = antigravity_email(read_cache(acp_token).get("id_token_email"))
        usage_email = antigravity_email(read_cache(usage_token).get("id_token_email"))
        email = acp_email or usage_email
        if email is None:
            continue
        display_name = inst.get("displayName")
        if isinstance(display_name, str):
            display_name = display_name.strip()
        else:
            display_name = ""
        if display_name and display_name.isprintable() and display_name.casefold() != "antigravity":
            source = f"T3 Code ({display_name})"
        else:
            source = "T3 Code"
        matched_usage_home = (
            usage_home if usage_email is not None and usage_email.casefold() == email.casefold() else None
        )
        t3_instance = {
            "providerInstanceId": key,
            "displayName": display_name or "Antigravity",
            "driver": "antigravity",
        }
        record(email, source, has_t3=True, usage_home=matched_usage_home, t3_instance=t3_instance)
    return list(accounts.values())


def write_cache(path, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as handle:
        temporary = Path(handle.name)
        try:
            json.dump(value, handle, allow_nan=False)
            handle.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def codex_windows(result):
    bucket = obj(obj(result.get("rateLimitsByLimitId")).get("codex"))
    if not bucket:
        fallback = obj(result.get("rateLimits"))
        if fallback.get("limitId") in (None, "codex"):
            bucket = fallback
    windows = []
    for key in ("primary", "secondary"):
        item = obj(bucket.get(key))
        parsed = window(item.get("windowDurationMins"), item.get("usedPercent"), item.get("resetsAt"))
        if parsed is not None:
            windows.append(parsed)
    return sorted(windows, key=lambda item: item["minutes"])


class AppServer:
    def __init__(self, process, selector):
        self.process = process
        self.selector = selector
        self.deadline = time.monotonic() + 5
        self.buffer = bytearray()

    def send(self, method, request_id=None, params=None):
        message = {"method": method}
        if request_id is not None:
            message["id"] = request_id
        if params is not None:
            message["params"] = params
        self.process.stdin.write(json.dumps(message).encode() + b"\n")

    def request(self, method, request_id, params=None):
        self.send(method, request_id, params)
        while True:
            remaining = self.deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError
            index = self.buffer.find(b"\n")
            if index < 0:
                if not self.selector.select(remaining):
                    raise TimeoutError
                data = os.read(self.process.stdout.fileno(), 65536)
                if not data or len(self.buffer) + len(data) > MAX_PAYLOAD:
                    raise OSError("Invalid app-server response")
                self.buffer.extend(data)
                continue
            response = obj(json.loads(self.buffer[:index]))
            del self.buffer[:index + 1]
            if response.get("id") == request_id and "method" not in response:
                if "error" in response or not isinstance(response.get("result"), dict):
                    raise OSError("App-server request failed")
                return response["result"]


def fetch_codex(executable):
    try:
        with subprocess.Popen(
            [executable, "app-server", "--listen", "stdio://"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, bufsize=0,
        ) as process, selectors.DefaultSelector() as selector:
            try:
                selector.register(process.stdout, selectors.EVENT_READ)
                server = AppServer(process, selector)
                server.request("initialize", 1, {
                    "clientInfo": {"name": "dms_quota", "version": "1.0.0"},
                })
                server.send("initialized")
                result = server.request("account/read", 2, {"refreshToken": False})
                account = obj(result.get("account"))
                if not account:
                    return service("codex", "unavailable", "Sign in to Codex to see subscription usage.")
                if account.get("type") == "apiKey":
                    return service("codex", "unavailable", "API key sessions have no subscription quota.")
                windows = codex_windows(server.request("account/rateLimits/read", 3))
            finally:
                process.kill()
    except TimeoutError:
        return service("codex", "unavailable", "Codex quota request timed out.")
    except (OSError, ValueError, RecursionError):
        return service("codex", "unavailable", "Codex quota is unavailable.")
    if not windows:
        return service("codex", "unavailable", "Codex returned no subscription quota windows.")
    return service("codex", "ok", "Subscription usage", int(time.time()), windows)


def cached_codex(directory, executable, now, *, force=False):
    path = directory / "codex.json"
    # Keep the lock file stable across atomic cache replacements.
    with os.fdopen(open_private(directory / "codex.lock", os.O_CREAT | os.O_RDWR), "rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        cached = read_cache(path)
        result = obj(cached.get("result"))
        checked = positive_int(cached.get("checkedAt"))
        ttl = CODEX_TTL if result.get("status") == "ok" else CODEX_BACKOFF
        if not force and result and checked and cached.get("source") == executable and 0 <= max(now, int(time.time())) - checked < ttl:
            return result
        result = fetch_codex(executable)
        write_cache(path, {"checkedAt": int(time.time()), "source": executable, "result": result})
        return result


def active_windows(windows, now):
    return [item for item in windows if item["resetsAt"] is None or item["resetsAt"] > now]


def claude_windows(payload):
    limits = obj(payload.get("rate_limits"))
    windows = []
    for key, minutes in CLAUDE_WINDOWS.items():
        item = obj(limits.get(key))
        parsed = window(minutes, item.get("used_percentage"), item.get("resets_at"))
        if parsed is not None:
            windows.append(parsed)
    return windows


def antigravity_reset(value):
    if isinstance(value, str):
        try:
            timestamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
            if timestamp.utcoffset() is not None:
                return positive_int(int(timestamp.timestamp()))
        except (ValueError, OverflowError, OSError):
            pass
    return None


def antigravity_window(label, percent, reset, *, minutes=None, window_name=None):
    if isinstance(label, str) and label.strip() and label.isprintable():
        resolved_minutes = (
            positive_int(minutes)
            or ANTIGRAVITY_WINDOWS.get(label)
            or ANTIGRAVITY_WINDOW_NAMES.get(window_name)
        )
        return window(resolved_minutes, percent, reset, label=label)
    return None


def antigravity_windows(payload):
    windows = []
    for label, value in sorted(obj(payload.get("quota")).items()):
        item = obj(value)
        fraction = item.get("remaining_fraction")
        if item.get("disabled") or type(fraction) not in (int, float) or not 0 <= fraction <= 1:
            continue
        parsed = antigravity_window(
            label, (1 - fraction) * 100, antigravity_reset(item.get("reset_time")),
            window_name=item.get("window"),
        )
        if parsed is not None:
            windows.append(parsed)
    return windows


def statusline_windows(service_id, items):
    windows = []
    if isinstance(items, list):
        for value in items:
            item = obj(value)
            percent, reset = item.get("usedPercent"), item.get("resetsAt")
            if service_id == "antigravity":
                parsed = antigravity_window(
                    item.get("label"), percent, reset, minutes=item.get("minutes"),
                )
            elif item.get("minutes") in CLAUDE_WINDOWS.values():
                parsed = window(item.get("minutes"), percent, reset)
            else:
                parsed = None
            if parsed is not None:
                windows.append(parsed)
    return windows


def has_antigravity_client(proc):
    try:
        import agy_usage

        return agy_usage.antigravity_running(proc)
    except (OSError, ImportError):
        return False


def has_t3code_client(proc):
    try:
        import agy_usage

        return agy_usage.t3code_running(proc)
    except (OSError, ImportError):
        return False


def cached_statusline(service_id, path, now, *, active=None, account=None):
    cached = read_cache(path) if path is not None else {}
    if account is None and not cached and not shutil.which(STATUSLINE_SERVICES[service_id]):
        return None
    updated = positive_int(cached.get("updatedAt"))
    age = now - updated if updated is not None else -1
    name = SERVICE_NAMES[service_id]
    windows = active_windows(statusline_windows(service_id, cached.get("windows")), now)
    if age >= STATUSLINE_MAX_AGE:
        windows = [w for w in windows if service_id == "antigravity" and w["resetsAt"] is not None]
    if active is False:
        snapshot = service(service_id, "inactive", "", updated, windows if age >= 0 else ())
    elif age >= 0 and windows:
        status = "ok" if age < STATUSLINE_TTL else "stale"
        message = "Subscription usage" if status == "ok" else f"Waiting for updated {name} usage."
        snapshot = service(service_id, status, message, updated, windows)
    else:
        source = "Claude Code" if service_id == "claude" else name
        message = "Quota cache unavailable." if path is None else f"Waiting for subscription usage from {source}."
        snapshot = service(service_id, "unavailable", message)
    if account is not None:
        snapshot.update(id=antigravity_account_id(account), name=account)
    return snapshot


def cache_generation(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    return info.st_dev, info.st_ino, info.st_mtime_ns, info.st_ctime_ns


def _refresh_antigravity_target(
    directory, cache_id, usage_homes, get_resolved_cli, agy_usage, *, force=False,
):
    path = directory / f"{cache_id}.json"
    retry_path = directory / f"{cache_id}-retry.json"
    flags = os.O_CREAT | os.O_RDWR
    with os.fdopen(open_private(directory / f"{cache_id}-refresh.lock", flags), "rb") as refresh_lock:
        try:
            fcntl.flock(refresh_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        with os.fdopen(open_private(directory / f"{cache_id}.lock", flags), "rb") as statusline_lock:
            fcntl.flock(statusline_lock, fcntl.LOCK_SH)
            now = int(time.time())
            cached = read_cache(path)
            updated = positive_int(cached.get("updatedAt"))
            windows = statusline_windows("antigravity", cached.get("windows"))
            if (
                not force
                and updated and 0 <= now - updated < STATUSLINE_TTL
                and windows and windows == active_windows(windows, now)
            ):
                return
            before = cache_generation(path)
            fcntl.flock(statusline_lock, fcntl.LOCK_UN)

            retry = read_cache(retry_path)
            retry_at = positive_int(retry.get("retryAt")) or 0
            if not force and 0 < retry_at - now <= ANTIGRAVITY_RETRY_DELAYS[-1] + ANTIGRAVITY_RETRY_JITTER:
                return

            previous = positive_int(retry.get("failures")) or 0
            failures = min(previous + 1, len(ANTIGRAVITY_RETRY_DELAYS))
            delay = ANTIGRAVITY_RETRY_DELAYS[failures - 1] + random.randint(0, ANTIGRAVITY_RETRY_JITTER)
            # Preserve the retry interval if the widget closes while the CLI runs.
            write_cache(retry_path, {"failures": failures, "retryAt": int(time.time()) + delay})
            default_home = Path.home()
            try:
                resolved = get_resolved_cli()
                _cli_path, mode = resolved
                last_error = None
                windows = None
                for usage_home in usage_homes:
                    query_home = None if (usage_home is None or usage_home == default_home) else usage_home
                    try:
                        raw = agy_usage.run_usage(home=query_home, resolved=resolved)
                        payload = agy_usage.statusline_payload(raw, MAX_PAYLOAD, mode=mode)
                        now = int(time.time())
                        parsed = active_windows(antigravity_windows(payload), now)
                        if not parsed:
                            raise ValueError
                        windows = parsed
                        break
                    except (OSError, subprocess.SubprocessError, ValueError, RecursionError, agy_usage.UsageError) as exc:
                        last_error = exc
                if not windows:
                    raise last_error or ValueError
                fcntl.flock(statusline_lock, fcntl.LOCK_EX)
                # A statusline report arriving during the query takes precedence.
                if cache_generation(path) == before:
                    write_cache(path, {"updatedAt": now, "windows": windows})
            except (OSError, subprocess.SubprocessError, ValueError, RecursionError, agy_usage.UsageError):
                write_cache(retry_path, {"failures": failures, "retryAt": int(time.time()) + delay})
            else:
                retry_path.unlink(missing_ok=True)


def refresh_antigravity(directory, proc=Path("/proc"), accounts=None, *, force=False):
    import agy_usage

    client_active = agy_usage.antigravity_running(proc)
    if accounts:
        t3_active = agy_usage.t3code_running(proc) if any(account["has_t3"] for account in accounts) else False
        targets = []
        for account in accounts:
            account_active = force or client_active or (account["has_t3"] and t3_active)
            if account_active and account["usage_homes"]:
                targets.append((antigravity_account_id(account["email"]), account["usage_homes"]))
    else:
        targets = [("antigravity", [None])] if (force or client_active) else []

    if not targets:
        return

    cli_lock = threading.Lock()
    cli_state = {"ready": False, "value": None, "error": None}

    def get_resolved_cli():
        with cli_lock:
            if not cli_state["ready"]:
                try:
                    cli_state["value"] = agy_usage.resolve_cli()
                except Exception as exc:
                    cli_state["error"] = exc
                cli_state["ready"] = True
            if cli_state["error"] is not None:
                raise cli_state["error"]
            return cli_state["value"]

    if len(targets) == 1:
        cache_id, usage_homes = targets[0]
        _refresh_antigravity_target(
            directory, cache_id, usage_homes, get_resolved_cli, agy_usage, force=force,
        )
        return

    pool = ThreadPoolExecutor(max_workers=min(4, len(targets)))
    try:
        futures = [
            pool.submit(
                _refresh_antigravity_target,
                directory, cache_id, usage_homes, get_resolved_cli, agy_usage, force=force,
            )
            for cache_id, usage_homes in targets
        ]
        for future in futures:
            future.result()
    except BaseException:
        pool.shutdown(wait=False, cancel_futures=True)
        raise
    else:
        pool.shutdown(wait=True)


def save_statusline(directory, service_id, cache_id, now, windows):
    path = directory / f"{cache_id}.json"
    with os.fdopen(open_private(directory / f"{cache_id}.lock", os.O_CREAT | os.O_RDWR), "rb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        previous = read_cache(path)
        # Record when agy last reported quota, even if its percentages stayed flat.
        # Limit heartbeat writes during frequent status-line redraws.
        reported = positive_int(previous.get("updatedAt")) or 0
        heartbeat = service_id == "antigravity" and windows and not 0 <= now - reported < 60
        if previous.get("windows") != windows or heartbeat:
            write_cache(path, {"updatedAt": now, "windows": windows})
    return path


def statusline(directory, service_id):
    name = SERVICE_NAMES[service_id]
    try:
        raw = sys.stdin.buffer.read(MAX_PAYLOAD + 1)
        payload = json.loads(raw) if len(raw) <= MAX_PAYLOAD else None
    except (ValueError, RecursionError):
        payload = None
    if not isinstance(payload, dict):
        return f"{name} quota unavailable"
    now = int(time.time())
    parse = claude_windows if service_id == "claude" else antigravity_windows
    windows = active_windows(parse(payload), now)
    email = antigravity_email(payload.get("email")) if service_id == "antigravity" else None
    if email is not None:
        cache_id = antigravity_account_id(email)
        path = directory / f"{cache_id}.json"
        if windows:
            save_statusline(directory, service_id, cache_id, now, windows)
        snapshot = cached_statusline(service_id, path, now, account=email)
        # The legacy snapshot serves setups where account discovery finds no identities.
        if not antigravity_accounts():
            save_statusline(directory, service_id, service_id, now, windows)
    else:
        path = save_statusline(directory, service_id, service_id, now, windows)
        snapshot = cached_statusline(service_id, path, now)
    if snapshot is None or snapshot["status"] == "unavailable":
        return f"{name} quota unavailable"
    labels = {300: "5h", 10080: "7d"}
    usage = " · ".join(
        f'{item.get("label") or labels[item["minutes"]]} {100 - item["usedPercent"]:g}%'
        for item in snapshot["windows"]
    )
    stale = " (stale)" if snapshot["status"] == "stale" else ""
    return f"{name} remaining: {usage}{stale}"


def terminate(signum, _frame):
    raise SystemExit(128 + signum)


def collect_services(
    *,
    refresh_antigravity_flag=False,
    force_refresh=False,
    proc=Path("/proc"),
    handle_sigterm=False,
):
    services = []
    accounts = antigravity_accounts()
    active = has_antigravity_client(proc)
    t3_active = has_t3code_client(proc) if any(account["has_t3"] for account in accounts) else False
    directory = None
    statusline_ids = ("claude",) if accounts else STATUSLINE_SERVICES
    executable = shutil.which("codex")
    try:
        directory = cache_directory()
        if refresh_antigravity_flag or force_refresh:
            if handle_sigterm:
                # Let subprocess.run terminate its child and clean up the working directory.
                signal.signal(signal.SIGTERM, terminate)
            try:
                refresh_antigravity(directory, proc, accounts=accounts, force=force_refresh)
            except (OSError, ImportError):
                pass
        now = int(time.time())
        if executable:
            codex = cached_codex(directory, executable, now, force=force_refresh)
            if codex["status"] == "ok":
                codex = {**codex, "windows": active_windows(codex["windows"], int(time.time()))}
                if not codex["windows"]:
                    codex = service("codex", "unavailable", "Waiting for updated Codex usage.")
            services.append(codex)
        for service_id in statusline_ids:
            snapshot = cached_statusline(
                service_id, directory / f"{service_id}.json", int(time.time()),
                active=active if service_id == "antigravity" else None,
            )
            if snapshot:
                services.append(snapshot)
    except OSError:
        for service_id, command in {"codex": "codex", **STATUSLINE_SERVICES}.items():
            if service_id == "antigravity" and accounts:
                continue
            installed = shutil.which(command)
            if installed and not any(item["id"] == service_id for item in services):
                if service_id == "antigravity" and not active:
                    services.append(service(service_id, "inactive", ""))
                else:
                    services.append(service(service_id, "unavailable", "Quota cache unavailable."))
    now = int(time.time())
    for account in accounts:
        email = account["email"]
        path = directory / f"{antigravity_account_id(email)}.json" if directory is not None else None
        account_active = force_refresh or active or (account["has_t3"] and t3_active)
        snapshot = cached_statusline("antigravity", path, now, active=account_active, account=email)
        snapshot["sources"] = account["sources"]
        if account["t3_instances"]:
            snapshot["t3Instances"] = account["t3_instances"]
        services.append(snapshot)
    return services


def main(*, proc=Path("/proc")):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("mode", nargs="?", choices=[f"{key}-statusline" for key in STATUSLINE_SERVICES])
    modes.add_argument("--refresh-antigravity", action="store_true",
                       help="refresh stale Antigravity usage while the application is active")
    args = parser.parse_args()
    if args.mode:
        service_id = args.mode.removesuffix("-statusline")
        try:
            print(statusline(cache_directory(), service_id))
        except OSError:
            print(f"{SERVICE_NAMES[service_id]} quota cache unavailable")
        return
    services = collect_services(
        refresh_antigravity_flag=args.refresh_antigravity,
        proc=proc,
        handle_sigterm=True,
    )
    print(json.dumps({"services": services}, separators=(",", ":"), allow_nan=False))


if __name__ == "__main__":
    main()
