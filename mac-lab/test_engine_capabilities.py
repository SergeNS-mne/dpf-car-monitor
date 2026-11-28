"""Offline tests of engine addressing and conditional PID bitmap pagination."""

import sys
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from adapter_probe import engine_data, read_capabilities, support_page


class Journal:
    def __init__(self):
        self.events = []

    def record(self, event, **fields):
        self.events.append((event, fields))


class BitmapTests(unittest.TestCase):
    def test_bit_order_and_page_offset(self):
        page = support_page("7E8 06 41 00 80 00 00 01", 0)
        self.assertEqual(page["pids"], [1, 0x20])
        self.assertTrue(page["continuation"])
        page = support_page("7E806412080000000", 0x20)
        self.assertEqual(page["pids"], [0x21])
        self.assertFalse(page["continuation"])

    def test_padding_and_exact_payload_length(self):
        self.assertEqual(engine_data("7E8 06 41 00 80 00 00 00 00", "0100", 4), bytes.fromhex("80000000"))

    def test_wrong_source_pid_truncation_and_multiple_ecus_stop(self):
        for raw in ("7E906410080000000", "7E806412080000000", "7E805410080000000",
                    "7E8064100800000", "7E806410080000000\r7EE06410080000000"):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                support_page(raw, 0)

    def test_pid_boundary_is_bounded(self):
        self.assertEqual(support_page("7E80641E000000002", 0xE0)["pids"], [0xFF])
        with self.assertRaises(ValueError):
            support_page("7E80641E000000001", 0xE0)


class PaginationTests(unittest.IsolatedAsyncioTestCase):
    async def test_no_continuation_means_no_additional_request(self):
        link = type("Link", (), {"query": AsyncMock()})()
        journal = Journal()
        await read_capabilities(link, journal, "7E806410080000000")
        link.query.assert_not_awaited()
        self.assertEqual(journal.events[-1], ("capabilities_complete", {"ecu": "7E8", "pids": [1]}))

    async def test_only_advertised_next_page_is_requested(self):
        link = type("Link", (), {"query": AsyncMock(return_value="7E806412080000000")})()
        journal = Journal()
        with patch("adapter_probe.asyncio.sleep", new_callable=AsyncMock):
            await read_capabilities(link, journal, "7E806410000000001")
        link.query.assert_awaited_once_with("0120")
        self.assertEqual(journal.events[-1][1]["pids"], [0x20, 0x21])


if __name__ == "__main__":
    unittest.main(verbosity=2)
