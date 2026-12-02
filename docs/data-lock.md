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
