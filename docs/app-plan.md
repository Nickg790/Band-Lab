# iPhone app plan

## Goal
Everything WHOOP showed (recovery, sleep, strain, calories, workouts, HRV, RHR, respiratory rate, skin temp, SpO2,
trends, journal), plus what WHOOP didn't do well, in a fast native app. Own design: a familiar daily layout
(three dials: sleep / recovery / strain, then the day's metrics, then trends), not a copy of WHOOP's branding.

## Architecture
```
Band ──BLE──▶ iPhone app (SwiftUI, native)
               ├─ BandLink: bond, history sync (while the WHOOP token lasts), live HR + R-R (standard 0x2A37, always)
               ├─ Engine: nightly metrics, strain, calories, recovery, sleep stages (same methods as analysis.py)
               ├─ Store: SQLite (GRDB) — summaries forever, raw seconds for the last 30 days
               ├─ Apple Health: HR, HRV, RHR, sleep, respiratory rate, SpO2, workouts, energy
               └─ Uploader: compressed daily raw files + summaries ──▶ cloud
Cloud (cheap/free tier) ──▶ full raw archive for learning, web dashboard, nightly Claude briefing
PC lab (this folder) ──▶ model training (recovery, sleep stages, calories) → models shipped into the app
```

## Phone storage budget
- Raw R18: 124 B/s ≈ 10.7 MB/day; compressed ≈ 2–3 MB/day.
- Phone keeps 30 days of raw (≈ 60–90 MB) + summaries forever (≈ 2 KB/day → under 1 MB/year). Settings slider for the
  raw window. Older raw lives only in the cloud archive (and can be pulled back for re-analysis).
- Cloud archive ≈ 1 GB/year compressed.

## Smoothness
- UI reads only precomputed daily summaries; charts never touch raw seconds.
- Sync, decoding and scoring run on a background actor; UI updates from small change notifications.
- Live view keeps a 10-minute ring buffer in memory.

## Robust to the WHOOP data lock (see data-lock.md)
- While the token is valid: overnight history sync gives the full signal set.
- After it expires: the app stays connected all night via the standard heart-rate service (HR + R-R). Metrics from
  HR + R-R keep working (HRV, RHR, respiratory rate, strain, calories, HR-based sleep). Skin temp / SpO2 / motion stop.
  The phone's own motion sensors can partly stand in for band motion.

## Sleep stages ("lab-grade" path)
1. Pretrain on public datasets that pair wrist HR / motion with lab polysomnography (e.g. the open PhysioNet
   Apple Watch + PSG set by Walch et al.; DREAMT on PhysioNet with wrist PPG/accel/temp, access terms to check).
2. Personalize on 573 nights of WHOOP light/deep/REM totals from the export (and nights where we have both raw band
   data and WHOOP's totals) so our nightly totals match WHOOP's.
3. Validate honestly: per-night error vs WHOOP; true lab-grade claims would need a sleep-lab night.

## Calories
Fit HR-based energy expenditure (BMR + activity from HR reserve) on the overlap between band HR and WHOOP's daily
calories; needs age, sex, height, weight.

## Build and install (no Mac)
- Apple Developer Program ($99/yr): TestFlight installs, no 7-day expiry, HealthKit + background Bluetooth.
- GitHub (free): code + cloud Mac builds (GitHub Actions) that upload to TestFlight.
- Protocol: MIT-licensed Whoop5Protocol Swift package (wearable5.0). BLE lessons from my-whoop / NOOP
  (write-with-response bonding trigger, subscribe after bond, resubscribe after state restoration, pending connect()
  as the scheduler).

## Milestones
1. Skeleton app: connect, live HR/HRV screen, bond, history sync into SQLite.
2. Today screen (three dials) + night/day details from the engine.
3. Background overnight sync + Apple Health.
4. Cloud upload + web dashboard + morning briefing.
5. Models from the PC lab: recovery, sleep stages, calories, journal insights, illness warning, smart alarm.
