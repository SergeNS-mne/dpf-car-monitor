"""Offline tests of standard DPF classification and advertised-only plan."""

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from collect_engine import decode_regen, plan_from_capabilities, MONITOR


class CollectionTests(unittest.TestCase):
    def test_all_regen_states_and_stale_type_bit(self):
        for status, expected in ((0, 0), (1, 1), (3, 2), (2, 0)):
            self.assertEqual(decode_regen(bytes([3, status, 0, 0, 0, 0, 0]))["regen_code"], expected)

    def test_unsupported_is_unknown_not_inactive(self):
        self.assertIsNone(decode_regen(bytes(7))["regen_code"])
        out = decode_regen(bytes([1, 1, 0, 0, 0, 0, 0]))
        self.assertEqual(out["regen_state"], "regenerating_type_unknown")
        self.assertIsNone(out["regen_code"])

    def test_actual_recorded_aftertreatment_payload(self):
        out = decode_regen(bytes.fromhex("730061027301AD"))
        self.assertEqual(out["regen_code"], 0)
        self.assertAlmostEqual(out["normalized_trigger_pct"], 38.03921568627451)
        self.assertEqual(out["average_regen_interval_min"], 627)
        self.assertEqual(out["average_regen_distance_km"], 429)

    def test_truncated_status_is_not_decoded(self):
        with self.assertRaises(ValueError):
            decode_regen(bytes(6))

    def test_plan_excludes_support_pages_and_unadvertised_pids(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "cap.jsonl"
            pids = [int(cmd[2:], 16) for cmd in MONITOR] + [0x20, 0x40, 0x80]
            path.write_text(json.dumps({"event":"capabilities_complete","ecu":"7E8","pids":pids}))
            plan = plan_from_capabilities(path)
            self.assertEqual(set(plan), set(MONITOR))
            self.assertNotIn("0902", plan)
            path.write_text(json.dumps({"event":"capabilities_complete","ecu":"7E8","pids":[0x0C]}))
            with self.assertRaises(ValueError):
                plan_from_capabilities(path)


if __name__ == "__main__":
    unittest.main(verbosity=2)
