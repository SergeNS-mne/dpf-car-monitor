"""Offline ISO-TP and supported-live-PID checks; no vehicle I/O."""

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from adapter_probe import PLANS, decode_live, engine_payload, validate_live_support


class MultiframeTests(unittest.TestCase):
    def test_egt_reassembly_and_scaling(self):
        raw = "7E8 10 0B 41 78 0F 05 DC 06\r7E8 21 40 06 A4 07 08 00 00"
        value = decode_live(raw, "0178")
        self.assertEqual(value["egt_c"], {"1":110.0, "2":120.0, "3":130.0, "4":140.0})

    def test_incomplete_or_wrong_sequence_or_wrong_responder_stop(self):
        first = "7E8 10 0B 41 78 0F 05 DC 06"
        for raw in (first, first + "\r7E8 22 40 06 A4 07 08 00 00",
                    first + "\r7E9 21 40 06 A4 07 08 00 00"):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                engine_payload(raw, "0178")

    def test_dpf_signed_pressure_and_support_bits(self):
        raw = "7E8 10 09 41 7A 01 FF 9C 00\r7E8 21 00 00 00 00 00 00 00"
        self.assertEqual(decode_live(raw, "017A"), {"support_flags":1,"delta_kpa":-1.0})

    def test_unverified_aftertreatment_is_raw_only(self):
        raw = "7E8 10 09 41 8B 01 02 03 04\r7E8 21 05 06 07 00 00 00 00"
        self.assertEqual(decode_live(raw, "018B"), {"data_hex":"01020304050607","interpretation":"unverified"})

    def test_live_requires_actual_supported_pids(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "capabilities.jsonl"
            path.write_text(json.dumps({"event":"capabilities_complete","ecu":"7E8","pids":[0x0C]}))
            with self.assertRaises(ValueError):
                validate_live_support(path)
            pids = [int(cmd[2:], 16) for cmd in PLANS["live"] if cmd.startswith("01")]
            path.write_text(json.dumps({"event":"capabilities_complete","ecu":"7E8","pids":pids}))
            validate_live_support(path)


if __name__ == "__main__":
    unittest.main(verbosity=2)
