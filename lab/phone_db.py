"""Read the phone app's database export (bandlab.sqlite) into per-second rows on the PC.

  from phone_db import seconds; rows = seconds("data/phone/bandlab.sqlite")
Each row: dict with unix, hr, rr, accel, gravity (x, y, z), state, skin, spo2 byte, steps.
"""
import sqlite3
import sys
import zlib
import os

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from vendor.whoop5.decode import decode_frame  # noqa: E402


def frames(blob):
    try:
        plain = zlib.decompress(blob)
    except zlib.error:
        plain = zlib.decompress(blob, -15)
    j = 0
    while j + 2 <= len(plain):
        n = plain[j] | plain[j + 1] << 8
        j += 2
        yield plain[j:j + n]
        j += n


def seconds(path):
    c = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    out = {}
    for (blob,) in c.execute("SELECT data FROM raw_chunks ORDER BY start"):
        for fr in frames(blob):
            try:
                d = decode_frame(fr)
            except Exception:
                continue
            if "gravity_x_g" in d and d.get("unix_s"):
                out[d["unix_s"]] = d
    return [out[k] for k in sorted(k for k in out if k)]


if __name__ == "__main__":
    rows = seconds(sys.argv[1])
    print(len(rows), "seconds")
    if rows:
        print(sorted(rows[len(rows) // 2].items())[:40])
