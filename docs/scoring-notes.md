# Scoring notes (from wearable5.0, MIT)

Source: `wearable5.0/re/score_formulas.py`, `re/SCORE_MODELS.md`, `python/whoop5/experimental.py`,
`re/validate_own_strap.py`. All fitted on ONE wearer over 18–22 nights: refit constants on our own WHOOP export.

## Nightly signals from R18 (1 Hz)
- **Sleep periods**: second is asleep if `band_state == SLEEP`. 300 s centred majority vote; merge asleep runs with gaps
  ≤ 600 s; drop periods < 1200 s; periods < 2 h apart = one night. Onset lags WHOOP by ~14.1 min (subtract). Wake within
  ~9.6 min. Asleep time ≈ in-bed × 0.95.
- **HRV (RMSSD)**: 5-min buckets from onset; concatenate `rr_ms`; keep 300–2000 ms beats; drop successive diffs ≥ 200 ms;
  need ≥ 10 diffs. Nightly HRV = **median** of bucket RMSSDs (1.6 ms off WHOOP, r 0.89).
- **Resting HR**: per 5-min bucket, mean of HR 25–230 with ≥ 150 valid s; RHR = **min** bucket. Reads ~4.6 bpm (4.9 on fw
  50.43.2) below WHOOP: add the offset before using it in recovery.
- **Respiratory rate**: clean R-R (as above, diff vs previous raw beat); 60 s windows with ≥ 20 beats; resample 4 Hz;
  detrend; Hann; DFT 0.1–min(0.5, beat rate/2) Hz step 0.005, power × f²; peak × 60; nightly median (0.16/min off).
- **Skin temp**: nightly mean of non-zero `skin_temp_c` (0.08 °C off). Deviation = tonight − mean of previous nights.
  Sensor settles over the first hour on the wrist.
- **SpO2**: measured 30 s every 1200 s while asleep (R18 byte 82: 70–100 = %, else status code). Window = run of non-zero
  seconds with gaps ≤ 2 s; window value = median of ≥ 5 valid s; nightly = **mean** of windows (0.53 % off).
  Our `r18.spo2` keeps only valid %, so group by the 1200 s schedule (raw bytes are kept in `records`).

## Scores
- **Day strain (DS-E)**: per-minute mean HR over the cycle; L = Σ e^(0.065·(HR_min − 100)) over minutes with HR ≥ 94;
  strain = 0.78115·L^0.40855. 0.13 off on cardio days; skiing / weightlifting read 1.3–1.8 low.
- **Workout zones (ZR-1)**: % of heart-rate reserve, (HR − rest)/(maxHR − rest); edges 40/60/70/80/90. rest ≈ 58 (fit
  50–65 by grid search), maxHR from WHOOP.
- **Sleep need** = baseline + debt + strain_need − nap_asleep.
  - baseline ≈ previous night − ~284 ms/day (personal start ≈ 7.73 h).
  - debt = max(0, min(7,668,000, ⌊f·(need − asleep)⌋)) from last scored main sleep; f = 9/14 if REM > 6.8e6 ms else 1/2
    (rule not settled).
  - strain_need(s) = 25995.162137·s^0.728090984·e^(0.167421361·s) ms (reads high above s ≈ 13).
- **Sleep performance** = 94.81929 − 4.67893·(asleep/need)^−2.88390 + 0.23588·(consistency − 80) [− stress term, pass 0].
  Consistency 0 → 80.
- **Recovery (REC-L)**: B = exp((5.0265·ln 103.2555 + Σ ln HRV_prev)/(5.0265 + n));
  z = 1.57883 + 2.45494·ln(HRV/B) + 0.20044·(SP − mean SP_prev)/10 − 0.11481·(RHR_whoop_scale − 60);
  recovery = 100/(1 + e^−z). ~4.3 points off in leave-one-out, but runs high after the freeze (a term is missing).
  Seed HRV / SP history from `physiological_cycles.csv`.

## Gaps
- **No sleep staging** (light/deep/REM) exists anywhere: we would have to build it (HR, HRV, motion features) and can
  train it against the stage minutes in our 2-year WHOOP export.
- Sleep consistency and "sleep stress" are not computed: consistency is easy to compute ourselves from onset/wake times.
