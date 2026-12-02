"""Nightly and daily metrics from raw band data (data/band.db -> band_nights table).

  python analysis.py            compute every night in the database and print them

Methods follow wearable5.0 (docs/scoring-notes.md): sleep from band state, HRV = median of 5-min RMSSDs,
resting HR = lowest 5-min mean (+ offset to WHOOP's scale), respiratory rate from R-R, skin temp mean,
SpO2 window means, day strain from per-minute HR.
"""
from __future__ import annotations

import bisect
import datetime as dt
import json
import math
import os
import sqlite3
import sys
from statistics import median

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "vendor"))
from whoop5.experimental import respiratory_rate, rmssd_ms, sleep_periods, spo2_windows  # noqa: E402
from whoop5_scores import day_strain  # noqa: E402

DB = os.path.join(HERE, "data", "band.db")
RHR_OFFSET = 4.9          # strap resting HR reads this much below WHOOP on firmware 50.43.2 (to be refit on overlap)
ONSET_LAG_S = 14.1 * 60   # band-state onset lags WHOOP's by ~14 min
NIGHT_MERGE_S = 2 * 3600  # sleep periods closer than this are one night
BUCKET_S = 300


def load(db: sqlite3.Connection, lo: float | None = None, hi: float | None = None) -> list[dict]:
    q = ("SELECT r.unix_s, r.heart_rate, r.rr_ms, r.skin_temp_c, r.spo2, r.band_state, r.activity, "
         "r.dynamic_accel_g, x.raw FROM r18 r LEFT JOIN records x ON x.layout = 18 AND x.unix_s = r.unix_s")
    args: list = []
    if lo is not None:
        q += " WHERE r.unix_s BETWEEN ? AND ?"
        args = [lo, hi]
    out = []
    for t, hr, rr, temp, spo2, state, act, acc, raw in db.execute(q + " ORDER BY r.unix_s", args):
        out.append({"layout": 18, "unix_s": t, "heart_rate": hr, "rr_ms": json.loads(rr), "skin_temp_c": temp,
                    "spo2_percent": spo2, "spo2_byte_82": raw[82] if raw and len(raw) > 82 else None,
                    "band_state": state, "activity": act, "accel": acc})
    return out


def nights_from(records: list[dict]) -> list[list[dict]]:
    """Group sleep periods into nights (periods < 2 h apart)."""
    groups: list[list[dict]] = []
    for p in sleep_periods(records):
        if groups and p["onset_unix"] - groups[-1][-1]["offset_unix"] < NIGHT_MERGE_S:
            groups[-1].append(p)
        else:
            groups.append([p])
    return groups


def night_metrics(records: list[dict], periods: list[dict]) -> dict:
    onset, wake = periods[0]["onset_unix"], periods[-1]["offset_unix"]
    inside = [r for r in records if any(p["onset_unix"] <= r["unix_s"] <= p["offset_unix"] for p in periods)]
    in_bed = sum(p["duration_s"] for p in periods)
    buckets: dict[int, list[dict]] = {}
    for r in inside:
        buckets.setdefault((r["unix_s"] - onset) // BUCKET_S, []).append(r)
    rmssds, hr_means = [], []
    for rows in buckets.values():
        v = rmssd_ms([x for r in rows for x in r["rr_ms"]])
        if v is not None:
            rmssds.append(v)
        hrs = [r["heart_rate"] for r in rows if r["heart_rate"] and 25 <= r["heart_rate"] <= 230]
        if len(hrs) >= 150:
            hr_means.append(sum(hrs) / len(hrs))
    resp = [w["breaths_per_min"] for w in respiratory_rate([x for r in inside for x in r["rr_ms"]])
            if w["breaths_per_min"]]
    temps = [r["skin_temp_c"] for r in inside if r["skin_temp_c"]]
    spo2 = [w["spo2_percent"] for w in spo2_windows(inside) if w["spo2_percent"] is not None]
    return {
        "onset": onset - ONSET_LAG_S, "wake": wake, "in_bed_min": in_bed / 60, "asleep_min": in_bed * 0.95 / 60,
        "hrv": median(rmssds) if rmssds else None,
        "rhr": (min(hr_means) + RHR_OFFSET) if hr_means else None,
        "resp_rate": median(resp) if resp else None,
        "skin_temp_c": sum(temps) / len(temps) if temps else None,
        "spo2": sum(spo2) / len(spo2) if spo2 else None,
        "coverage": len(inside) / max(1, in_bed),
    }


def strain_between(records: list[dict], lo: float, hi: float) -> tuple[float | None, float]:
    """DS-E day strain over [lo, hi) plus the fraction of minutes that had heart rate."""
    minutes: dict[int, list[int]] = {}
    for r in records:
        if lo <= r["unix_s"] < hi and r["heart_rate"] and 25 <= r["heart_rate"] <= 230:
            minutes.setdefault(int(r["unix_s"] // 60), []).append(r["heart_rate"])
    total = max(1, int((hi - lo) // 60))
    if not minutes:
        return None, 0.0
    return day_strain([sum(v) / len(v) for v in minutes.values()]), len(minutes) / total


def compute(db: sqlite3.Connection) -> list[dict]:
    records = load(db)
    if not records:
        return []
    times = [r["unix_s"] for r in records]
    span = lambda lo, hi: records[bisect.bisect_left(times, lo):bisect.bisect_right(times, hi)]
    out = []
    groups = nights_from(records)
    for i, periods in enumerate(groups):
        m = night_metrics(span(periods[0]["onset_unix"], periods[-1]["offset_unix"]), periods)
        # the WHOOP-style cycle runs from this sleep onset to the next one
        nxt = groups[i + 1][0]["onset_unix"] - ONSET_LAG_S if i + 1 < len(groups) else records[-1]["unix_s"]
        m["cycle_strain"], m["cycle_hr_coverage"] = strain_between(span(m["onset"], nxt), m["onset"], nxt)
        m["cycle_end"] = nxt
        out.append(m)
    db.execute("DROP TABLE IF EXISTS band_nights")
    cols = list(out[0])
    db.execute(f"CREATE TABLE band_nights ({', '.join(c + ' REAL' for c in cols)})")
    db.executemany(f"INSERT INTO band_nights VALUES ({','.join('?' * len(cols))})", [[m[c] for c in cols] for m in out])
    db.commit()
    return out


def fmt(t) -> str:
    return dt.datetime.fromtimestamp(t).strftime("%a %b %d %H:%M") if t else "-"


if __name__ == "__main__":
    db = sqlite3.connect(DB, timeout=60)
    for m in compute(db):
        f = lambda v, d=1: "-" if v is None else f"{v:.{d}f}"
        print(f"{fmt(m['onset'])} -> {fmt(m['wake'])}  asleep {f(m['asleep_min'] / 60)} h  HRV {f(m['hrv'])}  "
              f"RHR {f(m['rhr'])}  resp {f(m['resp_rate'])}  skin {f(m['skin_temp_c'], 2)}  SpO2 {f(m['spo2'])}  "
              f"strain {f(m['cycle_strain'])} (HR {m['cycle_hr_coverage'] * 100:.0f}%)")
