# The firmware 50.43.x data lock (our band: 50.43.2.0)

Sources: https://github.com/OpenStrap/edge/issues/673 (open), DarioDML/OpenHoop docs/band.md. Read 2026-12-02.

- On 50.43.x the band releases history and its own live-HR stream only while it holds a WHOOP-signed token
  (JWT, bound to the band, written by the WHOOP app with commands 155–159). Reported validity about 45 days.
- With the token present, third-party clients work normally (ours does: full history download on 2026-12-02).
- Users whose membership lapsed still got data weeks later, so the cut-off seems to be token expiry, not
  membership end. Exact expiry date of OUR token is unknown.
- After expiry, reported: the band still answers commands and keeps recording to flash, but sends no history and no
  WHOOP live HR. The **standard Bluetooth Heart Rate Service (0x180D / 0x2A37) keeps working, with R-R intervals,
  no bond needed**.
- We do not try to capture, replay, forge or bypass the token, and we don't flash firmware.

## What this means for the build
1. Pull everything off the band now while the token is valid (sync + backfill ~3 weeks).
2. Design the phone app so it keeps working after the lock:
   - Primary long-term signal: standard HR + R-R over 0x2A37, streamed live and kept connected all night.
     That still gives HR, HRV (RMSSD), resting HR, respiratory rate from R-R, strain, HR-based sleep detection.
   - Lost after the lock: skin temperature, SpO2, band motion / band_state, buffered history (gaps when the phone is
     out of range are permanent).
   - While the token lasts: also use the WHOOP channel for history + the richer data.
3. Use the 2-year WHOOP export to calibrate our own models (sleep staging, recovery) on HR + R-R inputs.

## Our band, December 2026 (from the phone database, bandlab.sqlite)
- History came off normally until **2026-12-10 00:51 UTC**. At that moment the band logged `BOOT` and `RTC_LOST`:
  it restarted and lost its clock. It then ran on a year-2000 clock (906 events stamped 2000-01-01..04) until the app
  set the time again; real 2026 timestamps resume on Dec 19.
- No history has been released since the reset. Commands are answered, so this matches the token lock above
  (a reset band without a fresh WHOOP token), not a broken band.
- Dec 3–14 have almost no live heart rate either (the phone was rarely connected); Dec 15–19 have 13–21 h a day of
  standard heart rate. Those gaps can't be recovered: what the band holds in flash stays locked.
- The only legitimate way to unlock history again is the official WHOOP app syncing the band (it writes a new token).
  We still don't capture, replay, forge or bypass the token.

## What we can still get
- Standard heart rate + R-R (0x2A37), every second the phone is connected: HR, HRV, resting HR, strain, HR sleep.
  About half of those seconds carry R-R intervals.
- Workouts logged in the Train tab: peak heart rate per set, heart-rate drop in the first minute of rest, zones,
  strain and calories per workout (docs/train.md).
- A fresh WHOOP data export (Account › Data export in the WHOOP app or web) to extend `whoop_days` past 2026-11-21.
- The official WHOOP API (docs/whoop-api-notes.md) while a membership is active.

