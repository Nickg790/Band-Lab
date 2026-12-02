"""Re-pair the band with Windows using an encrypted bond (the band refuses data without one).

1. removes the existing Windows pairing for the address
2. waits for the band to be in pairing mode (flashing blue) and pairs with encryption, auto-accepting
"""
import asyncio, sys, time
from winrt.windows.devices.bluetooth import BluetoothLEDevice
from winrt.windows.devices.enumeration import DevicePairingKinds, DevicePairingProtectionLevel

KINDS = DevicePairingKinds.CONFIRM_ONLY | DevicePairingKinds.CONFIRM_PIN_MATCH | DevicePairingKinds.PROVIDE_PIN | DevicePairingKinds.DISPLAY_PIN

async def get(addr):
    return await BluetoothLEDevice.from_bluetooth_address_async(int(addr.replace(":", ""), 16))

async def main(addr, wait_s):
    dev = await get(addr)
    if dev and dev.device_information.pairing.is_paired:
        r = await dev.device_information.pairing.unpair_async()
        print("removed old Windows pairing:", r.status, flush=True)
        dev.close()
        await asyncio.sleep(2)
    end = time.time() + wait_s
    attempt = 0
    while time.time() < end:
        attempt += 1
        dev = await get(addr)
        if dev is None:
            print(f"attempt {attempt}: band not reachable yet", flush=True)
            await asyncio.sleep(4); continue
        custom = dev.device_information.pairing.custom
        def on_req(sender, args):
            print("  pairing request kind:", args.pairing_kind, "pin:", args.pin, flush=True)
            args.accept()
        tok = custom.add_pairing_requested(on_req)
        for level in (DevicePairingProtectionLevel.ENCRYPTION_AND_AUTHENTICATION, DevicePairingProtectionLevel.ENCRYPTION):
            res = await custom.pair_async(KINDS, level)
            print(f"attempt {attempt}: pair at level {level}: status {res.status}, got level {res.protection_level_used}", flush=True)
            if res.status in (0, 3):  # PAIRED / ALREADY_PAIRED
                custom.remove_pairing_requested(tok)
                print("PAIRED with encryption", flush=True)
                return 0
        custom.remove_pairing_requested(tok)
        dev.close()
        await asyncio.sleep(4)
    print("gave up: put the band in pairing mode (flashing blue) and run again")
    return 1

sys.exit(asyncio.run(main(sys.argv[1], float(sys.argv[2]) if len(sys.argv) > 2 else 300)))
