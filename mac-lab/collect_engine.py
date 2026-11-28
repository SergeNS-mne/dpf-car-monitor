"""Collect every advertised Mode 01 data PID, then 22 slow monitor rounds.

Uses the previously verified transport; one connection, no automatic retries.
The capability journal must belong to today's verified engine session.
"""

import argparse
import asyncio
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import adapter_probe as lab

MONITOR = ("010C", "0142", "0178", "017A", "018B")


def decode_regen(data):
    """J1979 PID 8B. Numeric 0/1/2 is derived, not a raw status byte."""
    if len(data) != 7:
        raise ValueError("PID 8B requires exactly seven data bytes")
    flags, status = data[:2]
    out = {"support_flags": flags, "status_byte": status,
           "regen_code": None, "regen_state": "unknown"}
    if flags & 1:
        out["regen_in_progress"] = bool(status & 1)
        if not status & 1:
            out.update(regen_code=0, regen_state="inactive")
        elif flags & 2:
            active = bool(status & 2)
            out.update(regen_code=2 if active else 1,
                       regen_state="active" if active else "passive")
        else:
            out["regen_state"] = "regenerating_type_unknown"
    if flags & 0x10:
        out["normalized_trigger_pct"] = data[2] * 100 / 255
    if flags & 0x20:
        out["average_regen_interval_min"] = int.from_bytes(data[3:5], "big")
    if flags & 0x40:
        out["average_regen_distance_km"] = int.from_bytes(data[5:7], "big")
    return out


def plan_from_capabilities(path):
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    completed = [row for row in rows if row.get("event") == "capabilities_complete"
                 and row.get("ecu") == "7E8"]
    if len(completed) != 1 or any(row.get("event") == "error" for row in rows):
        raise ValueError("Incomplete or failed engine capability journal")
    pids = sorted(set(completed[0]["pids"]))
    if any(not isinstance(pid, int) or not 1 <= pid <= 255 for pid in pids):
        raise ValueError("Invalid supported PID")
    commands = tuple(f"01{pid:02X}" for pid in pids if pid % 0x20 != 0)
    if not set(MONITOR).issubset(commands):
        raise ValueError("Not all monitor PIDs are advertised")
    return commands


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capabilities", type=Path, required=True)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    commands = plan_from_capabilities(args.capabilities)
    setup = lab.INFO + ("ATH1", "ATSH7E0")
    monitor = MONITOR * 22
    plan = setup + commands + monitor + ("ATRV", "ATDP", "ATDPN")
    for command in plan:
        lab.safe_command(command)
    print(f"Inventory: {len(commands)} PIDs. Monitor: 22 rounds / {len(monitor)} requests.", flush=True)
    if args.dry_run:
        print("Inventory commands: " + ", ".join(commands))
        print("Monitor commands: " + ", ".join(MONITOR) + "; pause after every reply: 2.5 s")
        return
    lab.PLANS["inventory_monitor"] = plan
    original_query = lab.ELMLink.query
    sequence = 0

    async def collect_query(link, cmd):
        nonlocal sequence
        index = sequence
        sequence += 1
        if index == 0:
            for uuid, label in (
                ("00002a24-0000-1000-8000-00805f9b34fb", "model_number"),
                ("00002a27-0000-1000-8000-00805f9b34fb", "hardware_revision"),
                ("00002a28-0000-1000-8000-00805f9b34fb", "software_revision"),
                ("00002a29-0000-1000-8000-00805f9b34fb", "manufacturer_name"),
            ):
                char = link.client.services.get_characteristic(uuid)
                if char is not None and "read" in char.properties:
                    try:
                        value = await asyncio.wait_for(link.client.read_gatt_char(char), timeout=5)
                        text = bytes(value).decode("utf-8", errors="replace").strip("\x00")
                        link.journal.record("adapter_identity", field=label, value=text, raw_hex=bytes(value).hex())
                        print(f"Adapter {label}: {text}", flush=True)
                    except Exception as exc:
                        link.journal.record("adapter_identity_error", field=label, detail=str(exc))
        if index == len(setup) + len(commands):
            link.journal.record("monitor_start", rounds=22, commands=list(MONITOR))
            print("MONITOR START: 22 slow rounds", flush=True)
        if index == len(setup) + len(commands) + len(monitor):
            link.journal.record("monitor_end")
        reply = await original_query(link, cmd)
        if cmd.startswith("01"):
            payload = lab.engine_payload(reply, cmd)
            data = payload[2:]
            phase = "inventory" if index < len(setup) + len(commands) else "monitor"
            decoded = {}
            if cmd == "018B":
                decoded = decode_regen(data)
                print(f"  Standard DPF: {decoded}", flush=True)
            elif cmd in ("0105", "010F", "0142", "015C", "0178", "017A"):
                decoded = lab.decode_live(reply, cmd)
            elif cmd == "010C":
                decoded = {"rpm": int.from_bytes(data, "big") / 4}
            link.journal.record("sample", seq=index + 1, phase=phase, cmd=cmd,
                                ecu="7E8", data_hex=data.hex().upper(), decoded=decoded)
        return reply

    lab.ELMLink.query = collect_query
    sys.argv = ["adapter_probe.py", "inventory_monitor"]
    lab.main()


if __name__ == "__main__":
    main()
