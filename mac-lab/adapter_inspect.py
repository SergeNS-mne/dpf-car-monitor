"""One bounded BLE connection; enumerate GATT without ELM/OBD writes."""

import asyncio
import json
import os
import time
from datetime import datetime, timezone
from pathlib import Path

from bleak import BleakClient, BleakScanner

ROOT = Path(__file__).resolve().parents[1]
TARGET = "vLinker FD-IOS"


class Journal:
    def __init__(self, label: str):
        folder = ROOT / "captures"
        folder.mkdir(mode=0o700, exist_ok=True)
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S_%fZ")
        self.path = folder / f"{label}_{stamp}.jsonl"
        self.stream = os.fdopen(
            os.open(self.path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w"
        )

    def record(self, event: str, **fields):
        row = {
            "ts": datetime.now(timezone.utc).isoformat(),
            "mono": time.monotonic(),
            "event": event,
            **fields,
        }
        self.stream.write(json.dumps(row, ensure_ascii=False) + "\n")
        self.stream.flush()

    def close(self):
        self.stream.close()


async def inspect(journal: Journal):
    journal.record("scan_start", duration_s=8, target=TARGET)
    found = await asyncio.wait_for(
        BleakScanner.discover(timeout=8, return_adv=True), timeout=12
    )
    candidates = [
        (device, adv)
        for device, adv in found.values()
        if TARGET in (device.name, adv.local_name)
    ]
    journal.record("scan_end", total=len(found), candidates=len(candidates))
    if len(candidates) != 1:
        raise RuntimeError(f"Expected one {TARGET}; found {len(candidates)}. Stopping.")
    device, adv = candidates[0]
    journal.record(
        "target", name=device.name, local_name=adv.local_name,
        identifier=device.address, rssi=adv.rssi,
        advertised_services=adv.service_uuids,
    )
    print(f"Target: {TARGET}; RSSI: {adv.rssi} dBm", flush=True)

    def disconnected(_client):
        journal.record("ble_disconnected")

    client = BleakClient(device, disconnected_callback=disconnected, timeout=15)
    try:
        journal.record("connect_start")
        started = time.monotonic()
        await asyncio.wait_for(client.connect(), timeout=20)
        journal.record(
            "connected", elapsed_s=time.monotonic() - started,
            is_connected=client.is_connected,
        )
        count = 0
        for service in client.services:
            journal.record("service", uuid=service.uuid, handle=service.handle)
            print(f"Service: {service.uuid}", flush=True)
            for characteristic in service.characteristics:
                count += 1
                journal.record(
                    "characteristic", service=service.uuid,
                    uuid=characteristic.uuid, handle=characteristic.handle,
                    properties=characteristic.properties,
                    descriptors=[
                        {"uuid": descriptor.uuid, "handle": descriptor.handle}
                        for descriptor in characteristic.descriptors
                    ],
                )
                print(
                    f"  {characteristic.uuid}: {', '.join(characteristic.properties)}",
                    flush=True,
                )
        journal.record("inspection_complete", characteristics=count, elm_writes=0)
        print(f"GATT inspection complete: {count} characteristics; no ELM writes.", flush=True)
    finally:
        journal.record("disconnect_requested")
        await asyncio.wait_for(client.disconnect(), timeout=8)
        journal.record("disconnect_complete", is_connected=client.is_connected)


def main():
    journal = Journal("adapter_gatt")
    print(f"Local journal: {journal.path}", flush=True)
    try:
        asyncio.run(inspect(journal))
    except (Exception, KeyboardInterrupt) as exc:
        journal.record("error", kind=type(exc).__name__, detail=str(exc))
        print(f"STOP: {type(exc).__name__}: {exc}", flush=True)
        raise SystemExit(1)
    finally:
        journal.close()


if __name__ == "__main__":
    main()
