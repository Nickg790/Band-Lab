"""Show how Windows has paired the band (is it bonded, at what protection level)."""
import asyncio, sys
from winrt.windows.devices.bluetooth import BluetoothLEDevice
async def main(addr):
    dev = await BluetoothLEDevice.from_bluetooth_address_async(int(addr.replace(":", ""), 16))
    if dev is None:
        print("Windows doesn't know this device"); return
    p = dev.device_information.pairing
    print("name:", dev.name, "| connection:", dev.connection_status, "| paired:", p.is_paired,
          "| can pair:", p.can_pair, "| protection level:", p.protection_level)
asyncio.run(main(sys.argv[1]))
