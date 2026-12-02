"""Sleep-stage estimate (awake / light / deep / REM per 30-s epoch): twin of the app, calibration, before/after check.

Two steps, so the per-epoch source can be swapped:
  1. probability source, per epoch [wake, light, deep, REM]:
     * primary: the lab-trained tree model (lab/psg_train.py, bundled as ios/BandLab/Resources/stage_model.json);
     * fallback: an interpretable heuristic from band HRV / heart rate (only its thresholds and the awake heart-rate
       surge are calibrated, so its pooled stage shares match the long-term WHOOP averages in `whoop_cycles`).
  2. structure on top: out of bed = awake; a ~90-min sleep-cycle model anchored at sleep onset (deep early in each
     cycle and in the first third of the night, REM at the end of each cycle, more and longer later, none / little
     in the first hour) - a LIGHT prior for the model (then its own Viterbi), full weight for the heuristic (then a
     duration-aware Viterbi); bout clean-up (deep / REM >= 5 min, light gaps < 3 min merged); and each night's deep /
     REM share pulled toward the person's usual WHOOP split when it is extreme.
No night has both band data and WHOOP / lab stage labels, so per-epoch accuracy on this band is unknown.

The iPhone twin is `ios/BandLab/Engine/SleepStages.swift`; keep the two in step (method notes: lab/SLEEP_STAGES.md).
The previous version (v1: per-epoch thresholds + majority-vote smoothing) is kept below for the before/after print.

Usage:  python lab/sleep_stages.py --db path/to/band.db
Prints aggregates only (fractions, bout counts, thresholds); nothing is written to disk.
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
BASELINE_EPOCHS = 120       # 60-min local baseline for heart rate and HRV

# Awake rule (movement first, then a heart-rate surge with some movement)
AWAKE_STATE_FRAC = 0.5      # >= half of the epoch's seconds not in band state SLEEP
MOVE_G = 0.05               # epoch peak dynamic acceleration that counts as a movement

# Sleep-cycle model (v2)
CYCLE_MIN_CHOICES = (80, 85, 90, 95, 100, 105, 110)   # cycle length fitted per night from the signals
CYCLE_FIT_PENALTY = 0.02    # per minute away from 90, per asleep epoch: prefer 90 min unless the signals disagree
REM_LATENCY_H = 1.0         # no REM in the first hour after sleep onset (typical first REM 70-120 min)
DEEP_CENTER, DEEP_HALF = 0.35, 0.35     # deep bump over cycle phase 0 ... 0.7, peak at 0.35
REM_W0, REM_W_STEP, REM_W_MAX = 0.15, 0.08, 0.45   # REM window = last 15 % of cycle 1, +8 % per cycle, max 45 %
REM_EDGE = 0.08             # soft edge of the REM window (fraction of a cycle)
DEEP_FULL_F, DEEP_ZERO_F = 1 / 3, 0.6   # deep weight 1 in the first third of the night, 0 from 60 % on
P_DEEP_AMP, P_DEEP_LATE = 2.0, 2.5      # deep prior = 2*bump*weight - 1 - 2.5*(1 - weight): +1 ... -3.5
P_REM_AMP = 3.0             # REM prior = 3*bump*(0.4 + 0.6 f) - 1: -1 outside the window, +0.2 ... +2 inside

# Decoder (v2)
SWITCH_PENALTY = 2.0        # cost of each change between sleep stages (hysteresis)
DEEP_REM_PENALTY = 6.0      # direct deep <-> REM switches are rare physiologically
MIN_DEEP_EP = 10            # deep bouts >= 5 min
MIN_REM_EP = 10             # REM bouts >= 5 min
MIN_LIGHT_EP = 2            # light runs >= 1 min
TYPICAL_BOUT_EP = 20        # deep / REM bouts shorter than 10 min pay SHORT_BOUT_PENALTY (typical 10-40 min)
SHORT_BOUT_PENALTY = 3.0
MERGE_GAP_EP = 6            # light gaps < 3 min between two deep (or two REM) bouts are merged into them

# Per-night totals (v2): shares of asleep time pulled toward the WHOOP averages when extreme
SHRINK_FREE = 0.05          # deviations up to 5 points from the average are kept as measured
SHRINK_K = 0.5              # half of any larger deviation is kept
DEEP_RANGE = (0.15, 0.35)
REM_RANGE = (0.12, 0.30)

WHOOP_LIGHT, WHOOP_DEEP, WHOOP_REM = 0.476, 0.309, 0.215

NEG = -1e12

# Lab-trained model (primary probability source when bundled): trees exported by lab/psg_train.py
MODEL_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ios", "BandLab", "Resources",
                          "stage_model.json")
MODEL_PRIOR_WEIGHT = 0.35   # cycle priors are only a light nudge on top of the model's log-probabilities
MODEL_REM_EARLY = 3.0       # log-penalty on REM in the first hour after sleep onset (soft: a strong model can win)
AWAKE_RULE_BOOST = 1.5      # log-boost of wake where the band's awake rule fires (in bed)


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
    acc_sum = np.zeros(n); acc_n = np.zeros(n)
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
            acc_sum[i] += a; acc_n[i] += 1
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
                move=np.where(acc_n > 0, acc_sum / np.maximum(acc_n, 1), np.nan),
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


def signals(f, sc):
    """Signal-only parts of the scores (z units, no time prior)."""
    z = lambda x, k: np.nan_to_num((x - sc[k][0]) / sc[k][1], nan=0.0)
    rmz, devz = z(f["rm_dev"], "rm_dev"), z(f["hr_dev"], "hr_dev")
    relz, sdz = z(f["hr_rel"], "hr_rel"), z(f["hr_sd"], "hr_sd")
    # deep: HRV up, heart rate down and steady (locally and vs the night's low)
    deep = rmz - devz - 0.5 * sdz - 0.5 * relz
    # REM: heart rate irregular and a bit up, HRV down
    rem = sdz + 0.5 * devz - 0.5 * rmz
    return deep, rem


def awake_raw(f, hr_wake):
    """Awake if out of bed, mostly not in band state SLEEP, or moving with heart rate well above the night's low."""
    move = f["acc"] >= MOVE_G
    near_move = move.copy()
    near_move[1:] |= move[:-1]
    near_move[:-1] |= move[1:]
    surge = np.nan_to_num(f["hr_rel_epoch"], nan=0) >= hr_wake
    return (~f["in_bed"]) | (f["ns_frac"] >= AWAKE_STATE_FRAC) | (near_move & surge)


def run_lengths(st):
    runs = []
    for s in st:
        if runs and runs[-1][0] == s:
            runs[-1] = (s, runs[-1][1] + 1)
        else:
            runs.append((int(s), 1))
    return runs


# ------------------------------------------------------------------ v2

# The stager is split in two so another per-epoch model can be plugged in:
#   1. a probability source: per 30-s epoch [wake, light, deep, REM] probabilities (rows sum to 1). Here the
#      heuristic below; later e.g. a model trained on sleep-lab data (lab/psg_train.py).
#   2. decode_night / Night: wake = P(wake) >= 0.5 (smoothed), then the cycle priors are added to the deep / REM
#      log-odds vs light, and the Viterbi decoder + per-night share check produce the stages.

def heuristic_probs(f, sc, hr_wake, th_deep, th_rem):
    """Heuristic probability source: wake from the awake rule (0/1), sleep stages from a softmax of
    (light 0, deep signal - th_deep, REM signal - th_rem), so log(P(deep) / P(light)) = deep signal - th_deep."""
    sig_d, sig_r = signals(f, sc)
    w = np.where(awake_raw(f, hr_wake), 1.0 - 1e-6, 1e-6)
    ex = np.exp(np.stack([np.zeros_like(sig_d), sig_d - th_deep, sig_r - th_rem], axis=1))
    sleep = ex / ex.sum(axis=1, keepdims=True) * (1 - w)[:, None]
    return np.column_stack([w, sleep])


def awake_mask(f, hr_wake):
    return smooth_awake(awake_raw(f, hr_wake), f["in_bed"])


def smooth_awake(raw, in_bed):
    """No 30-s flicker: single awake epochs inside sleep -> asleep (unless out of bed),
    then single asleep epochs between awake ones -> awake."""
    aw = np.array(raw, dtype=bool) | ~in_bed
    n = len(aw)
    for i in range(1, n - 1):
        if aw[i] and not aw[i - 1] and not aw[i + 1] and in_bed[i]:
            aw[i] = False
    for i in range(1, n - 1):
        if not aw[i] and aw[i - 1] and aw[i + 1]:
            aw[i] = True
    return aw


def deep_bump(phase):
    """0..1, peak at DEEP_CENTER of the cycle, zero outside DEEP_CENTER +- DEEP_HALF."""
    d = np.minimum(1.0, np.abs(phase - DEEP_CENTER) / DEEP_HALF)
    return 0.5 + 0.5 * np.cos(np.pi * d)


def rem_bump(phase, k):
    """0..1 over the REM window at the end of cycle k (window grows by REM_W_STEP per cycle)."""
    w = np.minimum(REM_W_MAX, REM_W0 + REM_W_STEP * k)
    # 1 inside the window, cosine fall-off over +-REM_EDGE around its edges
    d = np.clip((np.abs(phase - (1 - w / 2)) - (w / 2 - REM_EDGE)) / (2 * REM_EDGE), 0.0, 1.0)
    return 0.5 + 0.5 * np.cos(np.pi * d)


def cycle_priors(t_h, frac, cycle_min):
    """Additive priors (score units) from time since sleep onset t_h, fraction of the sleep period frac and cycle
    length: deep early in each cycle and in the first third of the night; REM at the end of each cycle, more and
    longer later in the night; no REM in the first hour."""
    c = cycle_min / 60
    k = np.floor(t_h / c)
    phase = t_h / c - k
    wd = np.clip((DEEP_ZERO_F - frac) / (DEEP_ZERO_F - DEEP_FULL_F), 0.0, 1.0)
    deep = P_DEEP_AMP * deep_bump(phase) * wd - 1 - P_DEEP_LATE * (1 - wd)
    rem = P_REM_AMP * rem_bump(phase, k) * (0.4 + 0.6 * frac) - 1
    rem = np.where(t_h < REM_LATENCY_H, NEG, rem)
    return deep, rem


def night_clock(aw):
    """Sleep onset (first asleep epoch), sleep-period length in epochs, and per-epoch t (h) / fraction."""
    asleep = np.flatnonzero(~aw)
    n = len(aw)
    if len(asleep) == 0:
        return 0, n, np.zeros(n), np.zeros(n)
    i0, i1 = asleep[0], asleep[-1]
    span = i1 - i0 + 1
    rel = np.arange(n) - i0 + 0.5
    return i0, span, np.maximum(0.0, rel * EPOCH_S / 3600), np.clip(rel / span, 0.0, 1.0)


def fit_cycle(sig_d, sig_r, aw, t_h, frac):
    """Cycle length (80-110 min) whose deep/REM timing best matches the night's signals; prefers 90 min."""
    a = ~aw
    if a.sum() < 20:
        return 90
    sd = sig_d - sig_d[a].mean()
    sr = sig_r - sig_r[a].mean()
    best, best_v = 90, None
    for cm in CYCLE_MIN_CHOICES:
        pd_, pr_ = cycle_priors(t_h, frac, cm)
        pr_ = np.where(pr_ <= NEG / 2, -1.0, pr_)
        v = float((sd[a] * pd_[a]).sum() + (sr[a] * pr_[a]).sum()) - CYCLE_FIT_PENALTY * abs(cm - 90) * a.sum()
        if best_v is None or v > best_v:
            best, best_v = cm, v
    return best


# Viterbi states: 0 awake; light chain L0 ... L0+MIN_LIGHT_EP-1; deep chain D0 ... D0+TYPICAL_BOUT_EP-1; REM chain
# R0 ... R0+TYPICAL_BOUT_EP-1. State j of a chain = (j+1)-th epoch of the bout; the last state repeats. A bout may end
# from state >= its minimum (paying SHORT_BOUT_PENALTY if it is shorter than TYPICAL_BOUT_EP) or at a forced awakening.
L0 = 1
D0 = L0 + MIN_LIGHT_EP
R0 = D0 + TYPICAL_BOUT_EP
N_STATES = R0 + TYPICAL_BOUT_EP


def state_stage(s):
    return 0 if s == 0 else 1 if s < D0 else 2 if s < R0 else 3


def _best_exit(prev, c0, min_ep):
    """Best way to end a deep / REM bout after this epoch: (state, score minus short-bout penalty)."""
    b, v = -1, NEG
    for j in range(min_ep - 1, TYPICAL_BOUT_EP):
        x = prev[c0 + j] - (SHORT_BOUT_PENALTY if j < TYPICAL_BOUT_EP - 1 else 0.0)
        if x > v:
            b, v = c0 + j, x
    return b, v


def _argmax(cand):
    b, v = cand[0]
    for s, x in cand[1:]:
        if x > v:
            b, v = s, x
    return b, v


def viterbi(e_deep, e_rem, aw):
    """Best stage path: sum of per-epoch scores (light 0, deep e_deep, REM e_rem) minus SWITCH_PENALTY per change
    between sleep stages (DEEP_REM_PENALTY for deep <-> REM) and SHORT_BOUT_PENALTY per deep / REM bout under 10 min, with
    minimum bout lengths. Awake epochs are forced (and may cut any bout short)."""
    n = len(aw)
    P = SWITCH_PENALTY
    Lm, Dm, Rm = D0 - 1, R0 - 1, N_STATES - 1       # last (repeating) state of each chain
    prev = [NEG] * N_STATES
    prev[0] = 0.0
    back = np.zeros((n, N_STATES), dtype=np.int16)
    for i in range(n):
        cur = [NEG] * N_STATES
        bp = back[i]
        if aw[i]:
            b = 0
            for s in range(1, N_STATES):
                if prev[s] > prev[b]:
                    b = s
            cur[0] = prev[b]; bp[0] = b
        else:
            ed, er = e_deep[i], e_rem[i]
            dx, dxv = _best_exit(prev, D0, MIN_DEEP_EP)
            rx, rxv = _best_exit(prev, R0, MIN_REM_EP)
            # light (score 0): from awake (free) or after a deep / REM bout
            b, v = _argmax(((0, prev[0]), (dx, dxv - P), (rx, rxv - P)))
            cur[L0] = v; bp[L0] = b
            for s in range(L0 + 1, D0):
                cur[s] = prev[s - 1]; bp[s] = s - 1
            if prev[Lm] > cur[Lm]:
                cur[Lm] = prev[Lm]; bp[Lm] = Lm
            # deep
            b, v = _argmax(((Lm, prev[Lm] - P), (0, prev[0] - P), (rx, rxv - DEEP_REM_PENALTY)))
            cur[D0] = v + ed; bp[D0] = b
            for s in range(D0 + 1, R0):
                cur[s] = prev[s - 1] + ed; bp[s] = s - 1
            if prev[Dm] + ed > cur[Dm]:
                cur[Dm] = prev[Dm] + ed; bp[Dm] = Dm
            # REM
            b, v = _argmax(((Lm, prev[Lm] - P), (0, prev[0] - P), (dx, dxv - DEEP_REM_PENALTY)))
            cur[R0] = v + er; bp[R0] = b
            for s in range(R0 + 1, N_STATES):
                cur[s] = prev[s - 1] + er; bp[s] = s - 1
            if prev[Rm] + er > cur[Rm]:
                cur[Rm] = prev[Rm] + er; bp[Rm] = Rm
        prev = cur
    s = 0
    for k in range(1, N_STATES):
        if prev[k] > prev[s]:
            s = k
    out = np.zeros(n, dtype=int)
    for i in range(n - 1, -1, -1):
        out[i] = state_stage(s)
        s = back[i][s]
    return out


def cleanup(st, in_bed):
    """Merge short light gaps between two bouts of the same stage, then deep / REM runs still shorter than the
    minimum (only possible next to an awakening) become light."""
    out = st.copy()
    runs = run_lengths(out)
    pos = 0
    for k, (s, L) in enumerate(runs):
        if s == 1 and 0 < k < len(runs) - 1 and L < MERGE_GAP_EP and runs[k - 1][0] == runs[k + 1][0] \
                and runs[k - 1][0] in (2, 3):
            out[pos:pos + L] = runs[k - 1][0]
        pos += L
    pos = 0
    for s, L in run_lengths(out):
        if (s == 2 and L < MIN_DEEP_EP) or (s == 3 and L < MIN_REM_EP):
            out[pos:pos + L] = 1
        pos += L
    out[~in_bed] = 0
    return out


class Night:
    """One night's per-epoch probabilities [wake, light, deep, REM] turned into decoder inputs. prior_weight scales
    the cycle priors (1 for the heuristic; lower it for a model that already uses time of night)."""

    def __init__(self, probs, in_bed, prior_weight=1.0):
        p = np.maximum(np.asarray(probs, dtype=float), 1e-12)
        self.in_bed = in_bed
        self.aw = smooth_awake(p[:, 0] >= 0.5, in_bed)
        self.l_d = np.log(p[:, 2] / p[:, 1])        # deep log-odds vs light
        self.l_r = np.log(p[:, 3] / p[:, 1])        # REM log-odds vs light
        _, _, t_h, frac = night_clock(self.aw)
        self.cycle_min = fit_cycle(self.l_d, self.l_r, self.aw, t_h, frac)
        pd_, pr_ = cycle_priors(t_h, frac, self.cycle_min)
        self.prior_d = prior_weight * pd_
        self.prior_r = np.where(pr_ <= NEG / 2, NEG, prior_weight * pr_)

    def decode(self, bias_d=0.0, bias_r=0.0):
        e_d = self.l_d + self.prior_d + bias_d
        e_r = self.l_r + self.prior_r + bias_r
        return cleanup(viterbi(e_d, e_r, self.aw), self.in_bed)


def shares(st):
    asleep = max(1, int((st > 0).sum()))
    return (st == 2).sum() / asleep, (st == 3).sum() / asleep


def shrink(raw, avg, lo, hi):
    """Per-night target share: deviations up to SHRINK_FREE are kept, half of the rest, then clamped to [lo, hi]."""
    d = raw - avg
    if abs(d) > SHRINK_FREE:
        d = math.copysign(SHRINK_FREE + SHRINK_K * (abs(d) - SHRINK_FREE), d)
    return min(hi, max(lo, avg + d))


def solve_bias(fn, target, it=14, lo=-4.0, hi=4.0):
    """Bias (score units) at which the increasing (but stepwise: whole bouts flip) share fn(bias) is closest to
    target; bisection, keeping the best value tried."""
    best, best_err = 0.0, abs(fn(0.0) - target)
    for _ in range(it):
        m = (lo + hi) / 2
        v = fn(m)
        if abs(v - target) < best_err:
            best, best_err = m, abs(v - target)
        if v < target:
            lo = m
        else:
            hi = m
    return best


def stage_night(night, usual=(WHOOP_DEEP, WHOOP_REM)):
    """Final v2 stages: decode as is, then (only if this night's deep / REM share is far from the person's usual
    WHOOP split) shift the deep / REM log-odds so the shares land on their shrunk targets."""
    st = night.decode()
    d, r = shares(st)
    td, tr = shrink(d, usual[0], *DEEP_RANGE), shrink(r, usual[1], *REM_RANGE)
    if abs(td - d) < 0.005 and abs(tr - r) < 0.005:
        return st
    bd = br = 0.0
    for _ in range(2):
        if abs(shares(night.decode(bd, br))[0] - td) >= 0.005:
            bd = solve_bias(lambda b: shares(night.decode(b, br))[0], td)
        if abs(shares(night.decode(bd, br))[1] - tr) >= 0.005:
            br = solve_bias(lambda b: shares(night.decode(bd, b))[1], tr)
    return night.decode(bd, br)


# ------------------------------------------------------------------ lab-trained model (primary source)

def load_model(path=MODEL_PATH):
    """Bundled tree model (same JSON the app ships), or None. Nodes become arrays for fast evaluation."""
    if not os.path.exists(path):
        return None
    m = json.load(open(path))
    m["np_trees"] = [[np.array(nodes, dtype=float) for nodes in it] for it in m["trees"]]
    return m


def model_probs(m, hr, move):
    """Per-epoch [wake, light, deep, REM] from the lab model; twin of SleepStageModel.probabilities. Features come
    from lab/psg_train.py so they cannot drift from training."""
    import sys
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from psg_train import features
    n = len(hr)
    X, names = features(np.arange(n) * EPOCH_S, np.asarray(hr, float), np.asarray(move, float))
    col = {k: X[:, j] for j, k in enumerate(names)}
    Xm = np.column_stack([col[k] for k in m["features"]])
    s = np.tile(np.array(m["baseline"], float), (n, 1))
    rows = np.arange(n)
    for it in m["np_trees"]:
        for c, nd in enumerate(it):          # columns: feature, threshold, left, right, leaf, value, missing-left
            p = np.zeros(n, dtype=int)
            while True:
                leaf = nd[p, 4] > 0
                if leaf.all():
                    break
                x = Xm[rows, nd[p, 0].astype(int)]
                left = np.where(np.isnan(x), nd[p, 6] > 0, x <= nd[p, 1])
                p = np.where(leaf, p, np.where(left, nd[p, 2], nd[p, 3]).astype(int))
            s[:, c] += nd[p, 5]
    e = np.exp(s - s.max(axis=1, keepdims=True))
    return e / e.sum(axis=1, keepdims=True)


def model_smooth(p, stay):
    """Twin of SleepStageModel.smooth (4-state Viterbi, `stay` probability per epoch)."""
    import sys
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from psg_train import viterbi_smooth
    return viterbi_smooth(p, stay)


class ModelNight:
    """Model probabilities with the structure rules as a light prior on top (not a replacement):
    out of bed = awake; the band's awake rule boosts wake; cycle priors x MODEL_PRIOR_WEIGHT nudge deep / REM;
    REM in the first hour is penalised (soft). Then the model's own Viterbi and the bout clean-up."""

    def __init__(self, probs, in_bed, awake_rule, stay=0.92):
        lp = np.log(np.maximum(np.asarray(probs, float), 1e-9))
        lp[:, 0] += np.where(awake_rule & in_bed, AWAKE_RULE_BOOST, 0.0)
        self.lp, self.in_bed, self.stay = lp, in_bed, stay
        pw = np.exp(lp[:, 0]) / np.exp(lp).sum(axis=1)
        self.aw = smooth_awake(pw >= 0.5, in_bed)
        _, _, t_h, frac = night_clock(self.aw)
        self.cycle_min = fit_cycle(lp[:, 2] - lp[:, 1], lp[:, 3] - lp[:, 1], self.aw, t_h, frac)
        pd_, pr_ = cycle_priors(t_h, frac, self.cycle_min)
        self.prior_d = MODEL_PRIOR_WEIGHT * pd_
        self.prior_r = np.where(pr_ <= NEG / 2, -MODEL_REM_EARLY, MODEL_PRIOR_WEIGHT * pr_)

    def probs(self, bias_d=0.0, bias_r=0.0):
        lp = self.lp.copy()
        lp[:, 2] += self.prior_d + bias_d
        lp[:, 3] += self.prior_r + bias_r
        p = np.exp(lp - lp.max(axis=1, keepdims=True))
        p /= p.sum(axis=1, keepdims=True)
        p[~self.in_bed] = [1.0, 0.0, 0.0, 0.0]
        return p

    def decode(self, bias_d=0.0, bias_r=0.0):
        return cleanup(model_smooth(self.probs(bias_d, bias_r), self.stay), self.in_bed)


# ------------------------------------------------------------------ v1 (previous version, for before/after only)

V1 = dict(th_deep=1.193, th_rem=1.357, hr_wake=12.96, w_time=0.8, cycle_h=1.5)


def stage_night_v1(f, sc):
    sig_d, sig_r = signals(f, sc)
    t_h = f["t_h"]
    phase = (t_h % V1["cycle_h"]) / V1["cycle_h"]
    pd_ = (0.5 + 0.5 * np.cos(2 * np.pi * (phase - 0.30))) * np.exp(-t_h / 3.5)
    pr_ = (0.5 + 0.5 * np.cos(2 * np.pi * (phase - 0.85))) * (1 - np.exp(-t_h / 2.0))
    deep = sig_d + V1["w_time"] * 4 * (pd_ - 0.25)
    rem = np.where(t_h < REM_LATENCY_H, -99.0, sig_r + V1["w_time"] * 4 * (pr_ - 0.25))
    st = np.where(deep >= V1["th_deep"], 2, np.where(rem >= V1["th_rem"], 3, 1))
    st = np.where(awake_raw(f, V1["hr_wake"]), 0, st)
    n = len(st); out = st.copy()
    for i in range(n):
        if st[i] == 0:
            continue
        w = st[max(0, i - 4):i + 5]; w = w[w != 0]
        out[i] = 1 + int(np.argmax([(w == k).sum() for k in (1, 2, 3)]))
    for _ in range(2):
        runs = run_lengths(out); pos = 0
        for k, (s, L) in enumerate(runs):
            if L < (2 if s == 0 else 4) and k > 0:
                out[pos:pos + L] = runs[k - 1][0]
                runs[k] = (runs[k - 1][0], L)
            pos += L
    out[~f["in_bed"]] = 0
    return out


# ------------------------------------------------------------------ calibration and report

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


def describe(label, st, f):
    a, l, d, r = fractions([st], [f])
    asleep = np.flatnonzero(st > 0)
    print(f"    {label:24s}: awake {a:.2f}  light {l:.2f}  deep {d:.2f}  REM {r:.2f}  restorative {d + r:.2f}")
    if len(asleep) == 0:
        return
    seg = st[asleep[0]:asleep[-1] + 1]          # sleep onset .. final wake, split in thirds
    m = len(seg)
    for code, name in ((2, "deep"), (3, "REM")):
        bouts = [L / 2 for s, L in run_lengths(seg) if s == code]
        tot = max(1, (seg == code).sum())
        thirds = [(seg[k * m // 3:(k + 1) * m // 3] == code).sum() / tot for k in range(3)]
        bl = f"median {np.median(bouts):4.1f}  min {min(bouts):4.1f}  max {max(bouts):4.1f} min" if bouts else ""
        print(f"      {name:4s} bouts {len(bouts):2d}  {bl:38s} share by third {np.round(thirds, 2)}")
    first_rem = np.flatnonzero(seg == 3)
    if len(first_rem):
        print(f"      first REM {first_rem[0] / 120:.1f} h after sleep onset")
    print("      " + "".join("WLDR"[np.bincount(st[i:i + 10], minlength=4).argmax()] for i in range(0, len(st), 10)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=os.environ.get("BANDLAB_DB", "data/band.db"))
    args = ap.parse_args()
    rows, cyc = load_rows(args.db)
    L, D, R, W, S, B = cyc.T
    print(f"WHOOP long-term ({len(cyc)} nights, ratio of sums): light {L.sum() / S.sum():.3f}  "
          f"deep {D.sum() / S.sum():.3f}  REM {R.sum() / S.sum():.3f}  of asleep;  awake {W.sum() / B.sum():.3f} "
          f"of WHOOP in-bed  (constants: {WHOOP_LIGHT} / {WHOOP_DEEP} / {WHOOP_REM})")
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

    def awake_frac(x):
        aw = sum(int((awake_mask(f, x) & f["in_bed"]).sum()) for f in feats)
        return aw / sum(int(f["in_bed"].sum()) for f in feats)
    hr_wake = round(bisect(awake_frac, target_awake, 0, 60, increasing=False, it=30), 2)

    def heuristic_nights(th_deep, th_rem):
        return [Night(heuristic_probs(f, sc, hr_wake, th_deep, th_rem), f["in_bed"]) for f in feats]

    # pooled thresholds on the plain decode (no per-night shrink), so the average night needs no correction
    th_deep, th_rem = 0.0, 0.0
    for _ in range(3):
        th_deep = bisect(lambda x: fractions([nt.decode() for nt in heuristic_nights(x, th_rem)], feats)[2],
                         WHOOP_DEEP, -4, 4, increasing=False, it=16)
        th_rem = bisect(lambda x: fractions([nt.decode() for nt in heuristic_nights(th_deep, x)], feats)[3],
                        WHOOP_REM, -4, 4, increasing=False, it=16)
    th_deep, th_rem = round(th_deep, 3), round(th_rem, 3)
    ns = heuristic_nights(th_deep, th_rem)
    print(f"v2 thresholds: deep {th_deep:.3f}  REM {th_rem:.3f}  awake HR surge {hr_wake:.2f} bpm  "
          f"(cycle lengths {[nt.cycle_min for nt in ns]} min)")

    usual = (D.sum() / S.sum(), R.sum() / S.sum())       # the app uses the imported WHOOP days the same way
    runs = [("before (v1)", [stage_night_v1(f, sc) for f in feats]),
            ("heuristic v2", [stage_night(nt, usual) for nt in ns])]
    model = load_model()
    if model is None:
        print("lab model not found at", MODEL_PATH, "- heuristic only")
    else:
        mp = [model_probs(model, f["hr"], f["move"]) for f in feats]
        stay = model.get("viterbi_stay", 0.92)
        plain = []
        for p, f in zip(mp, feats):
            p = p.copy(); p[~f["in_bed"]] = [1, 0, 0, 0]
            plain.append(np.where(f["in_bed"], model_smooth(p, stay), 0))
        mns = [ModelNight(p, f["in_bed"], awake_raw(f, hr_wake), stay) for p, f in zip(mp, feats)]
        runs += [("model only", plain), ("model + structure (app)", [stage_night(nt, usual) for nt in mns])]
        print(f"model + structure: cycle lengths {[nt.cycle_min for nt in mns]} min")
    for label, sts in runs:
        aw, li, de, re_ = fractions(sts, feats)
        print(f"pooled {label:24s}: awake {aw:.3f} of in-bed;  light {li:.3f}  deep {de:.3f}  REM {re_:.3f} of asleep")
    for k, (g, f) in enumerate(zip(nights, feats)):
        print(f"  {dt.datetime.fromtimestamp(g[0][0]):%Y-%m-%d %H:%M}  {f['in_bed'].sum() / 120:4.1f} h in bed")
        for label, sts in runs:
            describe(label, sts[k], f)


if __name__ == "__main__":
    main()
