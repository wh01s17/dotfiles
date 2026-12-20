"""Comprueba el registro de uso con un servidor de Codex simulado."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


RUNTIME = Path(__file__).resolve().parents[2] / "platform/.local/share/wh01s17"


class AgentResetsTests(unittest.TestCase):
    def collect(self, summary):
        with tempfile.TemporaryDirectory() as home:
            codex = Path(home) / "codex"
            codex.write_text("""#!/usr/bin/env python3
import json, os, sys
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    result = {}
    if request["method"] == "account/rateLimits/read":
        result["rateLimits"] = {"planType": "plus", "primary": {"usedPercent": 25, "windowDurationMins": 300}}
        result["rateLimitResetCredits"] = json.loads(os.environ["SUMMARY"])
    print(json.dumps({"id": request["id"], "result": result}), flush=True)
""")
            codex.chmod(0o755)
            output = subprocess.check_output(
                [RUNTIME / "bin/wh01s17-agent-usage-codex", "--limits-only"],
                env=dict(HOME=home, WH01S17_PATH=str(RUNTIME), PATH=f"{home}:/usr/bin",
                         CODEX_ACCESS_TOKEN="test", SUMMARY=json.dumps(summary)),
                text=True, timeout=15,
            )
        record = json.loads(output)
        self.assertEqual(record["limits"][0]["percent"], 0.25)
        return record.get("resetCredits")

    def test_count_without_details(self):
        for count in (0, 2):
            with self.subTest(count=count):
                self.assertEqual(self.collect({"availableCount": count, "credits": None}),
                                 {"available": count, "nextExpiresAt": ""})

    def test_partial_details_and_legacy_list(self):
        credits = [{"status": "redeemed", "expiresAt": 100},
                   {"status": "available", "expiresAt": 4102444800},
                   {"status": "available", "expiresAt": 4070908800}]
        for summary, count in [({"credits": credits, "availableCount": 5}, 5), ({"credits": credits}, 2)]:
            with self.subTest(count=count):
                self.assertEqual(self.collect(summary),
                                 {"available": count, "nextExpiresAt": "2099-01-01T00:00:00+00:00"})

    def test_unknown_is_not_zero(self):
        for summary in (None, {}, {"availableCount": False}, {"credits": "invalid"}):
            with self.subTest(summary=summary):
                self.assertIsNone(self.collect(summary))
