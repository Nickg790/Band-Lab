# Sleep stages (estimate)

`lab/sleep_stages.py` (twin, calibration, before/after report) and `ios/BandLab/Engine/SleepStages.swift` (the app)
are twins: keep the constants in step.

**What it is.** An estimate of awake / light / deep / REM per 30-second epoch. It is **not** validated on this band:
no night has both band data and WHOOP or sleep-lab stage labels, so per-epoch accuracy here is unknown. Stage minutes
shown in the app are estimates.

## v2 (Dec 2026): two steps

**1. Probability source** — per epoch `[wake, light, deep, REM]` (rows sum to 1). Swappable.

- **Primary: lab-trained model** (`SleepStageModel`, `lab/psg_train.py`, bundled `stage_model.json`). Gradient-boosted
  trees on heart rate + movement, trained on 31 PhysioNet sleep-lab nights (Apple Watch, technician-scored);
  leave-one-person-out 59 % of epochs right across 4 stages, kappa 0.36. Inputs from the band: mean bpm per epoch and
  mean per-second `dynamicAccelG` per epoch (NaN when missing).
- **Fallback (model not bundled): heuristic.** Deep signal = z(HRV vs 60-min local median) − z(HR vs local) −
  ½z(HR irregularity) − ½z(HR vs night low); REM signal = z(irregularity) + ½z(HR vs local) − ½z(HRV) (rolling 5 min,
  fixed pooled scales). Probabilities: wake from the awake rule (below); sleep stages = softmax(light 0,
  deep signal − **−0.512**, REM signal − **0.568**). *Calibrated* so the pooled band shares match the WHOOP averages.

**Awake rule** (band): out of the band's sleep periods, ≥ 50 % of the epoch's seconds not band state SLEEP, or movement
(peak ≥ 0.05 g in this or a neighbouring epoch) with heart rate ≥ **11.22** bpm above the night's low (*calibrated*:
5 % of in-bed epochs awake, matching asleep = 95 % of in-bed used elsewhere in the app). Single-epoch awake / asleep
flicker is smoothed away. Out of bed is always awake.

**2. Structure on top of the probabilities**

- **Cycle model**, anchored at sleep onset (first asleep epoch). Cycle length 80–110 min (5-min steps), chosen per
  night as the one whose deep / REM timing best matches the night's deep / REM log-odds, with a small pull to 90 min.
  - Deep prior: raised-cosine bump over cycle phase 0–0.7 (peak 0.35), weight 1 in the first third of the night,
    falling linearly to 0 at 60 % of the sleep period: +1 … −1 early, −3.5 in the last part of the night.
  - REM prior: window at the end of each cycle, 15 % of cycle 1, +8 % per cycle (max 45 %), soft edges, scaled by
    0.4 + 0.6 × night fraction: −1 outside, +0.2 … +2 inside. REM periods therefore grow through the night.
  - First hour after sleep onset: no REM (heuristic) / −3 log-penalty (model; a confident model can still win).
- **Lab model path (the app's default):** log-probabilities + **0.35 ×** the cycle priors (a light nudge, not an
  override) + 1.5 wake log-boost where the band's awake rule fires; then the model's own 4-state Viterbi
  (`SleepStageModel.smooth`, stay 0.92).
- **Heuristic path:** log-odds + full-weight priors, decoded by a duration-aware Viterbi: 2.0 per stage switch (6.0 for
  direct deep ↔ REM), deep / REM bouts ≥ 5 min and +3.0 if shorter than 10 min, light runs ≥ 1 min.
- **Clean-up (both):** light gaps < 3 min between two deep (or two REM) bouts are merged into them; deep / REM bouts
  still < 5 min become light.
- **Per-night totals (both):** the night's deep and REM shares of asleep time are compared with the person's usual
  WHOOP split (app: ratio of sums over the imported WHOOP days with stage minutes, ≥ 14 nights, else 30.9 % deep /
  21.5 % REM). Deviations up to 5 points are kept as measured; beyond that half the extra is kept; then deep is clamped
  to **15–35 %** and REM to **12–30 %**. If the target differs from the decoded share, that night's deep / REM log-odds
  are shifted (bisection) until the shares match (to within one bout). **This is a deliberate shrink toward the
  person's usual split, so extreme nights are reported less extreme than the raw signals suggest** — WHOOP's own nights
  for this person range 20–48 % deep and 12–30 % REM (5th–95th percentile), so a true outlier night is under-reported.

## Before / after on the PC band data (5 nights, Nov 26 – Dec 2 2026, 4354 in-bed epochs)

Pooled shares of asleep time (awake = share of in-bed):

| version | awake | light | deep | REM |
|---|---|---|---|---|
| v1 (thresholds + majority vote) | 5.1 % | 47.6 % | 30.9 % | 21.5 % |
| v2 heuristic (fallback) | 4.9 % | 46.7 % | 31.3 % | 22.1 % |
| lab model only | 9.5 % | 63.6 % | 19.1 % | 17.3 % |
| **v2 lab model + structure (app)** | 10.5 % | 59.6 % | 22.0 % | 18.5 % |

Per night, v1 → v2 app:

- deep bouts per night 8–13 (median 6–9 min) → 2–5 (median 9.5–42 min); REM bouts 10–14 (median 4–6.5 min) → 4–5
  (median 10.5–18.5 min, longest 20–44 min);
- share of the night's deep in the first / last third: 38–64 % / 9–28 % → 78–100 % / 0 %;
- deep 27–37 % → 16–32 %, REM 17–26 % → 14–26 %.

The model puts less deep than WHOOP reports for this person (WHOOP long-term 30.9 %); the per-night shrink pulls
very low nights partly back (e.g. model 11 % → 19 %). Whether the model or WHOOP is closer to the truth for this
person is unknown.

## In the app

Stage minutes = each stage's share of the asleep epochs × the night's asleep time, so light + deep + REM equals the
asleep time shown elsewhere; awake = in bed − asleep. Restorative % = (deep + REM) / asleep. The hypnogram is stored
on the night as run-length pairs (stage, epochs); `Result.source` says which probability source was used. Re-run the
script as more band nights accumulate and copy any new heuristic thresholds into `SleepStages.swift`.

```
python lab/sleep_stages.py --db path/to/band.db      # prints aggregates only
```
