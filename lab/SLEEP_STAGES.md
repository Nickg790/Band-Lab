# Sleep stages (estimate)

`lab/sleep_stages.py` (calibration) and `ios/BandLab/Engine/SleepStages.swift` (the app) are twins.

**What it is.** A hand-designed, interpretable heuristic that labels each 30-second epoch awake / light / deep / REM
from band signals. It is **not** a trained or validated classifier: no night has both raw band data and WHOOP stage
labels, so per-epoch accuracy is unknown. Only the thresholds were calibrated, so that averaged over the available
band nights the stage shares of asleep time equal this person's long-term WHOOP averages. Individual nights still
vary with the signals.

**Targets** (WHOOP export, 553 nights, ratio of sums): light 47.6 %, deep 30.9 %, REM 21.5 % of asleep time.
Awake: 5 % of band in-bed epochs, because the app already counts asleep = 95 % of band in-bed time (fitted to
WHOOP's asleep time earlier).

**Calibrated on** 5 band nights (Nov 26 – Dec 2 2026, 4354 in-bed epochs). Pooled result: awake 5.1 % of in-bed;
light 47.5 %, deep 30.9 %, REM 21.5 % of asleep. Per night: deep 27–37 %, REM 17–26 %, restorative (deep + REM)
47–58 %; deep is concentrated in the first half of the night and first REM comes 1.2–2.4 h after onset.

## Method (per epoch)

1. **Awake** if outside the band's sleep periods, if ≥ 50 % of the epoch's seconds are not band state SLEEP, or if the
   band moved (peak dynamic acceleration ≥ 0.05 g in this or a neighbouring epoch) with heart rate ≥ 12.96 bpm above
   the night's low (5th percentile of epoch heart rates). *Calibrated: 12.96 bpm.*
2. **Features**, rolling over 5 min (epochs i−4 … i+5): RMSSD of the beat-to-beat intervals, mean heart rate and its
   epoch-to-epoch SD. HRV and heart rate are compared with 60-min centred rolling medians (removes the slow overnight
   drift), heart rate also with the night's low. Each is z-scored with fixed pooled scales
   (mean, SD): HRV log-ratio (−0.001, 0.13), HR vs local (1.061, 2.617), HR vs night low (6.065, 4.507),
   HR irregularity (2.231, 2.263). Missing features count as 0.
3. **Priors** from time since onset *t* (h) and cycle phase φ = (t mod 1.5 h)/1.5 h:
   deep = (½ + ½cos 2π(φ − 0.30))·e^(−t/3.5), REM = (½ + ½cos 2π(φ − 0.85))·(1 − e^(−t/2)).
4. **Scores**: deep = z(HRV) − z(HR local) − ½z(HR irregularity) − ½z(HR vs low) + 3.2·(prior − 0.25);
   REM = z(HR irregularity) + ½z(HR local) − ½z(HRV) + 3.2·(prior − 0.25), and no REM in the first hour.
   Deep if deep score ≥ **1.193**, else REM if REM score ≥ **1.357**, else light. *Both calibrated.*
5. **Smoothing** (no 30-s flicker): 9-epoch majority vote among the sleep stages (ties → light, then deep); then
   runs shorter than 1 min (awake) or 2 min (sleep stages) take the previous run's stage (two passes).

## In the app

Stage minutes = each stage's share of the asleep epochs × the night's asleep time, so light + deep + REM equals the
asleep time shown elsewhere; awake = in bed − asleep. Restorative % = (deep + REM) / asleep. The hypnogram is stored
on the night as run-length pairs (stage, epochs). Re-run the script as more band nights accumulate and copy the new
thresholds and scales into `SleepStages.swift`.

```
python lab/sleep_stages.py --db path/to/band.db      # prints aggregates only
```
