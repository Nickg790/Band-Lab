"""Put the WHOOP history into a built BandLab.ipa, so it never goes to GitHub.

  python lab/inject_whoop.py <BandLab.ipa> [physiological_cycles.csv]

Writes Payload/BandLab.app/whoop_days.json (same fields as WhoopDay in Models.swift). The app loads it on launch.
The IPA is unsigned; the installer (iloader) signs the whole app, this file included.
"""
import csv
import json
import os
import shutil
import sys
import tempfile
import zipfile

FIELDS = {"recovery": 3, "rhr": 4, "hrv": 5, "skinTemp": 6, "spo2": 7, "strain": 8, "calories": 9, "maxHR": 10,
          "avgHR": 11, "sleepPerformance": 14, "respRate": 15, "asleepMin": 16, "inBedMin": 17, "lightMin": 18,
          "deepMin": 19, "remMin": 20, "awakeMin": 21}


def days_from_csv(path):
    rows = list(csv.reader(open(path, encoding="utf-8-sig", newline="")))
    out = {}
    for r in rows[1:]:
        if len(r) < 26 or len(r[0]) < 10:
            continue
        d = {"day": (r[13] or r[0])[:10]}
        for k, i in FIELDS.items():
            try:
                d[k] = float(r[i].replace(",", "."))
            except ValueError:
                pass
        out[d["day"]] = d                      # one per morning; later rows win (same as INSERT OR REPLACE)
    return [out[k] for k in sorted(out)]


def main(ipa, csv_path):
    days = days_from_csv(csv_path)
    blob = json.dumps(days, separators=(",", ":")).encode()
    tmp = tempfile.mktemp(suffix=".ipa", dir=os.path.dirname(os.path.abspath(ipa)))
    with zipfile.ZipFile(ipa) as src, zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as dst:
        app = next(n.split("/")[1] for n in src.namelist() if n.startswith("Payload/") and n.count("/") >= 2)
        target = f"Payload/{app}/whoop_days.json"
        for item in src.infolist():
            if item.filename != target:
                dst.writestr(item, src.read(item.filename))
        dst.writestr(target, blob)
    shutil.move(tmp, ipa)
    print(f"added {len(days)} WHOOP days ({days[0]['day']} .. {days[-1]['day']}, {len(blob)//1024} KB) to {ipa}")


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else
         os.path.join(here, "..", "data", "whoop_export_2026_12_02", "physiological_cycles.csv"))
