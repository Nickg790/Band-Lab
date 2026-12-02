"""Read-only probe for a WHOOP 5.0 / MG band over Bluetooth LE.

Only sends read commands (hello, version, battery, clock, data range, live HR on/off, and a
history *peek* that is never acknowledged, so the band keeps every page for whoever syncs next).
Nothing here can trim, erase, update or lock the band: every outgoing command is checked
against SAFE_COMMANDS before it is written.

Before running: turn Bluetooth OFF on your iPhone (the band talks to one device at a time).

  python probe.py scan            list nearby WHOOP bands
  python probe.py info            version, battery, clock, how much history is stored
  python probe.py live --seconds 30   live heart rate + beat-to-beat (R-R) intervals
  python probe.py peek --seconds 20   pull history without acknowledging it, then summarise
"""
from __future__ import annotations

import argparse
import asyncio
import collections
import datetime as dt
import json
import os
import sys
import time

from bleak import BleakClient, BleakScanner

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "vendor"))
from whoop5.decode import decode_frame  # noqa: E402
from whoop5.framing import FrameError, Reassembler, build_command  # noqa: E402

SERVICE = "fd4b0001-cce1-4033-93ce-002d5875f58a"
TO_BAND = "fd4b0002-cce1-4033-93ce-002d5875f58a"
NOTIFY = ["fd4b0003-cce1-4033-93ce-002d5875f58a",   # command responses
          "fd4b0004-cce1-4033-93ce-002d5875f58a",   # events
          "fd4b0005-cce1-4033-93ce-002d5875f58a"]   # data (live + history)

TOGGLE_REALTIME_HR, REPORT_VERSION_INFO, ABORT_HISTORY, SEND_HISTORY = 3, 7, 20, 22
GET_BATTERY, GET_DATA_RANGE, GET_HELLO, GET_CLOCK = 26, 34, 145, 147
SAFE_COMMANDS = {TOGGLE_REALTIME_HR, REPORT_VERSION_INFO, ABORT_HISTORY, SEND_HISTORY,
                 GET_BATTERY, GET_DATA_RANGE, GET_HELLO, GET_CLOCK}

DATA_DIR = os.path.join(HERE, "data")


def ts(t: int | None) -> str:
    return dt.datetime.fromtimestamp(t).strftime("%Y-%m-%d %H:%M:%S") if t else "-"


class Band:
    def __init__(self, client: BleakClient, log_path: str):
        self.c, self.seq = client, 0
        self.streams = {u: Reassembler() for u in NOTIFY}
        self.replies: list[dict] = []
        self.live: list[dict] = []
        self.records: list[dict] = []
        self.meta: list[dict] = []
        self.events: list[dict] = []
        self.bad = 0
        self.log = open(log_path, "a")

    def on_notify(self, uuid: str, data: bytearray) -> None:
        for raw in self.streams[uuid].feed(bytes(data)):
            self.log.write(json.dumps({"t": time.time(), "hex": raw.hex()}) + "\n")
            try:
                d = decode_frame(raw)
            except FrameError:
                self.bad += 1
                continue
            p = d.get("packet")
            if p == "COMMAND_RESPONSE":
                self.replies.append(d)
            elif p == "REALTIME_DATA":
                self.live.append(d)
                rr = ",".join(str(x) for x in d.get("rr_ms") or [])
                print(f"  {ts(d.get('unix_s'))}  HR {d.get('heart_rate'):>3} bpm   R-R ms [{rr}]", flush=True)
            elif p in ("HISTORICAL_DATA", "REALTIME_RAW_DATA"):
                self.records.append(d)
            elif p == "METADATA":
                self.meta.append(d)
            elif p == "EVENT":
                self.events.append(d)

    async def send(self, command: int, args: bytes = b"") -> None:
        if command not in SAFE_COMMANDS:
            raise RuntimeError(f"refusing to send non-read command {command}")
        self.seq = (self.seq + 1) & 0xFF
        await self.c.write_gatt_char(TO_BAND, build_command(command, args, sequence=self.seq), response=True)

    async def ask(self, command: int, args: bytes = b"\x00", seconds: float = 3.0) -> dict | None:
        self.replies.clear()
        await self.send(command, args)
        end = time.time() + seconds
        while time.time() < end:
            for r in reversed(self.replies):
                # GET_DATA_RANGE answers twice; only the long reply carries the fields
                if r.get("command") == command and (command != GET_DATA_RANGE or r.get("fields")):
                    return r
            await asyncio.sleep(0.05)
        return None


async def find_band(timeout: float = 20):
    """Scan in short rounds (survives Bluetooth being toggled) and report what the PC can hear."""
    print("Scanning for a WHOOP band (iPhone Bluetooth should be OFF) ...", flush=True)
    end, rnd, heard = time.time() + timeout, 0, {}
    while time.time() < end:
        rnd += 1
        try:
            found = await BleakScanner.discover(timeout=min(10, max(1, end - time.time())), return_adv=True)
        except Exception as e:  # adapter off / being reset
            print(f"  round {rnd}: scanner error {e!r}", flush=True)
            await asyncio.sleep(3)
            continue
        for d, a in found.values():
            name = d.name or a.local_name or ""
            if SERVICE in (a.service_uuids or []) or "whoop" in name.lower():
                print(f"  FOUND {name!r} {d.address} {a.rssi} dBm", flush=True)
                return d
            if d.address not in heard:
                heard[d.address] = name
                print(f"  heard {name or '(no name)'} {d.address} {a.rssi} dBm", flush=True)
        print(f"  round {rnd}: {len(found)} devices this round, {len(heard)} total, no WHOOP yet", flush=True)
    return None


async def cmd_scan(_args) -> int:
    found = await BleakScanner.discover(timeout=12, return_adv=True)
    hits = [(d, a) for d, a in found.values()
            if SERVICE in (a.service_uuids or []) or "whoop" in (d.name or a.local_name or "").lower()]
    if not hits:
        print("No WHOOP band seen. Turn iPhone Bluetooth off, wear the band, try again.")
        return 2
    for d, a in hits:
        print(f"{d.name or a.local_name}  address {d.address}  signal {a.rssi} dBm  services {a.service_uuids}")
    return 0


async def connect_and_run(args, body) -> int:
    dev = args.address or await find_band(args.wait)
    if dev is None:
        print("Band not found. It is probably still connected to your iPhone: turn the iPhone's Bluetooth off.")
        return 2
    print(f"Connecting to {getattr(dev, 'name', dev)} ...", flush=True)
    os.makedirs(DATA_DIR, exist_ok=True)
    log_path = os.path.join(DATA_DIR, f"frames_{dt.datetime.now():%Y%m%d_%H%M%S}_{args.mode}.jsonl")
    async with BleakClient(dev, timeout=30) as c:
        print(f"Connected. MTU {c.mtu_size}", flush=True)
        if args.pair:
            print("Pairing (accept any Windows pop-up) ...", flush=True)
            try:
                print("  paired:", await c.pair(), flush=True)
            except Exception as e:  # already paired, or the band refused: keep going
                print("  pair failed:", repr(e), flush=True)
        b = Band(c, log_path)
        for u in NOTIFY:
            await c.start_notify(u, lambda ch, d, u=u: b.on_notify(u, d))
        hello = await b.ask(GET_HELLO, b"\x01")
        if hello is None:
            print("No reply to hello. If this repeats, run again with --pair.")
        rc = await body(b)
        print(f"Raw frames saved to {log_path}" + (f" ({b.bad} bad frames skipped)" if b.bad else ""))
        return rc


async def show_info(b: Band) -> dict | None:
    ver = await b.ask(REPORT_VERSION_INFO, b"")
    if ver:
        body = bytes.fromhex(ver.get("body_hex", ""))
        print(f"Version reply ({ver.get('result_name')}): {body.hex()}")
        nums = [int.from_bytes(body[i:i + 4], "little") for i in range(1, len(body) - 3, 4)]
        if nums:
            print(f"  as u32 words: {nums}")
    bat = await b.ask(GET_BATTERY)
    if bat and bat.get("fields"):
        print(f"Battery: {bat['fields'].get('percent')}  (raw reply {bat.get('body_hex')})")
    elif bat:
        print(f"Battery reply: {bat.get('result_name')} {bat.get('body_hex')}")
    clk = await b.ask(GET_CLOCK)
    if clk and clk.get("fields"):
        print(f"Band clock: {ts(clk['fields'].get('unix_s'))}   (PC clock {ts(int(time.time()))})")
    rng = await b.ask(GET_DATA_RANGE)
    f = (rng or {}).get("fields")
    if f:
        cap = f.get("total_pages") or 0
        behind = f.get("pages_behind")
        print(f"Storage: write page {f.get('write_page')}, trim page {f.get('trim_page')}, ring {cap} pages")
        print(f"  oldest kept (trim) clock: {ts(f.get('trim_clock_s'))}")
        print(f"  newest written clock:     {ts(f.get('newest_clock_s'))}")
        if behind is not None:
            print(f"  NOT yet synced by any app: {behind} pages  (~{behind / 245:.1f} hours at 245 pages/hour)")
        if cap:
            print(f"  ring holds ~{cap / 245 / 24:.0f} days in total")
    else:
        print(f"Data range reply: {rng}")
    return f


async def cmd_info(args) -> int:
    async def body(b: Band) -> int:
        await show_info(b)
        return 0
    return await connect_and_run(args, body)


async def cmd_live(args) -> int:
    async def body(b: Band) -> int:
        print(f"Live heart rate for {args.seconds:.0f} s ...", flush=True)
        await b.send(TOGGLE_REALTIME_HR, b"\x01")
        await asyncio.sleep(args.seconds)
        await b.send(TOGGLE_REALTIME_HR, b"\x00")
        await asyncio.sleep(0.5)
        hrs = [d["heart_rate"] for d in b.live if d.get("heart_rate")]
        rrs = [x for d in b.live for x in (d.get("rr_ms") or [])]
        if hrs:
            print(f"{len(hrs)} samples, HR avg {sum(hrs) / len(hrs):.0f} (min {min(hrs)}, max {max(hrs)}), "
                  f"{len(rrs)} R-R intervals")
            if len(rrs) > 2:
                diffs = [(a - c) ** 2 for a, c in zip(rrs[1:], rrs[:-1])]
                print(f"  rough RMSSD over this window: {(sum(diffs) / len(diffs)) ** 0.5:.0f} ms")
        else:
            print("No live HR received.")
        return 0
    return await connect_and_run(args, body)


async def cmd_peek(args) -> int:
    async def body(b: Band) -> int:
        await show_info(b)
        print(f"\nRequesting history for {args.seconds:.0f} s WITHOUT acknowledging (band keeps everything) ...",
              flush=True)
        await b.send(SEND_HISTORY, b"\x00")
        await asyncio.sleep(args.seconds)
        await b.send(ABORT_HISTORY, b"\x00")
        await asyncio.sleep(1)
        if not b.records:
            print("No history records came back.")
            print("Metadata seen:", [m.get("meta_name") for m in b.meta][:10])
            print("Events seen:", [e.get("event_name") for e in b.events][:10])
            return 4
        by = collections.Counter(r.get("record") for r in b.records)
        times = [r["unix_s"] for r in b.records if r.get("unix_s")]
        print(f"\nHISTORY WORKS: {len(b.records)} records, {ts(min(times))} .. {ts(max(times))}")
        print("  record types:", dict(by))
        r18 = [r for r in b.records if r.get("layout") == 18]
        for r in r18[:: max(1, len(r18) // 8)][:8]:
            print(f"  {ts(r.get('unix_s'))}  HR {r.get('heart_rate')}  skin {r.get('skin_temp_c')} C  "
                  f"SpO2 {r.get('spo2_percent')}  state {r.get('band_state')}  activity {r.get('activity_class')}  "
                  f"R-R {r.get('rr_ms')}")
        return 0
    return await connect_and_run(args, body)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mode", choices=["scan", "info", "live", "peek"])
    ap.add_argument("--seconds", type=float, default=20)
    ap.add_argument("--address", help="connect straight to this band address (once it is paired with Windows)")
    ap.add_argument("--wait", type=float, default=20, help="seconds to keep scanning for the band")
    ap.add_argument("--pair", action="store_true", help="ask Windows to pair/bond before talking to the band")
    a = ap.parse_args()
    fn = {"scan": cmd_scan, "info": cmd_info, "live": cmd_live, "peek": cmd_peek}[a.mode]
    return asyncio.run(fn(a))


if __name__ == "__main__":
    sys.exit(main())
