"""Stdio MCP server exposing subscription quota snapshots and routing hints."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import sys
import time

import quota

SERVER_NAME = "dms-quota-mcp"
SERVER_VERSION = "1.5.0"
DEFAULT_PROTOCOL_VERSION = "2024-11-05"

DEFAULT_EXHAUSTED_REMAINING = 2.0
DEFAULT_TIGHT_REMAINING = 20.0

AVAILABILITY_RANK = {
    "available": 0,
    "unmetered": 0,
    "tight": 1,
    "stale": 2,
    "unavailable": 3,
    "exhausted": 4,
}


def routing_config_path():
    override = os.environ.get("DMS_QUOTA_ROUTING_CONFIG")
    if override:
        return Path(override).expanduser()
    base = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    return base / "dms-quota" / "routing.json"


def load_routing_config(path=None):
    target = Path(path) if path is not None else routing_config_path()
    data = quota.local_metadata(target)
    thresholds = quota.obj(data.get("thresholds"))
    exhausted = thresholds.get("exhaustedRemainingPercent", DEFAULT_EXHAUSTED_REMAINING)
    tight = thresholds.get("tightRemainingPercent", DEFAULT_TIGHT_REMAINING)
    if type(exhausted) not in (int, float) or not 0 <= exhausted <= 100:
        exhausted = DEFAULT_EXHAUSTED_REMAINING
    if type(tight) not in (int, float) or not 0 <= tight <= 100:
        tight = DEFAULT_TIGHT_REMAINING
    return {
        "thresholds": {
            "exhaustedRemainingPercent": float(exhausted),
            "tightRemainingPercent": float(tight),
        },
        "providers": quota.obj(data.get("providers")),
        "fallbacks": quota.obj(data.get("fallbacks")),
    }


def load_t3_provider_instances():
    userdata = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3") / "userdata"
    instances = quota.obj(quota.local_metadata(userdata / "settings.json").get("providerInstances"))
    result = {}
    for key, raw in instances.items():
        inst = quota.obj(raw)
        if not isinstance(key, str) or not key:
            continue
        display_name = inst.get("displayName")
        cleaned_name = display_name.strip() if isinstance(display_name, str) and display_name.strip() else None
        result[key] = {
            "providerInstanceId": key,
            "displayName": cleaned_name,
            "driver": inst.get("driver") if isinstance(inst.get("driver"), str) else "",
            "enabled": inst.get("enabled") is not False,
        }
    return result


def format_duration(seconds):
    if seconds is None or seconds <= 0:
        return None
    if seconds < 60:
        return "<1m"
    minutes = int(seconds // 60)
    hours, rem_minutes = divmod(minutes, 60)
    days, rem_hours = divmod(hours, 24)
    if days > 0:
        return f"{days}d {rem_hours}h"
    if hours > 0:
        return f"{hours}h {rem_minutes}m"
    return f"{rem_minutes}m"


def window_label(item):
    label = item.get("label")
    if isinstance(label, str) and label.strip():
        return label.strip()
    minutes = item.get("minutes")
    if minutes == 300:
        return "5h"
    if minutes == 10080:
        return "7d"
    if isinstance(minutes, int) and minutes > 0:
        return f"{minutes}m"
    return "window"


def bucket_for_window(driver, label):
    if driver != "antigravity":
        return "default"
    if label.startswith("gemini-"):
        return "gemini"
    if label.startswith("3p-"):
        return "3p"
    return "other"


def format_window(item, now):
    used = round(float(item["usedPercent"]), 1)
    remaining = round(max(0.0, min(100.0, 100.0 - float(item["usedPercent"]))), 1)
    resets_at = item.get("resetsAt")
    resets_in = format_duration(resets_at - now) if isinstance(resets_at, int) and resets_at > now else None
    entry = {
        "label": window_label(item),
        "usedPercent": used,
        "remainingPercent": remaining,
        "resetsAt": resets_at,
        "resetsIn": resets_in,
    }
    if item.get("minutes") is not None:
        entry["minutes"] = item["minutes"]
    return entry


def effective_status(raw_status, updated_at, has_windows, now):
    if raw_status != "inactive":
        return raw_status
    if not has_windows or not isinstance(updated_at, int):
        return "unavailable"
    age = now - updated_at
    if 0 <= age < quota.STATUSLINE_TTL:
        return "ok"
    return "stale"


def summarize_bucket(windows, status, thresholds):
    if not windows:
        return {
            "availability": "unavailable",
            "minRemainingPercent": None,
            "bottleneck": None,
            "windows": [],
        }
    bottleneck = min(
        windows,
        key=lambda item: (item["remainingPercent"], item.get("minutes") or 10**9),
    )
    min_remaining = bottleneck["remainingPercent"]
    exhausted_pct = thresholds["exhaustedRemainingPercent"]
    tight_pct = thresholds["tightRemainingPercent"]
    if min_remaining <= exhausted_pct:
        availability = "exhausted"
    elif status == "stale":
        availability = "stale"
    elif min_remaining < tight_pct:
        availability = "tight"
    else:
        availability = "available"
    return {
        "availability": availability,
        "minRemainingPercent": min_remaining,
        "bottleneck": {
            "label": bottleneck["label"],
            "remainingPercent": bottleneck["remainingPercent"],
            "usedPercent": bottleneck["usedPercent"],
            "resetsAt": bottleneck["resetsAt"],
            "resetsIn": bottleneck["resetsIn"],
        },
        "windows": windows,
    }


def build_provider_entry(
    *,
    provider_instance_id,
    display_name,
    driver,
    raw_service,
    routing_meta,
    thresholds,
    now,
):
    updated_at = raw_service.get("updatedAt")
    raw_windows = raw_service.get("windows") or []
    status = effective_status(raw_service.get("status", "unavailable"), updated_at, bool(raw_windows), now)
    grouped = {}
    for item in raw_windows:
        formatted = format_window(item, now)
        bucket = bucket_for_window(driver, formatted["label"])
        grouped.setdefault(bucket, []).append(formatted)

    if driver == "antigravity":
        bucket_names = ["gemini", "3p", *[name for name in sorted(grouped) if name not in ("gemini", "3p")]]
    else:
        bucket_names = ["default"]

    buckets = {
        name: summarize_bucket(grouped.get(name, []), status, thresholds)
        for name in bucket_names
    }

    priority = routing_meta.get("priority", 100)
    if type(priority) is not int:
        priority = 100
    tier = routing_meta.get("tier")
    entry = {
        "providerInstanceId": provider_instance_id,
        "displayName": display_name,
        "driver": driver,
        "status": status,
        "updatedAt": updated_at,
        "ageSeconds": max(0, now - updated_at) if isinstance(updated_at, int) else None,
        "priority": priority,
        "buckets": buckets,
    }
    if isinstance(tier, str) and tier.strip():
        entry["tier"] = tier.strip()
    return entry


def rank_providers_for_bucket(providers, driver, bucket_name):
    matching = [
        item for item in providers
        if item["driver"] == driver and bucket_name in item["buckets"]
    ]

    def sort_key(item):
        bucket = item["buckets"][bucket_name]
        rank = AVAILABILITY_RANK.get(bucket["availability"], 3)
        remaining = bucket["minRemainingPercent"]
        remaining_sort = -(remaining if remaining is not None else -1.0)
        return (rank, item["priority"], remaining_sort, item["providerInstanceId"])

    ordered = sorted(matching, key=sort_key)
    usable = [
        item["providerInstanceId"]
        for item in ordered
        if item["buckets"][bucket_name]["availability"] not in ("exhausted", "unavailable")
    ]
    return {
        "preferred": usable[0] if usable else None,
        "usableOrder": usable,
        "ranked": [
            {
                "providerInstanceId": item["providerInstanceId"],
                "displayName": item["displayName"],
                "tier": item.get("tier"),
                "availability": item["buckets"][bucket_name]["availability"],
                "minRemainingPercent": item["buckets"][bucket_name]["minRemainingPercent"],
                "resetsIn": (item["buckets"][bucket_name]["bottleneck"] or {}).get("resetsIn"),
            }
            for item in ordered
        ],
    }


def evaluate_fallbacks(fallbacks_cfg, providers_by_id, t3_instances):
    evaluated = {}
    for role, candidates in fallbacks_cfg.items():
        if not isinstance(candidates, list):
            continue
        items = []
        for raw in candidates:
            candidate = quota.obj(raw)
            instance_id = candidate.get("providerInstanceId")
            model = candidate.get("model")
            if not isinstance(instance_id, str) or not isinstance(model, str):
                continue
            bucket_name = candidate.get("bucket")
            provider = providers_by_id.get(instance_id)
            t3_meta = t3_instances.get(instance_id)
            if t3_meta is not None and not t3_meta["enabled"]:
                availability = "disabled"
                usable = False
                resets_in = None
            elif provider is not None:
                selected_bucket = bucket_name or ("gemini" if provider["driver"] == "antigravity" else "default")
                bucket = provider["buckets"].get(selected_bucket)
                if bucket is None:
                    availability = "unavailable"
                    usable = False
                    resets_in = None
                else:
                    availability = bucket["availability"]
                    usable = availability not in ("exhausted", "unavailable")
                    resets_in = (bucket["bottleneck"] or {}).get("resetsIn")
            else:
                availability = "unmetered"
                usable = True
                resets_in = None

            item = {
                "providerInstanceId": instance_id,
                "model": model,
                "availability": availability,
                "usable": usable,
            }
            if isinstance(bucket_name, str) and bucket_name:
                item["bucket"] = bucket_name
            if isinstance(candidate.get("options"), dict) and candidate["options"]:
                item["options"] = candidate["options"]
            if resets_in is not None:
                item["resetsIn"] = resets_in
            items.append(item)

        items.sort(key=lambda item: (0 if item["usable"] else 1, AVAILABILITY_RANK.get(item["availability"], 5)))
        evaluated[role] = {
            "recommended": next((item for item in items if item["usable"]), None),
            "candidates": items,
        }
    return evaluated


def build_quota_report(*, refresh=False, routing_path=None, proc=Path("/proc"), now=None):
    config = load_routing_config(routing_path)
    thresholds = config["thresholds"]
    provider_cfg = config["providers"]
    t3_instances = load_t3_provider_instances()

    raw_services = quota.collect_services(
        refresh_antigravity_flag=True,
        force_refresh=bool(refresh),
        proc=proc,
        handle_sigterm=False,
    )
    current = int(time.time()) if now is None else int(now)

    providers = []
    seen_ids = set()
    for svc in raw_services:
        svc_id = svc.get("id", "")
        if svc_id == "codex":
            meta = t3_instances.get("codex", {})
            if meta.get("enabled") is False:
                continue
            display = meta.get("displayName") or "Codex"
            providers.append(build_provider_entry(
                provider_instance_id="codex",
                display_name=display,
                driver="codex",
                raw_service=svc,
                routing_meta=quota.obj(provider_cfg.get("codex")),
                thresholds=thresholds,
                now=current,
            ))
            seen_ids.add("codex")
        elif svc_id == "claude":
            meta = t3_instances.get("claudeAgent", {})
            if meta.get("enabled") is False:
                continue
            providers.append(build_provider_entry(
                provider_instance_id="claudeAgent",
                display_name=meta.get("displayName") or "Claude",
                driver="claudeAgent",
                raw_service=svc,
                routing_meta=quota.obj(provider_cfg.get("claudeAgent")),
                thresholds=thresholds,
                now=current,
            ))
            seen_ids.add("claudeAgent")
        elif svc_id == "antigravity" or svc_id.startswith("antigravity-"):
            t3_list = svc.get("t3Instances") or []
            if t3_list:
                for inst in t3_list:
                    inst_id = inst.get("providerInstanceId")
                    if not isinstance(inst_id, str) or inst_id in seen_ids:
                        continue
                    providers.append(build_provider_entry(
                        provider_instance_id=inst_id,
                        display_name=inst.get("displayName") or inst_id,
                        driver="antigravity",
                        raw_service=svc,
                        routing_meta=quota.obj(provider_cfg.get(inst_id)),
                        thresholds=thresholds,
                        now=current,
                    ))
                    seen_ids.add(inst_id)
            elif "antigravity" not in seen_ids:
                providers.append(build_provider_entry(
                    provider_instance_id="antigravity",
                    display_name="Antigravity",
                    driver="antigravity",
                    raw_service=svc,
                    routing_meta=quota.obj(provider_cfg.get("antigravity")),
                    thresholds=thresholds,
                    now=current,
                ))
                seen_ids.add("antigravity")

    providers.sort(key=lambda item: (item["driver"], item["priority"], item["providerInstanceId"]))
    providers_by_id = {item["providerInstanceId"]: item for item in providers}

    codex_entry = providers_by_id.get("codex")
    if codex_entry is not None:
        codex_bucket = codex_entry["buckets"]["default"]
        codex_usable = codex_bucket["availability"] not in ("exhausted", "unavailable")
        bottleneck = codex_bucket["bottleneck"]
        if codex_usable:
            reason = f"{codex_bucket['availability']} (min remaining {codex_bucket['minRemainingPercent']}%)"
        elif bottleneck is not None:
            reset_note = f", resets in {bottleneck['resetsIn']}" if bottleneck.get("resetsIn") else ""
            reason = f"{bottleneck['label']} {codex_bucket['availability']} ({bottleneck['remainingPercent']}% remaining{reset_note})"
        else:
            reason = codex_bucket["availability"]
        codex_summary = {
            "providerInstanceId": "codex",
            "tier": codex_entry.get("tier"),
            "availability": codex_bucket["availability"],
            "usable": codex_usable,
            "reason": reason,
        }
    else:
        codex_summary = {
            "providerInstanceId": "codex",
            "tier": quota.obj(provider_cfg.get("codex")).get("tier"),
            "availability": "unavailable",
            "usable": False,
            "reason": "codex quota unavailable",
        }

    recommendations = {
        "codex": codex_summary,
        "antigravity_gemini": rank_providers_for_bucket(providers, "antigravity", "gemini"),
        "antigravity_3p": rank_providers_for_bucket(providers, "antigravity", "3p"),
    }
    if config["fallbacks"]:
        recommendations["fallbacks"] = evaluate_fallbacks(config["fallbacks"], providers_by_id, t3_instances)

    return {
        "checkedAt": datetime.fromtimestamp(current, tz=timezone.utc).astimezone().isoformat(timespec="seconds"),
        "refreshed": bool(refresh),
        "thresholds": thresholds,
        "providers": providers,
        "recommendations": recommendations,
    }


TOOLS = [
    {
        "name": "get_provider_quotas",
        "description": (
            "Return current subscription rate-limit snapshots, per-bucket availability "
            "(available/tight/exhausted/stale/unavailable), reset times, and T3 providerInstanceId "
            "routing recommendations for Codex and Antigravity accounts."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "refresh": {
                    "type": "boolean",
                    "description": (
                        "When true, bypass cache TTL and force a fresh quota probe for Codex and "
                        "Antigravity accounts. Leave false for fast cache-backed lookups."
                    ),
                    "default": False,
                },
            },
            "additionalProperties": False,
        },
    },
]


def _jsonrpc_result(request_id, result):
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def _jsonrpc_error(request_id, code, message):
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}


def handle_message(message, *, report_fn=build_quota_report):
    if not isinstance(message, dict):
        return _jsonrpc_error(None, -32600, "Invalid Request")
    method = message.get("method")
    request_id = message.get("id")
    is_notification = "id" not in message

    if method == "notifications/initialized" or (isinstance(method, str) and method.startswith("notifications/")):
        return None
    if method == "initialize":
        params = quota.obj(message.get("params"))
        client_version = params.get("protocolVersion")
        protocol_version = client_version if isinstance(client_version, str) and client_version else DEFAULT_PROTOCOL_VERSION
        return _jsonrpc_result(request_id, {
            "protocolVersion": protocol_version,
            "capabilities": {"tools": {}},
            "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
        })
    if method == "ping":
        return _jsonrpc_result(request_id, {})
    if method == "tools/list":
        return _jsonrpc_result(request_id, {"tools": TOOLS})
    if method == "tools/call":
        params = quota.obj(message.get("params"))
        name = params.get("name")
        if name != "get_provider_quotas":
            return _jsonrpc_error(request_id, -32602, f"Unknown tool: {name}")
        arguments = quota.obj(params.get("arguments"))
        refresh = bool(arguments.get("refresh", False))
        try:
            report = report_fn(refresh=refresh)
        except Exception as exc:
            return _jsonrpc_result(request_id, {
                "content": [{"type": "text", "text": json.dumps({"error": str(exc)}, ensure_ascii=False)}],
                "isError": True,
            })
        return _jsonrpc_result(request_id, {
            "content": [{"type": "text", "text": json.dumps(report, ensure_ascii=False, indent=2)}],
            "isError": False,
        })
    if is_notification:
        return None
    return _jsonrpc_error(request_id, -32601, f"Method not found: {method}")


def serve_stdio(stdin=None, stdout=None, *, report_fn=build_quota_report):
    reader = sys.stdin if stdin is None else stdin
    writer = sys.stdout if stdout is None else stdout
    for line in reader:
        stripped = line.strip()
        if not stripped:
            continue
        try:
            message = json.loads(stripped)
        except ValueError:
            response = _jsonrpc_error(None, -32700, "Parse error")
        else:
            response = handle_message(message, report_fn=report_fn)
        if response is not None:
            writer.write(json.dumps(response, ensure_ascii=False, separators=(",", ":")) + "\n")
            writer.flush()


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--oneshot", action="store_true",
                        help="print get_provider_quotas JSON to stdout and exit")
    parser.add_argument("--refresh", action="store_true",
                        help="with --oneshot, force a fresh probe instead of reading cache")
    parser.add_argument("--routing-config",
                        help="path to routing.json (overrides DMS_QUOTA_ROUTING_CONFIG)")
    args = parser.parse_args()
    if args.oneshot:
        report = build_quota_report(refresh=args.refresh, routing_path=args.routing_config)
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return
    serve_stdio()


if __name__ == "__main__":
    main()
