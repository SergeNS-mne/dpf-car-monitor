"""Fixed, read-only ELM/OBD checks over the observed FD-IOS GATT profile.

No arbitrary command input, protocol changes, reset, firmware, or automatic retry.
Run with --dry-run to review the exact plan without Bluetooth access.
"""

import argparse
import asyncio
import re
import sys
import time
from pathlib import Path

from bleak import BleakClient, BleakScanner

# Explicitly load our trusted helper even when Python runs in isolated (-I) mode.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from adapter_inspect import Journal, TARGET

SERVICE = "000018f0-0000-1000-8000-00805f9b34fb"
RX = "00002af0-0000-1000-8000-00805f9b34fb"
TX = "00002af1-0000-1000-8000-00805f9b34fb"
ALLOWED_AT = frozenset({
    "ATI", "AT@1", "ATRV", "ATDP", "ATDPN", "ATE0", "ATS0", "ATL0", "ATH0", "ATH1",
    "ATAR", "ATFCSM0", "ATFCSM1",
})
INFO = ("ATE0", "ATS0", "ATI", "AT@1", "ATRV", "ATDP", "ATDPN")
PLANS = {
    "info": INFO,
    "rpm": INFO + ("ATH1", "010C", "010C", "010C", "ATDP", "ATDPN"),
    "engine": INFO + ("ATH1", "ATSH7E0", "010C", "010C", "010C", "ATDP", "ATDPN"),
    "capabilities": INFO + ("ATH1", "ATSH7E0", "0100"),
    "live": INFO + ("ATH1", "ATSH7E0", "010C", "0105", "010F", "0142", "015C", "0178", "017A", "018B"),
}


def safe_command(raw):
    """Same allowed services/formats as ProbeCore.CommandSafety; ASCII hex only."""
    cmd = "".join(raw.upper().split())
    allowed = cmd in ALLOWED_AT
    if cmd.startswith("ATSH"):
        allowed = bool(re.fullmatch(r"ATSH(?:[0-9A-F]{3}|[0-9A-F]{6}|[0-9A-F]{8})", cmd))
    elif cmd.startswith(("ATCRA", "ATFCSH")):
        allowed = bool(re.fullmatch(r"(?:ATCRA|ATFCSH)[0-9A-F]{3}", cmd))
    elif cmd.startswith("ATFCSD"):
        allowed = bool(re.fullmatch(r"ATFCSD(?:[0-9A-F]{2}){1,5}", cmd))
    elif not cmd.startswith("AT") and re.fullmatch(r"[0-9A-F]+", cmd):
        allowed = (
            cmd in ("03", "07", "0A")
            or (len(cmd) == 6 and cmd.startswith("1902"))
            or (cmd.startswith("01") and len(cmd) in (4, 5))
            or (cmd.startswith("09") and len(cmd) == 4)
            or (cmd.startswith("22") and len(cmd) >= 6 and (len(cmd) - 2) % 4 == 0)
        )
    if not allowed:
        raise ValueError(f"Command rejected: {cmd!r}")
    return cmd


class PromptBuffer:
    def __init__(self):
        self.data = bytearray()

    def feed(self, chunk):
        self.data.extend(bytes(chunk).replace(b"\x00", b""))
        if len(self.data) > 8192:
            raise ValueError("ELM receive buffer exceeded 8192 bytes")
        frames = []
        while b">" in self.data:
            index = self.data.index(b">")
            frames.append(bytes(self.data[:index]).decode("ascii", errors="strict"))
            del self.data[:index + 1]
        return frames


def reply_lines(raw, cmd):
    return [
        line.strip()
        for line in raw.replace("\r", "\n").split("\n")
        if line.strip() and "".join(line.upper().split()) != cmd
    ]


def decode_rpm(raw):
    results = []
    for line in reply_lines(raw, "010C"):
        value = "".join(line.upper().split())
        if value == "SEARCHING...":
            continue
        ecu = None
        if re.fullmatch(r"[0-9A-F]{3}04410C[0-9A-F]{4}", value):
            ecu, value = value[:3], value[5:]
        elif re.fullmatch(r"[0-9A-F]{8}04410C[0-9A-F]{4}", value):
            ecu, value = value[:8], value[10:]
        if not re.fullmatch(r"410C[0-9A-F]{4}", value):
            raise ValueError(f"Unexpected RPM response/framing: {line!r}")
        results.append({"ecu": ecu, "rpm": int(value[4:], 16) / 4})
    if len(results) != 1:
        raise ValueError(f"Expected one RPM response; got {len(results)}. No ECU guessing.")
    return results[0]


def engine_payload(raw, cmd):
    """Reassemble bounded ISO-TP frames from exactly one responder, 7E8."""
    lines = [line for line in reply_lines(raw, cmd) if line.upper() != "SEARCHING..."]
    frames = []
    for line in lines:
        value = "".join(line.upper().split())
        if not value.startswith("7E8") or not re.fullmatch(r"[0-9A-F]+", value):
            raise ValueError("Expected engine response header 7E8")
        frame = bytes.fromhex(value[3:])
        if not 2 <= len(frame) <= 8:
            raise ValueError("Invalid CAN frame size")
        frames.append(frame)
    if not frames:
        raise ValueError("Empty engine response")
    first = frames[0]
    if first[0] >> 4 == 0:
        length = first[0]
        if not 1 <= length <= 7 or len(first) < length + 1 or len(frames) != 1:
            raise ValueError("Invalid or multiple single-frame replies")
        payload = first[1:1 + length]
    elif first[0] >> 4 == 1:
        length = ((first[0] & 15) << 8) | first[1]
        if not 8 <= length <= 256 or len(first) != 8:
            raise ValueError("Invalid first ISO-TP frame")
        data = bytearray(first[2:])
        for index, frame in enumerate(frames[1:], 1):
            if len(data) >= length or frame[0] != (0x20 | (index % 16)):
                raise ValueError("Extra, missing, or out-of-order ISO-TP frame")
            remaining = length - len(data)
            if remaining > 7 and len(frame) != 8:
                raise ValueError("Short non-final ISO-TP frame")
            data.extend(frame[1:])
        if len(data) < length:
            raise ValueError("Truncated ISO-TP response")
        payload = bytes(data[:length])
    else:
        raise ValueError("Unsupported ISO-TP frame type")
    normalized = safe_command(cmd)
    if normalized.startswith("01") and len(normalized) == 5:
        normalized = normalized[:-1]
    request = bytes.fromhex(normalized)
    if request[0] not in (0x01, 0x09, 0x22):
        raise ValueError("Only allowed read services can be decoded")
    expected = bytes([request[0] + 0x40]) + request[1:]
    if not payload.startswith(expected):
        raise ValueError("Wrong response service or PID")
    return payload


def engine_data(raw, cmd, data_size):
    payload = engine_payload(raw, cmd)
    if len(payload) != 2 + data_size:
        raise ValueError("Unexpected response payload length")
    return payload[2:]



def support_page(raw, base):
    if base not in range(0, 0x100, 0x20):
        raise ValueError("Unsupported bitmap page")
    mask = int.from_bytes(engine_data(raw, f"01{base:02X}", 4), "big")
    pids = [
        base + index + 1 for index in range(32)
        if mask & (1 << (31 - index)) and base + index + 1 <= 0xFF
    ]
    continuation = bool(mask & 1)
    if base == 0xE0 and continuation:
        raise ValueError("Continuation beyond one-byte PID space")
    return {"ecu": "7E8", "base": base, "mask": f"{mask:08X}",
            "pids": pids, "continuation": continuation}


async def read_capabilities(link, journal, first_reply):
    raw = first_reply
    all_pids = []
    for base in range(0, 0x100, 0x20):
        page = support_page(raw, base)
        journal.record("supported_page", **page)
        all_pids.extend(page["pids"])
        print(f"  Page {base:02X}: {page['mask']}; supported: "
              + ", ".join(f"{pid:02X}" for pid in page["pids"]), flush=True)
        if not page["continuation"]:
            journal.record("capabilities_complete", ecu="7E8", pids=all_pids)
            return all_pids
        await asyncio.sleep(2.5)
        raw = await link.query(f"01{base + 0x20:02X}")


def validate_live_support(path):
    import json
    if path is None:
        raise ValueError("live requires a completed --capabilities journal")
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    completed = [row for row in rows if row.get("event") == "capabilities_complete"
                 and row.get("ecu") == "7E8"]
    if len(completed) != 1 or any(row.get("event") == "error" for row in rows):
        raise ValueError("Capability journal is incomplete or failed")
    supported = set(completed[0]["pids"])
    requested = {int(cmd[2:], 16) for cmd in PLANS["live"] if cmd.startswith("01")}
    if requested - supported:
        raise ValueError("Some live PIDs were not advertised as supported")


def decode_live(raw, cmd):
    if cmd in ("0105", "010F", "015C"):
        value = engine_data(raw, cmd, 1)[0] - 40
        return {"temperature_c": value}
    if cmd == "0142":
        return {"voltage_v": int.from_bytes(engine_data(raw, cmd, 2), "big") / 1000}
    if cmd == "0178":
        data = engine_data(raw, cmd, 9)
        return {"support_flags": data[0], "egt_c": {
            str(index + 1): round(int.from_bytes(data[1 + 2*index:3 + 2*index], "big") / 10 - 40, 1)
            for index in range(4) if data[0] & (1 << index)
        }}
    if cmd == "017A":
        data = engine_data(raw, cmd, 7)
        values = {"support_flags": data[0]}
        for bit, label in enumerate(("delta_kpa", "inlet_kpa", "outlet_kpa")):
            if data[0] & (1 << bit):
                values[label] = int.from_bytes(data[1 + 2*bit:3 + 2*bit], "big", signed=(bit == 0)) / 100
        return values
    if cmd == "018B":
        data = engine_payload(raw, cmd)[2:]
        return {"data_hex": data.hex().upper(), "interpretation": "unverified"}
    raise ValueError("No decoder for requested command")


class ELMLink:
    def __init__(self, client, tx, journal):
        self.client, self.tx, self.journal = client, tx, journal
        self.buffer = PromptBuffer()
        self.pending = None
        self.failed = False

    def disconnected(self):
        self.failed = True
        if self.pending is not None and not self.pending.done():
            self.pending.set_exception(ConnectionError("BLE disconnected during command"))

    def receive(self, _characteristic, chunk):
        self.journal.record("rx", hex=bytes(chunk).hex())
        try:
            for frame in self.buffer.feed(chunk):
                if self.pending is not None and not self.pending.done():
                    self.pending.set_result(frame)
                elif frame.strip():
                    raise ValueError("Unsolicited ELM frame; stopping to avoid misattribution")
        except Exception as exc:
            self.failed = True
            self.journal.record("rx_error", detail=str(exc))
            if self.pending is not None and not self.pending.done():
                self.pending.set_exception(exc)

    async def query(self, raw_cmd):
        cmd = safe_command(raw_cmd)
        if self.failed or self.pending is not None or self.buffer.data.strip():
            raise RuntimeError("ELM stream not ready; refusing to send")
        self.buffer.data.clear()
        self.pending = asyncio.get_running_loop().create_future()
        future = self.pending
        started = time.monotonic()
        self.journal.record("tx", cmd=cmd)
        try:
            await asyncio.wait_for(
                self.client.write_gatt_char(self.tx, (cmd + "\r").encode("ascii"), response=True),
                timeout=5,
            )
            result = await asyncio.wait_for(future, timeout=12)
            lines = reply_lines(result, cmd)
            if not lines or any(
                marker in " ".join(lines).upper()
                for marker in ("?", "NO DATA", "STOPPED", "UNABLE TO CONNECT", "ERROR", "BUFFER FULL")
            ):
                raise ValueError(f"Adapter/ECU rejected {cmd}: {lines!r}")
            self.journal.record(
                "reply", cmd=cmd, raw=result, latency_ms=(time.monotonic() - started) * 1000,
            )
            print(f"{cmd} -> {' | '.join(lines)}", flush=True)
            return result
        except BaseException:
            self.failed = True
            if not future.done():
                future.cancel()
            elif not future.cancelled():
                future.exception()  # Retrieve a disconnect error even if the GATT write failed first.
            raise
        finally:
            self.pending = None


async def probe(stage, journal):
    journal.record("plan", stage=stage, commands=list(PLANS[stage]), retries=0)
    found = await asyncio.wait_for(
        BleakScanner.discover(timeout=8, return_adv=True), timeout=12,
    )
    candidates = [
        (device, adv) for device, adv in found.values()
        if TARGET in (device.name, adv.local_name)
    ]
    journal.record("scan_end", total=len(found), candidates=len(candidates))
    if len(candidates) != 1:
        raise RuntimeError(f"Expected one {TARGET}; found {len(candidates)}. Stopping.")
    device, adv = candidates[0]
    journal.record("target", name=device.name, identifier=device.address, rssi=adv.rssi)
    link = None

    def disconnected(_client):
        journal.record("ble_disconnected")
        if link is not None:
            link.disconnected()

    client = BleakClient(device, disconnected_callback=disconnected, timeout=15)
    try:
        journal.record("connect_start")
        started = time.monotonic()
        await asyncio.wait_for(client.connect(), timeout=20)
        journal.record("connected", elapsed_s=time.monotonic() - started)
        service = client.services.get_service(SERVICE)
        if service is None:
            raise RuntimeError("Observed service 18F0 missing; refusing fallback")
        rx, tx = service.get_characteristic(RX), service.get_characteristic(TX)
        if rx is None or tx is None or "notify" not in rx.properties or "write" not in tx.properties:
            raise RuntimeError("Observed notify/write profile changed; refusing fallback")
        link = ELMLink(client, tx, journal)
        await asyncio.wait_for(client.start_notify(rx, link.receive), timeout=8)
        journal.record("notifications_enabled", service=SERVICE, rx=RX, tx=TX)
        for cmd in PLANS[stage]:
            reply = await link.query(cmd)
            if cmd == "010C":
                decoded = decode_rpm(reply)
                if stage in ("engine", "live") and decoded["ecu"] != "7E8":
                    raise ValueError("Expected engine responder 7E8")
                journal.record("rpm", **decoded)
                print(f"  Decoded: {decoded['rpm']} rpm; responder: {decoded['ecu']}", flush=True)
            if stage == "live" and cmd in ("0105", "010F", "0142", "015C", "0178", "017A", "018B"):
                decoded = decode_live(reply, cmd)
                journal.record("live_value", cmd=cmd, ecu="7E8", **decoded)
                print(f"  Values: {decoded}", flush=True)
            if stage == "capabilities" and cmd == "0100":
                await read_capabilities(link, journal, reply)
            await asyncio.sleep(2.5)
        journal.record("probe_complete", stage=stage)
        print("Probe complete; disconnecting.", flush=True)
    finally:
        journal.record("disconnect_requested")
        await asyncio.wait_for(client.disconnect(), timeout=8)
        journal.record("disconnect_complete", is_connected=client.is_connected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=PLANS)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--capabilities", type=Path, help="Completed local capability journal required by live")
    args = parser.parse_args()
    if args.stage == "live":
        validate_live_support(args.capabilities)
    for cmd in PLANS[args.stage]:
        safe_command(cmd)
    if args.dry_run:
        print("No Bluetooth access. Exact commands:", ", ".join(PLANS[args.stage]))
        return
    journal = Journal("adapter_probe")
    print(f"Local journal: {journal.path}", flush=True)
    try:
        asyncio.run(probe(args.stage, journal))
    except (Exception, KeyboardInterrupt) as exc:
        journal.record("error", kind=type(exc).__name__, detail=str(exc))
        print(f"STOP: {type(exc).__name__}: {exc}", flush=True)
        raise SystemExit(1)
    finally:
        journal.close()


if __name__ == "__main__":
    main()
