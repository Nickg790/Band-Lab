"""Irregular-rhythm screen on the band's beat-to-beat (R-R) intervals. A heads-up only, not a diagnosis.

Method (after Dash et al. 2009, AF detection from R-R): windows of 64 consecutive beats taken only while the wrist is
still (movement wrecks optical beat timing). A window is "irregular" when all three hold:
  normalised RMSSD (RMSSD / mean R-R) > NRMSSD, Shannon entropy of the R-R histogram > SHE, turning-point ratio in
  the random range. Normal sinus rhythm — even with high HRV — is regular beat-to-beat and fails the entropy test.
Twin of ios/BandLab/Engine/Rhythm.swift — keep in sync.

  python lab/rhythm.py data/band.db        -> how often your own data would be flagged
"""
import json
import math
import sqlite3
import sys

N = 64
NRMSSD, SHE, TPR_LO, TPR_HI = 0.10, 0.70, 0.54, 0.77
STILL_G = 0.05


def window_stats(rr):
    m = sum(rr) / len(rr)
    d = [b - a for a, b in zip(rr, rr[1:])]
    nrmssd = math.sqrt(sum(x * x for x in d) / len(d)) / m
    s = sorted(rr)[8:-8]                                   # drop 8 shortest and 8 longest (outliers)
    lo, hi = s[0], s[-1]
    bins = [0] * 16
    for x in s:
        bins[min(15, int((x - lo) / max(1e-9, hi - lo) * 16))] += 1
    she = -sum(c / len(s) * math.log(c / len(s)) for c in bins if c) / math.log(16)
    tp = sum(1 for a, b, c in zip(rr, rr[1:], rr[2:]) if (b > a and b > c) or (b < a and b < c))
    tpr = tp / (len(rr) - 2)
    return nrmssd, she, tpr


def extra_stats(rr):
    """lag-1 autocorrelation of R-R and share of beats > 15 % off the 9-beat median (isolated artifacts stay low)."""
    m = sum(rr) / len(rr)
    v = sum((x - m) ** 2 for x in rr)
    ac = sum((a - m) * (b - m) for a, b in zip(rr, rr[1:])) / v if v else 1.0
    off = 0
    for i, x in enumerate(rr):
        nb = sorted(rr[max(0, i - 4):i + 5])
        med = nb[len(nb) // 2]
        off += abs(x - med) > 0.15 * med
    return ac, off / len(rr)


def irregular(stats):
    nr, she, tpr = stats
    return nr > NRMSSD and she > SHE and TPR_LO <= tpr <= TPR_HI


def windows(rows):
    """rows: (unix, rr list, accel). Yields (unix, 64 beats) from still stretches with no gaps."""
    buf, t0, last = [], None, None
    for t, rr, a in rows:
        if a is None or a > STILL_G or (last is not None and t - last > 2):
            buf, t0 = [], None
            if a is None or a > STILL_G:
                last = None
                continue
        for x in rr:
            if 300 <= x <= 2000:
                if not buf:
                    t0 = t
                buf.append(x)
                if len(buf) == N:
                    yield t0, buf
                    buf, t0 = [], None
        last = t


if __name__ == "__main__":
    c = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
    rows = [(t, json.loads(r) if r else [], a) for t, r, a in
            c.execute("SELECT unix_s, rr_ms, dynamic_accel_g FROM r18 ORDER BY unix_s")]
    total = flagged = flagged2 = 0
    nrs, shes, acs, offs = [], [], [], []
    for t, w in windows(rows):
        st = window_stats(w)
        ac, off = extra_stats(w)
        total += 1
        nrs.append(st[0]); shes.append(st[1]); acs.append(ac); offs.append(off)
        flagged += irregular(st)
        flagged2 += st[0] > NRMSSD and ac < 0.2 and off > 0.25
    print("strict (nRMSSD + low autocorrelation + >25% beats off):", flagged2)
    acs.sort(); offs.sort()
    nrs.sort(); shes.sort()
    q = lambda v, p: v[int(p * (len(v) - 1))] if v else float("nan")
    print(f"{total} still 64-beat windows, {flagged} irregular ({flagged / max(1, total) * 100:.2f}%)")
    print(f"nRMSSD p50 {q(nrs, .5):.3f} p95 {q(nrs, .95):.3f} p99 {q(nrs, .99):.3f}; "
          f"entropy p50 {q(shes, .5):.2f} p95 {q(shes, .95):.2f}")
    print(f"autocorr p5 {q(acs, .05):.2f} p50 {q(acs, .5):.2f}; beats off p50 {q(offs, .5):.3f} p95 {q(offs, .95):.3f} "
          f"p99 {q(offs, .99):.3f} max {offs[-1] if offs else 0:.3f}")
