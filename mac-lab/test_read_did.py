"""Offline matching of a verified read request; reject wrong or negative replies."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from adapter_probe import engine_payload


class DIDTests(unittest.TestCase):
    def test_exact_positive_did(self):
        self.assertEqual(engine_payload("7E8 05 62 04 2C 12 34", "22042C"), bytes.fromhex("62042C1234"))

    def test_negative_wrong_did_and_wrong_ecu_rejected(self):
        for raw in ("7E8037F2231", "7E80562042D1234", "7E90562042C1234"):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                engine_payload(raw, "22042C")


if __name__ == "__main__":
    unittest.main(verbosity=2)
