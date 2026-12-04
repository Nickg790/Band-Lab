"""Download everything a WHOOP 5.0 band has stored into a local SQLite database (data/band.db).

  python download.py sync               new (unsynced) data, then the band marks it synced
  python download.py backfill           re-read older data still kept in the band's ~3-week ring,
                                        then put the band's sync position back where it was
  python download.py backfill --resume  continue a backfill whose Bluetooth link dropped
  python download.py stats              what is in the database

Every chunk is written to disk BEFORE the band is told it was received. Re-reads are
de-duplicated by timestamp, so running anything twice is harmless.
Backfill uses the method documented in wearable5.0 (FINDINGS §17, firmware 50.43.2.0): during a
transfer, acknowledging an OLDER page moves the band's trim pointer back so it serves that data again.
"""
from __future__ import annotations

import argparse
import asyncio
import datetime as dt
import json
import os
import sqlite3
import struct
import sys
import time

from bleak import BleakClient

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "vendor"))
from whoop5.decode import decode_frame  # noqa: E402
from whoop5.framing import FrameError, Reassembler, build_command  # noqa: E402

ADDRESS = os.environ.get("BAND_ADDRESS", "")
TO_BAND = "fd4b0002-cce1-4033-93ce-002d5875f58a"
NOTIFY = ["fd4b0003-cce1-4033-93ce-002d5875f58a", "fd4b0004-cce1-4033-93ce-002d5875f58a",
          "fd4b0005-cce1-4033-93ce-002d5875f58a"]
ABORT, SEND_HISTORY, HISTORY_RESULT, GET_DATA_RANGE, GET_HELLO = 20, 22, 23, 34, 145
ALLOWED = {ABORT, SEND_HISTORY, HISTORY_RESULT, GET_DATA_RANGE, GET_HELLO}
PAGES_PER_HOUR = 245
DB = os.path.join(HERE, "data", "band.db")
STATE = os.path.join(HERE, "data", "backfill_state.json")


def ts(t) -> str:
    return dt.datetime.fromtimestamp(t).strftime("%Y-%m-%d %H:%M") if t else "-"


def open_db() -> sqlite3.Connection:
    os.makedirs(os.path.dirname(DB), exist_ok=True)
    db = sqlite3.connect(DB)
    db.executescript("""
    PRAGMA journal_mode=WAL;
    CREATE TABLE IF NOT EXISTS records (          -- every stored record, raw bytes kept for future decoders
        layout INTEGER, unix_s INTEGER, subsec INTEGER, raw BLOB,
        PRIMARY KEY (layout, unix_s, subsec));
    CREATE TABLE IF NOT EXISTS r18 (               -- 1-per-second biometric summary, decoded
        unix_s INTEGER PRIMARY KEY, heart_rate INTEGER, rr_ms TEXT, skin_temp_c REAL, spo2 INTEGER,
        band_state TEXT, activity TEXT, dynamic_accel_g REAL, steps INTEGER);
    CREATE TABLE IF NOT EXISTS events (unix_s INTEGER, event TEXT, raw BLOB, PRIMARY KEY (unix_s, event));
    CREATE TABLE IF NOT EXISTS runs (started REAL, mode TEXT, note TEXT);
    """)
    return db


class Band:
    def __init__(self, client: BleakClient, db: sqlite3.Connection):
        self.c, self.db, self.seq = client, db, 0
        self.streams = {u: Reassembler() for u in NOTIFY}
        self.replies: list[bytes] = []
        self.pending: list[tuple] = []      # records received since the last commit
        self.ends: list[bytes] = []         # HISTORY_END tokens, in order
        self.complete = False
        self.times: list[int] = []          # record times seen in this run
        self.bad = 0

    def on_notify(self, uuid: str, data: bytearray) -> None:
        for raw in self.streams[uuid].feed(bytes(data)):
            try:
                d = decode_frame(raw)
            except FrameError:
                self.bad += 1
                continue
            p = d.get("packet")
            if p == "COMMAND_RESPONSE":
                self.replies.append(raw)
            elif p in ("HISTORICAL_DATA", "HISTORICAL_IMU_DATA_STREAM"):
                self.pending.append((d, raw))
                if d.get("unix_s"):
                    self.times.append(d["unix_s"])
            elif p == "METADATA":
                if d.get("meta_type") == 2:
                    self.ends.append(raw[21:29])
                elif d.get("meta_type") == 3:
                    self.complete = True
            elif p == "EVENT":
                self.db.execute("INSERT OR IGNORE INTO events VALUES (?,?,?)",
                                (d.get("unix_s"), d.get("event_name"), raw))

    def commit(self) -> int:
        """Write everything received so far to disk. Must run before acknowledging a chunk."""
        rows, n = self.pending, len(self.pending)
        self.pending = []
        for d, raw in rows:
            self.db.execute("INSERT OR IGNORE INTO records VALUES (?,?,?,?)",
                            (d.get("layout"), d.get("unix_s"), d.get("subsec"), raw))
            if d.get("layout") == 18 and d.get("heart_rate") is not None:
                self.db.execute("INSERT OR IGNORE INTO r18 VALUES (?,?,?,?,?,?,?,?,?)", (
                    d["unix_s"], d["heart_rate"], json.dumps(d.get("rr_ms") or []), d.get("skin_temp_c"),
                    d.get("spo2_percent"), d.get("band_state"), d.get("activity_class"),
                    d.get("dynamic_accel_g"), d.get("step_counter")))
        self.db.commit()
        return n

    async def send(self, command: int, args: bytes = b"") -> None:
        if command not in ALLOWED:
            raise RuntimeError(f"refusing command {command}")
        self.seq = (self.seq + 1) & 0xFF
        await self.c.write_gatt_char(TO_BAND, build_command(command, args, sequence=self.seq), response=True)

    async def data_range(self) -> dict | None:
        self.replies.clear()
        await self.send(GET_DATA_RANGE, b"\x00")
        end = time.time() + 4
        while time.time() < end:
            for f in reversed(self.replies):
                if f[10] == GET_DATA_RANGE and len(f) >= 78:
                    d = decode_frame(f)["fields"]
                    d["wrap"] = d["write_wrap"]
                    return d
            await asyncio.sleep(0.05)
        return None


def show_range(label: str, r: dict) -> None:
    behind = r.get("pages_behind")
    print(f"{label}: write {r['write_page']} trim {r['trim_page']} wrap {r['wrap']} | unsynced {behind} pages "
          f"(~{(behind or 0) / PAGES_PER_HOUR:.1f} h) | trim time {ts(r.get('trim_clock_s'))} | newest {ts(r.get('newest_clock_s'))}",
          flush=True)


async def stream(b: Band, stop_time: float | None, idle_s: float = 25) -> tuple[int, bool]:
    """Acknowledge chunks (after committing) until history completes, goes idle, or records pass stop_time.
    Returns (chunks acknowledged, reached stop_time)."""
    acked, handled, last, t0, first_t = 0, 0, time.time(), time.time(), None
    while time.time() - last < idle_s:
        if b.times and first_t is None:
            first_t = b.times[0]
        if len(b.ends) > handled:
            token = b.ends[handled]
            handled += 1
            b.commit()
            last = time.time()
            newest = max(b.times) if b.times else 0
            if stop_time:
                # Records newer than stop that arrive before any older ones are leftovers from before the
                # rewind: store them, but never acknowledge them (that would move trim forward again).
                start = next((i for i, t in enumerate(b.times) if t < stop_time), None)
                if start is None:
                    continue
                newest = max(b.times[start:])
                if newest >= stop_time:
                    return acked, True          # reached already-synced data; caller restores trim
            await b.send(HISTORY_RESULT, b"\x01" + token)
            acked += 1
            last = time.time()
            if acked % 25 == 0:
                span = (newest - first_t) if first_t else 0
                print(f"  chunk {acked}: data up to {ts(newest)}  ({span / max(1, time.time() - t0):.0f}x realtime)",
                      flush=True)
        if b.complete:
            b.commit()
            return acked, False
        await asyncio.sleep(0.02)
    b.commit()
    return acked, False


async def first_end(b: Band, seconds: float = 15) -> bool:
    end = time.time() + seconds
    while time.time() < end and not b.ends:
        await asyncio.sleep(0.05)
    return bool(b.ends)


async def run(args) -> int:
    db = open_db()
    db.execute("INSERT INTO runs VALUES (?,?,?)", (time.time(), args.mode, json.dumps(vars(args))))
    db.commit()
    print(f"Connecting to {args.address} ...", flush=True)
    async with BleakClient(args.address, timeout=30) as c:
        b = Band(c, db)
        for u in NOTIFY:
            await c.start_notify(u, lambda ch, d, u=u: b.on_notify(u, d))
        await b.send(GET_HELLO, b"\x01")
        await asyncio.sleep(1)
        before = await b.data_range()
        if not before:
            print("no reply to GET_DATA_RANGE")
            return 3
        show_range("band", before)

        if args.mode == "sync":
            await b.send(SEND_HISTORY, b"\x00")
            acked, _ = await stream(b, None)
            print(f"sync: {acked} chunks acknowledged, {len(b.times)} records this run", flush=True)

        elif args.mode == "backfill":
            state = json.load(open(STATE)) if os.path.exists(STATE) else None
            if not args.resume:
                if (before["pages_behind"] or 0) > 200:   # a few new minutes are fine; they sync later
                    print("run `sync` first, so the band has no unsynced data before rewinding")
                    return 4
                cap = before["total_pages"]
                behind = cap - args.margin_pages          # oldest pages, minus a margin the write head may reach
                page = before["write_page"] - behind
                wrap = before["wrap"]
                if page < 0:
                    page, wrap = page + cap, wrap - 1
                state = {"restore_page": before["trim_page"], "restore_wrap": before["wrap"],
                         "stop_time": before["trim_clock_s"] or before["newest_clock_s"],
                         "start_page": page, "start_wrap": wrap, "created": time.time()}
                json.dump(state, open(STATE, "w"))
                print(f"backfill from page {page} wrap {wrap} (~{behind / PAGES_PER_HOUR / 24:.1f} days back) "
                      f"up to {ts(state['stop_time'])}; restore point {state['restore_page']}:{state['restore_wrap']}",
                      flush=True)
            elif not state:
                print("nothing to resume")
                return 4
            await b.send(SEND_HISTORY, b"\x00")
            if not await first_end(b):
                print("band sent no first chunk")
                return 5
            b.pending.clear(); b.times.clear()                 # leftovers from the current position
            token = b.ends.pop(0)
            if args.resume:
                await b.send(HISTORY_RESULT, b"\x01" + token)  # continue from where trim was left
            else:
                await b.send(HISTORY_RESULT, b"\x01" + struct.pack("<II", state["start_page"], state["start_wrap"]))
            b.ends.clear()
            acked, reached = await stream(b, state["stop_time"])
            got = sorted(b.times)
            print(f"backfill: {acked} chunks, {len(got)} records"
                  + (f", {ts(got[0])} .. {ts(got[-1])}" if got else ""), flush=True)
            if reached:
                await b.send(HISTORY_RESULT, b"\x01" + struct.pack("<II", state["restore_page"], state["restore_wrap"]))
                await asyncio.sleep(1)
                os.remove(STATE)
                print("reached the already-synced data; sync position restored", flush=True)
            else:
                print("link went idle before the end: run `python download.py backfill --resume`", flush=True)

        elif args.mode == "restore":
            # Abandon an unfinished backfill: put the sync position back where it was before the rewind.
            if not os.path.exists(STATE):
                print("no unfinished backfill to undo")
                return 4
            state = json.load(open(STATE))
            await b.send(SEND_HISTORY, b"\x00")
            if not await first_end(b):
                print("band sent no first chunk")
                return 5
            await b.send(HISTORY_RESULT, b"\x01" + struct.pack("<II", state["restore_page"], state["restore_wrap"]))
            await asyncio.sleep(1)
            check = await b.data_range()
            if check and check["trim_page"] == state["restore_page"]:
                os.remove(STATE)
                print(f"sync position restored to {state['restore_page']}:{state['restore_wrap']}", flush=True)
            else:
                print("trim did not move as expected; state file kept", flush=True)

        await b.send(ABORT, b"\x00")
        await asyncio.sleep(1)
        after = await b.data_range()
        if after:
            show_range("band now", after)
        if b.bad:
            print(f"({b.bad} corrupt frames skipped)")
    return 0


def stats() -> int:
    db = open_db()
    n, lo, hi = db.execute("SELECT COUNT(*), MIN(unix_s), MAX(unix_s) FROM r18").fetchone()
    print(f"r18 seconds: {n:,}  from {ts(lo)} to {ts(hi)}  (~{(n or 0) / 3600:.1f} h of data)")
    for layout, cnt in db.execute("SELECT layout, COUNT(*) FROM records GROUP BY layout"):
        print(f"  layout R{layout}: {cnt:,} records")
    print("per day (hours of data, avg HR, avg skin temp):")
    for day, secs, hr, temp in db.execute(
            "SELECT date(unix_s,'unixepoch','localtime') d, COUNT(*), AVG(NULLIF(heart_rate,0)), AVG(skin_temp_c) "
            "FROM r18 GROUP BY d ORDER BY d"):
        print(f"  {day}  {secs / 3600:5.1f} h  HR {hr or 0:5.1f}  skin {temp or 0:5.2f} C")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mode", choices=["sync", "backfill", "restore", "stats"])
    ap.add_argument("--address", default=ADDRESS)
    ap.add_argument("--resume", action="store_true")
    ap.add_argument("--margin-pages", type=int, default=3000, help="skip this many of the very oldest pages")
    a = ap.parse_args()
    return stats() if a.mode == "stats" else asyncio.run(run(a))


if __name__ == "__main__":
    sys.exit(main())
