"""Проверка доступа к Bluetooth на Mac: короткое сканирование BLE, только приём рекламы, ничего не отправляет."""
import asyncio

from bleak import BleakScanner

KEYS = ("vlink", "vgate", "obd")


async def main() -> None:
    devices = await BleakScanner.discover(timeout=6.0)
    print(f"Bluetooth работает. Найдено BLE-устройств: {len(devices)}")
    for d in devices:
        name = d.name or ""
        if any(k in name.lower() for k in KEYS):
            print(f"  похоже на адаптер: {name}")


asyncio.run(main())
