# WHOOP official API (backup route to cloud history)

Status: untested for an ended membership. WHOOP docs don't say; community posts suggest access may pause after
cancellation. The in-app CSV export (requested 2026-12-02) is the primary route. Fallback: privacy@whoop.com data request.

## Setup (the user does this themselves, with their own WHOOP login)
- developer.whoop.com → create Team → create App → scopes
  `read:recovery read:cycles read:sleep read:workout read:profile read:body_measurement offline`,
  redirect URI e.g. `http://localhost:8080/callback` (must match exactly). Gives Client ID + Secret.
- OAuth: `https://api.prod.whoop.com/oauth/oauth2/auth`, token `.../oauth/oauth2/token`; `state` 8 chars; access token
  ~1 h; `offline` gives a refresh token (each refresh rotates both).

## Endpoints (v2), paging `limit` ≤ 25 + `nextToken`; 100 req/min, 10,000/day
- `/v2/cycle`: strain, kilojoule, avg/max HR, step_count (since Sep 2026)
- `/v2/recovery`: recovery_score, resting_heart_rate, hrv_rmssd_milli, spo2_percentage, skin_temp_celsius
- `/v2/activity/sleep`: stage_summary (in-bed / awake / light / SWS / REM ms, cycles, disturbances), sleep_needed
  (baseline / debt / strain / nap parts), respiratory_rate, performance / consistency / efficiency %, nap flag
- `/v2/activity/workout`: strain, HR, kJ, zone_durations (0–5), sport, distance, altitude
- `/v2/user/measurement/body`: current height / weight / max HR

## API vs export
- Export only: journal entries.
- API only: sleep-need breakdown, disturbance / cycle counts, step_count, score_state, max HR.
- Neither: continuous HR or per-epoch sleep stages (we get those from the band ourselves).

## Existing dump tools
- whoop-mcp (MIT): full v2 history → SQLite / CSV, localhost redirect: https://github.com/AshwanthramKL/whoop-mcp
- mywhoop (Apache-2.0, Go): https://github.com/karl-cardenas-coding/mywhoop
