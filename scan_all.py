"""List every Bluetooth LE device nearby, strongest signal first (to spot the band under any name)."""
import asyncio
from bleak import BleakScanner

async def main():
    found = await BleakScanner.discover(timeout=20, return_adv=True, scanning_mode="active")
    rows = sorted(found.values(), key=lambda x: -x[1].rssi)
    for d, a in rows:
        mfr = {k: v.hex()[:16] for k, v in (a.manufacturer_data or {}).items()}
        print(f"{a.rssi:>4} dBm  {d.address}  name={d.name or a.local_name!r:28}  services={a.service_uuids}  mfr={mfr}")
    print(f"{len(rows)} devices")

asyncio.run(main())
