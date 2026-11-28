"""Общие примеры белого списка (shared/command_safety_cases.json) — те же, что проверяет Swift ProbeCore.

Запуск: .venv/bin/python -I test_shared_safety_cases.py
"""
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import adapter_probe as lab  # noqa: E402

CASES = json.loads((HERE.parent / "shared" / "command_safety_cases.json").read_text(encoding="utf-8"))


class SharedSafetyCases(unittest.TestCase):
    def test_allowed(self):
        self.assertGreater(len(CASES["allowed"]), 10)
        for cmd in CASES["allowed"]:
            with self.subTest(cmd=cmd):
                lab.safe_command(cmd)

    def test_rejected(self):
        self.assertGreater(len(CASES["rejected"]), 10)
        for cmd in CASES["rejected"]:
            with self.subTest(cmd=cmd):
                with self.assertRaises(ValueError):
                    lab.safe_command(cmd)


if __name__ == "__main__":
    unittest.main()
