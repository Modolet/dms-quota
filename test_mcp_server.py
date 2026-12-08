"""Unit tests for the dms-quota stdio MCP server and routing evaluation."""

import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import mcp_server


class McpServerTest(unittest.TestCase):
    def _sample_services(self, now, *, us_gemini_used=10.0, jp_gemini_used=30.0, codex_used=100.0):
        return [
            {
                "id": "codex",
                "name": "Codex",
                "status": "ok",
                "message": "Subscription usage",
                "updatedAt": now - 5,
                "windows": [{"minutes": 10080, "usedPercent": codex_used, "resetsAt": now + 3600 * 10}],
            },
            {
                "id": "antigravity-jp-hash",
                "name": "jp@example.com",
                "status": "ok",
                "message": "Subscription usage",
                "updatedAt": now - 30,
                "sources": ["T3 Code (Antigravity_JP)"],
                "t3Instances": [{
                    "providerInstanceId": "antigravity",
                    "displayName": "Antigravity_JP",
                    "driver": "antigravity",
                }],
                "windows": [
                    {"minutes": 300, "usedPercent": 0.0, "resetsAt": now + 7200, "label": "gemini-5h"},
                    {"minutes": 10080, "usedPercent": jp_gemini_used, "resetsAt": now + 86400, "label": "gemini-weekly"},
                    {"minutes": 300, "usedPercent": 0.0, "resetsAt": None, "label": "3p-5h"},
                ],
            },
            {
                "id": "antigravity-us-hash",
                "name": "us@example.com",
                "status": "ok",
                "message": "Subscription usage",
                "updatedAt": now - 20,
                "sources": ["T3 Code (Antigravity_US)"],
                "t3Instances": [{
                    "providerInstanceId": "antigravity_secondary",
                    "displayName": "Antigravity_US",
                    "driver": "antigravity",
                }],
                "windows": [
                    {"minutes": 300, "usedPercent": 5.0, "resetsAt": now + 7200, "label": "gemini-5h"},
                    {"minutes": 10080, "usedPercent": us_gemini_used, "resetsAt": now + 86400, "label": "gemini-weekly"},
                    {"minutes": 300, "usedPercent": 0.0, "resetsAt": None, "label": "3p-5h"},
                ],
            },
        ]

    def _write_routing(self, directory):
        path = Path(directory) / "routing.json"
        path.write_text(json.dumps({
            "thresholds": {"exhaustedRemainingPercent": 2, "tightRemainingPercent": 20},
            "providers": {
                "codex": {"tier": "pro_20x", "priority": 1},
                "antigravity_secondary": {"tier": "ultra_20x", "priority": 1},
                "antigravity": {"tier": "pro", "priority": 2},
            },
            "fallbacks": {
                "codex_implementation": [
                    {
                        "providerInstanceId": "antigravity_secondary",
                        "model": "gemini-4-neon",
                        "bucket": "gemini",
                        "options": {"thought_level": "high"},
                    },
                    {
                        "providerInstanceId": "antigravity",
                        "model": "gemini-4-neon",
                        "bucket": "gemini",
                        "options": {"thought_level": "high"},
                    },
                    {
                        "providerInstanceId": "opencode",
                        "model": "deepseek/deepseek-v4-pro",
                    },
                ],
            },
        }))
        return path

    def test_routing_prefers_us_when_available_and_switches_to_jp_when_us_tight(self):
        now = 1_800_000_000
        with tempfile.TemporaryDirectory() as directory:
            routing = self._write_routing(directory)
            # US healthy (90% remaining) -> US preferred, Codex exhausted -> fallback picks US neon
            with patch.object(mcp_server.quota, "collect_services", return_value=self._sample_services(now)), \
                 patch.object(mcp_server, "load_t3_provider_instances", return_value={}):
                report = mcp_server.build_quota_report(routing_path=routing, now=now)

            self.assertNotIn("jp@example.com", json.dumps(report))
            self.assertNotIn("us@example.com", json.dumps(report))
            self.assertFalse(report["recommendations"]["codex"]["usable"])
            self.assertEqual(report["recommendations"]["codex"]["availability"], "exhausted")
            self.assertEqual(report["recommendations"]["antigravity_gemini"]["preferred"], "antigravity_secondary")
            self.assertEqual(
                report["recommendations"]["fallbacks"]["codex_implementation"]["recommended"]["providerInstanceId"],
                "antigravity_secondary",
            )

            # US tight (15% remaining) while JP healthy (70% remaining) -> JP preferred for gemini & fallback
            tight_services = self._sample_services(now, us_gemini_used=85.0, jp_gemini_used=30.0)
            with patch.object(mcp_server.quota, "collect_services", return_value=tight_services), \
                 patch.object(mcp_server, "load_t3_provider_instances", return_value={}):
                report = mcp_server.build_quota_report(routing_path=routing, now=now)

            self.assertEqual(report["recommendations"]["antigravity_gemini"]["preferred"], "antigravity")
            self.assertEqual(report["recommendations"]["antigravity_3p"]["preferred"], "antigravity_secondary")
            self.assertEqual(
                report["recommendations"]["fallbacks"]["codex_implementation"]["recommended"]["providerInstanceId"],
                "antigravity",
            )

    def test_inactive_with_fresh_cache_is_evaluated_from_windows(self):
        now = 1_800_000_000
        services = self._sample_services(now)
        services[2]["status"] = "inactive"
        with patch.object(mcp_server.quota, "collect_services", return_value=services), \
             patch.object(mcp_server, "load_t3_provider_instances", return_value={}):
            report = mcp_server.build_quota_report(now=now)
        by_id = {item["providerInstanceId"]: item for item in report["providers"]}
        self.assertEqual(by_id["antigravity_secondary"]["status"], "ok")
        self.assertEqual(by_id["antigravity_secondary"]["buckets"]["gemini"]["availability"], "available")

    def test_stdio_jsonrpc_lifecycle_and_tool_call(self):
        requests = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
                "name": "get_provider_quotas", "arguments": {"refresh": True},
            }},
        ]
        stdin = io.StringIO("\n".join(json.dumps(req) for req in requests) + "\n")
        stdout = io.StringIO()
        seen_refresh = []

        def fake_report(*, refresh=False):
            seen_refresh.append(refresh)
            return {"refreshed": refresh, "providers": []}

        mcp_server.serve_stdio(stdin, stdout, report_fn=fake_report)
        responses = [json.loads(line) for line in stdout.getvalue().splitlines()]
        self.assertEqual([resp["id"] for resp in responses], [1, 2, 3])
        self.assertEqual(responses[0]["result"]["protocolVersion"], "2025-03-26")
        self.assertEqual([tool["name"] for tool in responses[1]["result"]["tools"]], ["get_provider_quotas"])
        tool_payload = json.loads(responses[2]["result"]["content"][0]["text"])
        self.assertEqual(tool_payload, {"refreshed": True, "providers": []})
        self.assertEqual(seen_refresh, [True])


if __name__ == "__main__":
    unittest.main()
