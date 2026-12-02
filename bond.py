"""Keep trying to make a real encrypted bond with the band until it accepts data requests.

Each round: drop any Windows pairing, connect, ask for an encrypted pairing, then test a
data subscription. It only succeeds while the band is in pairing mode (flashing blue).
"""
import asyncio, sys, time
from bleak import BleakClient, BleakScanner
from winrt.windows.devices.bluetooth import BluetoothLEDevice

CMD_FROM_BAND = "fd4b0003-cce1-4033-93ce-002d5875f58a"

async def unpair(addr):
    d = await BluetoothLEDevice.from_bluetooth_address_async(int(addr.replace(":", ""), 16))
    if d and d.device_information.pairing.is_paired:
        await d.device_information.pairing.unpair_async()
    if d:
        d.close()

async def main(addr, wait_s):
    end, n = time.time() + wait_s, 0
    await unpair(addr)  # release the band so it can enter pairing mode
    print("Windows pairing removed; the PC is only listening now. Put the band in pairing mode.", flush=True)
    while time.time() < end:
        n += 1
        # listen only, never connect, until the band advertises (it does once it is in pairing mode)
        dev = await BleakScanner.find_device_by_address(addr, timeout=10)
        if dev is None:
            if n % 3 == 0:
                print(f"round {n}: band not advertising yet", flush=True)
            continue
        print(f"round {n}: band is advertising, bonding ...", flush=True)
        try:
            async with BleakClient(dev, timeout=15) as c:
                try:
                    await c.pair(protection_level=2)  # 2 = encryption
                except Exception as e:
                    print(f"round {n}: pair error {e!r}", flush=True)
                await c.start_notify(CMD_FROM_BAND, lambda *_: None)
                print(f"round {n}: BONDED - the band accepts data requests now", flush=True)
                await c.stop_notify(CMD_FROM_BAND)
                return 0
        except Exception as e:
            print(f"round {n}: {type(e).__name__}: {str(e)[:90]}", flush=True)
        await unpair(addr)
        await asyncio.sleep(2)
    print("gave up: band never accepted the bond (was it flashing blue?)")
    return 1

sys.exit(asyncio.run(main(sys.argv[1], float(sys.argv[2]) if len(sys.argv) > 2 else 420)))
