# Band Lab

Personal toolkit for a WHOOP 5.0 band without a subscription.

- `ios/` — the iPhone app (SwiftUI). Built on GitHub's cloud Macs by `.github/workflows/ios.yml`; each build is
  published as a Release with an unsigned `BandLab.ipa` that SideStore installs with a free Apple ID.
  Tabs: Today, Live, Train (workout coach, docs/train.md), Trends, More (morning check-in, alarm, settings).
- `probe.py`, `download.py` — PC tools: read-only band probe and full history download into `data/band.db`.
- `analysis.py`, `models.py`, `report.py` — nightly metrics, recovery model trained on the WHOOP export, HTML report.
- `import_export.py` — imports the WHOOP CSV export.
- `docs/` — protocol, scoring, data-lock and app notes.

Protocol decoding uses the MIT-licensed wearable5.0 library (`vendor/whoop5`, `ios/Packages/Whoop5Protocol`).
Not affiliated with WHOOP, Inc. Not a medical device. Only read commands are sent to the band.
`data/` (personal health data) is git-ignored.
