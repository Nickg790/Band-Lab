"""Import a WHOOP CSV data export (any app language) into data/band.db as whoop_* tables.

  python import_export.py data/whoop_export_2026_12_02

Columns are mapped by position (the export's column order is fixed; headers are localized), with a column-count check.
Re-running replaces the whoop_* tables, so a newer export can simply be imported again.
"""
import csv
import glob
import os
import sqlite3
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DB = os.path.join(HERE, "data", "band.db")

SLEEP_COLS = ["sleep_onset", "wake_onset", "sleep_performance", "resp_rate", "asleep_min", "in_bed_min", "light_min",
              "deep_min", "rem_min", "awake_min", "sleep_need_min", "sleep_debt_min", "sleep_efficiency",
              "sleep_consistency"]
CYCLE = ["cycle_start", "cycle_end", "tz"]
TABLES = {
    # table: (file-name patterns, columns in export order)
    "whoop_cycles": (["physiological_cycles"], CYCLE + ["recovery", "rhr", "hrv", "skin_temp_c", "spo2", "day_strain",
                     "energy_cal", "max_hr", "avg_hr"] + SLEEP_COLS),
    "whoop_sleeps": (["sleeps", "sommeil", "schlaf", "sueño"], CYCLE + SLEEP_COLS + ["nap"]),
    "whoop_workouts": (["workouts", "entra", "training", "entrenamientos"], CYCLE + ["start", "end", "duration_min",
                       "activity", "strain", "energy_cal", "max_hr", "avg_hr", "zone1_pct", "zone2_pct", "zone3_pct",
                       "zone4_pct", "zone5_pct", "gps"]),
    "whoop_journal": (["journal"], CYCLE + ["question", "answered_yes", "notes"]),
}
TEXT = {"cycle_start", "cycle_end", "tz", "sleep_onset", "wake_onset", "start", "end", "activity", "question",
        "notes", "nap", "gps", "answered_yes"}


def find(folder, patterns):
    for f in glob.glob(os.path.join(folder, "*.csv")):
        name = os.path.basename(f).lower()
        if any(p in name for p in patterns):
            return f
    return None


def value(col, v):
    if col in TEXT:
        return v or None
    try:
        return float(v.replace(",", ".")) if v != "" else None
    except ValueError:
        return None


def main(folder):
    db = sqlite3.connect(DB, timeout=60)
    for table, (patterns, cols) in TABLES.items():
        path = find(folder, patterns)
        if not path:
            print(f"{table}: no file found")
            continue
        with open(path, encoding="utf-8-sig", newline="") as fh:
            rows = list(csv.reader(fh))
        header, body = rows[0], [r for r in rows[1:] if any(r)]
        if len(header) != len(cols):
            sys.exit(f"{os.path.basename(path)}: expected {len(cols)} columns, found {len(header)}: {header}")
        db.execute(f"DROP TABLE IF EXISTS {table}")
        db.execute(f"CREATE TABLE {table} ({', '.join(c + (' TEXT' if c in TEXT else ' REAL') for c in cols)})")
        db.executemany(f"INSERT INTO {table} VALUES ({','.join('?' * len(cols))})",
                       [[value(c, v) for c, v in zip(cols, r)] for r in body])
        print(f"{table}: {len(body)} rows from {os.path.basename(path)}")
    db.commit()

    first, last, n = db.execute("SELECT MIN(cycle_start), MAX(cycle_start), COUNT(*) FROM whoop_cycles").fetchone()
    print(f"\ncycles {n}: {first} .. {last}")
    for label, sql in [
        ("recovery avg", "AVG(recovery)"), ("HRV avg (ms)", "AVG(hrv)"), ("resting HR avg", "AVG(rhr)"),
        ("sleep perf avg %", "AVG(sleep_performance)"), ("asleep avg (h)", "AVG(asleep_min)/60"),
        ("day strain avg", "AVG(day_strain)")]:
        v = db.execute(f"SELECT {sql} FROM whoop_cycles").fetchone()[0]
        print(f"  {label}: {v:.1f}" if v is not None else f"  {label}: -")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "data", "whoop_export_2026_12_02"))
