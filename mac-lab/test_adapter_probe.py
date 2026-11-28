"""Offline safety/transport tests. No Bluetooth scanning or connection."""

import asyncio
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from adapter_probe import ELMLink, PromptBuffer, decode_rpm, safe_command


class JournalStub:
    def record(self, *_args, **_kwargs):
        pass


class SafetyTests(unittest.TestCase):
    def test_command_whitelist(self):
        for cmd in ("ATI", "at sh 7e0", "010C", "010C1", "0902", "22F190", "2200010002"):
            self.assertEqual(safe_command(cmd), "".join(cmd.upper().split()))
        for cmd in ("", "ATZ", "ATD", "ATSP0", "ATWS", "STI", "04", "14000000", "1003",
                    "2701", "2EF19000", "31010001", "2F0001", "010C\rATZ", "22FFFF0"):
            with self.subTest(cmd=cmd), self.assertRaises(ValueError):
                safe_command(cmd)

    def test_fragmented_prompts_and_nuls(self):
        buffer = PromptBuffer()
        self.assertEqual(buffer.feed(b"\x0041 0C 0C"), [])
        self.assertEqual(buffer.feed(b" 80\r"), [])
        self.assertEqual(buffer.feed(b">OK\r>"), ["41 0C 0C 80\r", "OK\r"])
        self.assertFalse(buffer.data)

    def test_buffer_overflow(self):
        with self.assertRaises(ValueError):
            PromptBuffer().feed(b"X" * 8193)

    def test_rpm_addresses_and_echo(self):
        self.assertEqual(decode_rpm("010C\r7E8 04 41 0C 0C 80\r"), {"ecu": "7E8", "rpm": 800})
        self.assertEqual(decode_rpm("18 DA F1 10 04 41 0C 0C 80"), {"ecu": "18DAF110", "rpm": 800})
        self.assertEqual(decode_rpm("SEARCHING...\r410C0C80"), {"ecu": None, "rpm": 800})

    def test_wrong_or_multiple_replies_stop(self):
        for raw in ("NO DATA", "410D80", "7F0111", "00410C0C80", "",
                    "7E804410C0C80\r7E904410C0C80"):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                decode_rpm(raw)


class TransportTests(unittest.IsolatedAsyncioTestCase):
    async def test_split_notifications(self):
        class Client:
            async def write_gatt_char(_self, _tx, data, response):
                self.assertEqual(data, b"ATI\r")
                self.assertTrue(response)
                link.receive(None, b"ELM")
                link.receive(None, b"327\r>")
        link = ELMLink(Client(), object(), JournalStub())
        self.assertEqual(await link.query("ATI"), "ELM327\r")

    async def test_disconnect_and_unknown_command_never_retry(self):
        writes = []
        class Client:
            async def write_gatt_char(_self, _tx, data, response):
                writes.append(data)
                link.disconnected()
        link = ELMLink(Client(), object(), JournalStub())
        with self.assertRaises(ValueError):
            await link.query("ATZ")
        self.assertFalse(writes)
        with self.assertRaises(ConnectionError):
            await link.query("ATI")
        with self.assertRaises(RuntimeError):
            await link.query("ATI")
        self.assertEqual(writes, [b"ATI\r"])

    async def test_concurrent_query_is_rejected(self):
        class Client:
            async def write_gatt_char(_self, _tx, data, response):
                with self.assertRaises(RuntimeError):
                    await link.query("ATRV")
                link.receive(None, b"ELM327\r>")
        link = ELMLink(Client(), object(), JournalStub())
        await link.query("ATI")

    async def test_timeout_stops_future_writes(self):
        class Client:
            async def write_gatt_char(_self, _tx, data, response):
                raise TimeoutError("simulated GATT timeout")
        link = ELMLink(Client(), object(), JournalStub())
        with self.assertRaises(TimeoutError):
            await link.query("ATI")
        with self.assertRaises(RuntimeError):
            await link.query("ATI")


if __name__ == "__main__":
    unittest.main(verbosity=2)
