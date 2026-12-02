"""Sleep-stage heuristic (light / deep / REM / awake per 30-s epoch) and its calibration.

There is no night with both raw band data and WHOOP stage labels, so this is NOT a trained classifier. It is a
hand-designed, interpretable score built from band signals; only its decision thresholds are calibrated, so that
averaged over the available band nights the stage shares of asleep time match this person's long-term WHOOP
averages (from the WHOOP export in `whoop_cycles`). Per-night shares then still move with the signals.

The iPhone twin is `ios/BandLab/Engine/SleepStages.swift`; keep the two in step (method notes: lab/SLEEP_STAGES.md).

Usage:  python lab/sleep_stages.py --db path/to/band.db
Prints aggregates only (fractions, thresholds); nothing is written to disk.
"""
import argparse
import datetime as dt
import json
import math
import os
import sqlite3

import numpy as np

EPOCH_S = 30
WINDOW_EPOCHS = 10          # rolling features over 5 minutes (epochs i-4 ... i+5)
CYCLE_H = 1.5               # nominal sleep cycle length

# Awake rule (movement first, then a heart-rate surge with some movement)
AWAKE_STATE_FRAC = 0.5      # >= half of the epoch's seconds not in band state SLEEP
MOVE_G = 0.05               # epoch peak dynamic acceleration that counts as a movement


BASELINE_EPOCHS = 120      # 60-min local baseline for heart rate and HRV
REM_LATENCY_H = 1.0         # no REM in the first hour after falling asleep (typical REM latency 70-120 min)
W_TIME = 0.8                # weight of the time-of-night / cycle prior vs the signal part


# ------------------------------------------------------------------ data

def load_rows(db):
    c = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    rows = c.execute("SELECT unix_s, heart_rate, rr_ms, band_state, dynamic_accel_g FROM r18 ORDER BY unix_s").fetchall()
    cycles = c.execute("SELECT light_min, deep_min, rem_min, awake_min, asleep_min, in_bed_min FROM whoop_cycles "
                       "WHERE asleep_min > 0").fetchall()
    c.close()
    out = [(int(t), int(h or 0), json.loads(rr) if rr else [], st, float(a) if a is not None else 0.0)
           for t, h, rr, st, a in rows]
    return out, np.array(cycles, dtype=float)


def sleep_periods(rows, smooth_s=300, max_gap_s=600, min_dur_s=1200):
    """Twin of Whoop5Experimental.sleepPeriods (onset/offset only)."""
    t = np.array([r[0] for r in rows])
    asleep = np.array([r[3] == "SLEEP" for r in rows], dtype=int)
    prefix = np.concatenate([[0], np.cumsum(asleep)])
    lo = np.searchsorted(t, t - smooth_s / 2, side="left")
    hi = np.searchsorted(t, t + smooth_s / 2, side="right")
    smoothed = 2 * (prefix[hi] - prefix[lo]) > (hi - lo)
    spans = []
    for ti, s in zip(t, smoothed):
        if not s:
            continue
        if spans and ti - spans[-1][1] <= max_gap_s:
            spans[-1][1] = ti
        else:
            spans.append([ti, ti])
    return [(a, b) for a, b in spans if b - a + 1 >= min_dur_s]


def main_nights(rows):
    """Group periods < 2 h apart (Engine.nightMergeS) and drop naps, like Engine.computeNights."""
    groups = []
    for p in sleep_periods(rows):
        if groups and p[0] - groups[-1][-1][1] < 2 * 3600:
            groups[-1].append(p)
        else:
            groups.append([p])
    out = []
    for g in groups:
        in_bed = sum(b - a + 1 for a, b in g)
        hour = dt.datetime.fromtimestamp(g[0][0]).hour
        if in_bed < 3 * 3600 and 9 <= hour < 20:
            continue
        out.append(g)
    return out


# ------------------------------------------------------------------ features

def rmssd(rr):
    """Twin of Whoop5Experimental.rmssdMs."""
    r = [x for x in rr if 300 <= x <= 2000]
    d = [b - a for a, b in zip(r, r[1:]) if abs(b - a) < 200]
    if len(d) < 10:
        return None
    return math.sqrt(sum(x * x for x in d) / len(d))


def epoch_features(rows, periods):
    """Per-epoch raw features for one night (band onset .. wake)."""
    onset, wake = periods[0][0], periods[-1][1]
    n = (wake - onset) // EPOCH_S + 1
    hr_sum = np.zeros(n); hr_n = np.zeros(n); acc = np.zeros(n); not_sleep = np.zeros(n); secs = np.zeros(n)
    rr = [[] for _ in range(n)]
    for t, h, r, st, a in rows:
        if t < onset or t > wake:
            continue
        i = (t - onset) // EPOCH_S
        secs[i] += 1
        if 25 <= h <= 230:
            hr_sum[i] += h; hr_n[i] += 1
        if math.isfinite(a):
            acc[i] = max(acc[i], a)
        if st != "SLEEP":
            not_sleep[i] += 1
        rr[i].extend(r)
    mid = onset + np.arange(n) * EPOCH_S + EPOCH_S // 2
    in_bed = np.array([any(a <= m <= b for a, b in periods) for m in mid])
    hr = np.where(hr_n > 0, hr_sum / np.maximum(hr_n, 1), np.nan)
    ns_frac = np.where(secs > 0, not_sleep / np.maximum(secs, 1), 1.0)

    valid = hr[in_bed & ~np.isnan(hr)]
    hr_low = np.percentile(valid, 5) if len(valid) else 50.0
    rm = np.full(n, np.nan); hr_w = np.full(n, np.nan); sd_w = np.full(n, np.nan)
    for i in range(n):
        lo, hi = max(0, i - WINDOW_EPOCHS // 2 + 1), min(n, i + WINDOW_EPOCHS // 2 + 1)
        v = rmssd([x for j in range(lo, hi) for x in rr[j]])
        if v is not None:
            rm[i] = v
        w = hr[lo:hi]; w = w[~np.isnan(w)]
        if len(w):
            hr_w[i] = w.mean()
        if len(w) >= 3:
            sd_w[i] = w.std()
    # Local baselines (60-min centred rolling medians) remove the slow overnight drift of heart rate and HRV,
    # so the scores see the ups and downs within each sleep cycle rather than "early vs late in the night".
    hr_base = rolling_median(hr, BASELINE_EPOCHS)
    rm_base = rolling_median(rm, BASELINE_EPOCHS)
    t_h = (np.arange(n) * EPOCH_S + EPOCH_S / 2) / 3600
    return dict(n=n, in_bed=in_bed, hr=hr, hr_rel_epoch=hr - hr_low, acc=acc, ns_frac=ns_frac,
                rm_dev=np.log(rm / rm_base), hr_dev=hr_w - hr_base, hr_rel=hr_w - hr_low, hr_sd=sd_w, t_h=t_h)


def rolling_median(x, width):
    """Median of the finite values in epochs i-width/2 ... i+width/2-1 (NaN when there are none)."""
    n = len(x); out = np.full(n, np.nan)
    for i in range(n):
        w = x[max(0, i - width // 2):min(n, i + width // 2)]
        w = w[np.isfinite(w)]
        if len(w):
            out[i] = median(w)
    return out


def median(v):
    s = np.sort(v); m = len(s) // 2
    return s[m] if len(s) % 2 else (s[m - 1] + s[m]) / 2


def priors(t_h):
    """Time-of-night / cycle-position priors in 0..1: deep early in each ~90-min cycle and early in the night,
    REM late in each cycle and later in the night."""
    phase = (t_h % CYCLE_H) / CYCLE_H
    deep = (0.5 + 0.5 * np.cos(2 * np.pi * (phase - 0.30))) * np.exp(-t_h / 3.5)
    rem = (0.5 + 0.5 * np.cos(2 * np.pi * (phase - 0.85))) * (1 - np.exp(-t_h / 2.0))
    return deep, rem


def scores(f, sc):
    z = lambda x, k: np.nan_to_num((x - sc[k][0]) / sc[k][1], nan=0.0)
    rmz, devz = z(f["rm_dev"], "rm_dev"), z(f["hr_dev"], "hr_dev")
    relz, sdz = z(f["hr_rel"], "hr_rel"), z(f["hr_sd"], "hr_sd")
    pd_, pr_ = priors(f["t_h"])
    # deep: HRV up, heart rate down and steady (locally and vs the night's low), early in a cycle / the night
    deep = rmz - devz - 0.5 * sdz - 0.5 * relz + W_TIME * 4 * (pd_ - 0.25)
    # REM: heart rate irregular and a bit up, HRV down, late in a cycle / the night; none in the first hour
    rem = sdz + 0.5 * devz - 0.5 * rmz + W_TIME * 4 * (pr_ - 0.25)
    rem = np.where(f["t_h"] < REM_LATENCY_H, -99.0, rem)
    return deep, rem


def awake_raw(f, hr_wake):
    """Awake if out of bed, mostly not in band state SLEEP, or moving with heart rate well above the night's low."""
    move = f["acc"] >= MOVE_G
    near_move = move.copy()
    near_move[1:] |= move[:-1]
    near_move[:-1] |= move[1:]
    surge = np.nan_to_num(f["hr_rel_epoch"], nan=0) >= hr_wake
    return (~f["in_bed"]) | (f["ns_frac"] >= AWAKE_STATE_FRAC) | (near_move & surge)


# stage codes (match Swift): 0 awake, 1 light, 2 deep, 3 REM
def stage_night(f, sc, th_deep, th_rem, hr_wake):
    deep_s, rem_s = scores(f, sc)
    awake = awake_raw(f, hr_wake)
    st = np.where(deep_s >= th_deep, 2, np.where(rem_s >= th_rem, 3, 1))
    st = np.where(awake, 0, st)
    return smooth(st, f["in_bed"])


def smooth(st, in_bed):
    """No 30-s flicker: majority vote over 9 epochs for the sleep stages, then short runs absorbed."""
    n = len(st); out = st.copy()
    for i in range(n):
        if st[i] == 0:
            continue
        w = st[max(0, i - 4):i + 5]
        w = w[w != 0]
        counts = [(w == k).sum() for k in (1, 2, 3)]
        out[i] = 1 + int(np.argmax(counts))     # ties -> light first, then deep
    # minimum run lengths: awake 2 epochs (1 min), sleep stages 4 epochs (2 min)
    for _ in range(2):
        runs = run_lengths(out)
        pos = 0
        for k, (s, L) in enumerate(runs):
            need = 2 if s == 0 else 4
            if L < need and k > 0:
                out[pos:pos + L] = runs[k - 1][0]
                runs[k] = (runs[k - 1][0], L)
            pos += L
    out[~in_bed] = 0
    return out


def run_lengths(st):
    runs = []
    for s in st:
        if runs and runs[-1][0] == s:
            runs[-1] = (s, runs[-1][1] + 1)
        else:
            runs.append((int(s), 1))
    return runs


# ------------------------------------------------------------------ calibration

def fractions(stages, feats):
    tot = np.zeros(4)
    for st, f in zip(stages, feats):
        b = f["in_bed"]
        tot += [(st[b] == k).sum() for k in range(4)]
    asleep = tot[1:].sum()
    return tot[0] / tot.sum(), tot[1] / asleep, tot[2] / asleep, tot[3] / asleep


def bisect(fn, target, lo, hi, increasing, it=40):
    """Find x with fn(x) ~= target for a monotone fn."""
    for _ in range(it):
        m = (lo + hi) / 2
        v = fn(m)
        if (v < target) == increasing:
            lo = m
        else:
            hi = m
    return (lo + hi) / 2


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=os.environ.get("BANDLAB_DB", "data/band.db"))
    args = ap.parse_args()
    rows, cyc = load_rows(args.db)
    L, D, R, W, S, B = cyc.T
    target_light, target_deep, target_rem = L.sum() / S.sum(), D.sum() / S.sum(), R.sum() / S.sum()
    print(f"WHOOP long-term ({len(cyc)} nights, ratio of sums): light {target_light:.3f}  deep {target_deep:.3f}  "
          f"REM {target_rem:.3f}  of asleep;  awake {W.sum() / B.sum():.3f} of WHOOP in-bed")
    # Band in-bed x 0.95 is the app's asleep time (fitted to WHOOP's asleep earlier), so ~5 % of band in-bed
    # epochs are awake.
    target_awake = 0.05

    nights = main_nights(rows)
    feats = [epoch_features(rows, g) for g in nights]
    print(f"band nights: {len(nights)}  epochs in bed: {sum(int(f['in_bed'].sum()) for f in feats)}")

    def pooled(k):
        v = np.concatenate([f[k][f["in_bed"]] for f in feats]); v = v[np.isfinite(v)]
        return float(np.round(v.mean(), 3)), float(np.round(v.std(), 3))
    sc = {k: pooled(k) for k in ("rm_dev", "hr_dev", "hr_rel", "hr_sd")}
    print("feature scales (mean, sd):", sc)

    th_deep, th_rem, hr_wake = 1.0, 1.0, 10.0
    for _ in range(4):   # coordinate descent; the three thresholds interact only slightly
        hr_wake = bisect(lambda x: fractions([stage_night(f, sc, th_deep, th_rem, x) for f in feats], feats)[0],
                         target_awake, 0, 60, increasing=False)
        th_deep = bisect(lambda x: fractions([stage_night(f, sc, x, th_rem, hr_wake) for f in feats], feats)[2],
                         target_deep, -6, 6, increasing=False)
        th_rem = bisect(lambda x: fractions([stage_night(f, sc, th_deep, x, hr_wake) for f in feats], feats)[3],
                        target_rem, -6, 6, increasing=False)
    stages = [stage_night(f, sc, th_deep, th_rem, hr_wake) for f in feats]
    aw, li, de, re_ = fractions(stages, feats)
    print(f"thresholds: deep {th_deep:.3f}  REM {th_rem:.3f}  awake HR surge {hr_wake:.2f} bpm")
    print(f"pooled band: awake {aw:.3f} of in-bed;  light {li:.3f}  deep {de:.3f}  REM {re_:.3f} of asleep")
    for g, st, f in zip(nights, stages, feats):
        a, l, d, r = fractions([st], [f])
        runs = run_lengths(st)
        print(f"  {dt.datetime.fromtimestamp(g[0][0]):%Y-%m-%d %H:%M}  {f['in_bed'].sum() / 120:4.1f} h  "
              f"awake {a:.2f}  light {l:.2f}  deep {d:.2f}  REM {r:.2f}  restorative {d + r:.2f}  runs {len(runs)}")
        thirds = [np.mean(st[k * len(st) // 3:(k + 1) * len(st) // 3] == 2) for k in range(3)]
        rem_lat = np.argmax(st == 3) / 120
        print(f"      deep share by third of the night {np.round(thirds, 2)}  first REM after {rem_lat:.1f} h")
        print("      " + "".join("WLDR"[np.bincount(st[i:i + 10], minlength=4).argmax()] for i in range(0, len(st), 10)))


if __name__ == "__main__":
    main()
