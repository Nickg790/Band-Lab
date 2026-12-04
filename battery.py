"""Read the band's battery over standard Bluetooth services (works without the WHOOP bond)."""
import asyncio, os, sys
from bleak import BleakClient

ADDR = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("BAND_ADDRESS", "")
BATTERY_LEVEL = "00002a19-0000-1000-8000-00805f9b34fb"

async def main():
    async with BleakClient(ADDR, timeout=20) as c:
        svcs = [s.uuid for s in c.services]
        print("services:", svcs)
        try:
            v = await c.read_gatt_char(BATTERY_LEVEL)
            print(f"BATTERY: {v[0]}%")
        except Exception as e:
            print("standard battery read failed:", type(e).__name__, str(e)[:100])
            for s in c.services:
                for ch in s.characteristics:
                    if "read" in ch.properties and s.uuid.startswith("0000"):
                        try:
                            print(" ", s.uuid[4:8], ch.uuid[4:8], (await c.read_gatt_char(ch)).hex())
                        except Exception as e2:
                            print(" ", s.uuid[4:8], ch.uuid[4:8], "denied:", str(e2)[:50])

asyncio.run(main())
