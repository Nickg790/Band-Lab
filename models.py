"""Models learned from the WHOOP export: recovery (and helpers shared by the report and, later, the app).

Recovery: gradient-boosted trees on WHOOP's own nightly inputs (HRV, resting HR, sleep performance,
respiratory rate, skin temp) relative to rolling personal baselines; trained on the WHOOP export,
then applied to nights we compute from raw band data.
"""
from __future__ import annotations

import datetime as dt
import math
import sqlite3

import numpy as np
from sklearn.ensemble import HistGradientBoostingRegressor

WINDOWS = (7, 14, 30, 60)
FEATURES = [f"{k}_{w}" for w in WINDOWS for k in ("lnhrv_d", "hrv_z", "rhr_d", "resp_d", "temp_d", "sp_d")] +     ["lnhrv", "rhr", "resp", "temp", "spo2", "asleep_h", "strain_prev", "weekday", "sp"]
PARAMS = dict(max_iter=500, learning_rate=0.03, max_leaf_nodes=15, l2_regularization=1.0, random_state=0)


def whoop_nights(db: sqlite3.Connection) -> list[dict]:
    rows = db.execute("SELECT cycle_start, recovery, hrv, rhr, sleep_performance, resp_rate, skin_temp_c, spo2, "
                      "asleep_min, day_strain FROM whoop_cycles WHERE hrv > 0 ORDER BY cycle_start").fetchall()
    out = []
    for start, rec, hrv, rhr, sp, resp, temp, spo2, asleep, strain in rows:
        t = dt.datetime.strptime(start, "%Y-%m-%d %H:%M:%S").timestamp()
        out.append({"t": t, "source": "whoop", "recovery": rec, "hrv": hrv, "rhr": rhr, "sp": sp, "resp": resp,
                    "temp": temp, "spo2": spo2, "asleep_h": (asleep or 0) / 60 or None, "strain": strain})
    return out


def features(series: list[dict]) -> np.ndarray:
    """Per night: inputs relative to rolling personal baselines (7/14/30/60 nights before it) plus raw levels.
    Only inputs we can also compute from the band are used, so the model transfers to band nights."""
    def col(k):
        return np.array([np.nan if s.get(k) is None else s[k] for s in series], float)
    hrv, rhr, sp, resp, temp, spo2, asleep, strain = (col(k) for k in
                                                       ("hrv", "rhr", "sp", "resp", "temp", "spo2", "asleep_h", "strain"))
    lnhrv = np.log(hrv)

    def roll(x, i, w, fn):
        s = x[max(0, i - w):i]
        s = s[np.isfinite(s)]
        return fn(s) if len(s) >= 3 else np.nan

    X = np.full((len(series), len(FEATURES)), np.nan)
    for i, s in enumerate(series):
        f = {}
        for w in WINDOWS:
            m = roll(lnhrv, i, w, np.mean)
            f[f"lnhrv_d_{w}"] = lnhrv[i] - m
            f[f"hrv_z_{w}"] = (lnhrv[i] - m) / (roll(lnhrv, i, w, np.std) + 1e-3)
            f[f"rhr_d_{w}"] = rhr[i] - roll(rhr, i, w, np.mean)
            f[f"resp_d_{w}"] = resp[i] - roll(resp, i, w, np.mean)
            f[f"temp_d_{w}"] = temp[i] - roll(temp, i, w, np.mean)
            f[f"sp_d_{w}"] = sp[i] - roll(sp, i, w, np.mean)
        f.update(lnhrv=lnhrv[i], rhr=rhr[i], resp=resp[i], temp=temp[i], spo2=spo2[i], asleep_h=asleep[i],
                 strain_prev=strain[i - 1] if i else np.nan, sp=sp[i],
                 weekday=dt.datetime.fromtimestamp(s["t"]).weekday())
        X[i] = [f[k] for k in FEATURES]
    return X


def train_recovery(db: sqlite3.Connection) -> tuple[HistGradientBoostingRegressor, dict]:
    """Train on WHOOP nights. Accuracy = expanding-window time-series CV over the most recent 40 % (4 folds):
    each fold is predicted by a model trained only on nights before it."""
    nights = [n for n in whoop_nights(db) if n["recovery"] is not None and n["sp"] is not None]
    X, y = features(nights), np.array([n["recovery"] for n in nights], float)
    k0 = int(len(y) * 0.6)
    errs = []
    for fold in np.array_split(np.arange(k0, len(y)), 4):
        m = HistGradientBoostingRegressor(**PARAMS).fit(X[:fold[0]], y[:fold[0]])
        errs += list(np.abs(m.predict(X[fold]) - y[fold]))
    err = np.array(errs)
    stats = {"test_nights": int(len(err)), "mae": float(err.mean()), "within3": float(np.mean(err <= 3)),
             "within5": float(np.mean(err <= 5)), "train_nights": int(k0)}
    return HistGradientBoostingRegressor(**PARAMS).fit(X, y), stats


def sleep_performance_est(asleep_min: float, need_min: float, consistency: float) -> float:
    """wearable5.0 SP-C2 form, clipped to 0-100."""
    c = consistency or 80
    v = 94.81929 - 4.67893 * (asleep_min / need_min) ** -2.88390 + 0.23588 * (c - 80)
    return max(0.0, min(100.0, v))


def welch_p(a: np.ndarray, b: np.ndarray) -> float:
    """Two-sided Welch t-test p-value (normal approximation for the tail; fine for n >= 10)."""
    va, vb = a.var(ddof=1) / len(a), b.var(ddof=1) / len(b)
    if va + vb == 0:
        return 1.0
    t = (a.mean() - b.mean()) / math.sqrt(va + vb)
    return math.erfc(abs(t) / math.sqrt(2))


def journal_effects(db: sqlite3.Connection, min_each: int = 10) -> list[dict]:
    """Effect of each journal behaviour on that cycle's recovery / HRV / resting HR.

    WHOOP files a journal answer under the cycle whose recovery it affects (the answer is about the day before that
    morning), so the same cycle is used. Two views: the raw yes-minus-no difference with a Welch p-value, and an
    adjusted effect from one regression over all behaviours together plus the 30-day recovery baseline and weekend,
    so behaviours that tend to happen together (alcohol + going out + late meal) are separated.
    """
    cyc = db.execute("SELECT cycle_start, recovery, hrv, rhr FROM whoop_cycles ORDER BY cycle_start").fetchall()
    rec_series = np.array([np.nan if c[1] is None else c[1] for c in cyc], float)
    base = {c[0]: (np.nanmean(rec_series[max(0, i - 30):i]) if i else np.nan) for i, c in enumerate(cyc)}
    by = {c[0]: c for c in cyc}
    ans: dict[str, dict[str, bool]] = {}
    for cs, q, yes in db.execute("SELECT cycle_start, question, answered_yes FROM whoop_journal"):
        if cs in by and by[cs][1] is not None:
            ans.setdefault(q, {})[cs] = yes == "true"
    qs = [q for q, a in ans.items() if min_each <= sum(a.values()) <= len(a) - min_each]
    out = []
    for q in qs:
        a = ans[q]
        res = {"q": q.replace("\xa0", " ").strip(), "ny": sum(a.values()), "nn": len(a) - sum(a.values())}
        for col, key in ((1, "diff"), (2, "hrv"), (3, "rhr")):
            y = np.array([by[c][col] for c, v in a.items() if v and by[c][col] is not None], float)
            n = np.array([by[c][col] for c, v in a.items() if not v and by[c][col] is not None], float)
            res[key] = float(y.mean() - n.mean()) if len(y) and len(n) else None
            if key == "diff":
                res["p"] = welch_p(y, n)
        out.append(res)
    # adjusted: recovery ~ all behaviours + baseline + weekend (unanswered -> that behaviour's usual rate)
    days = sorted({c for q in qs for c in ans[q]} & {c for c in base if np.isfinite(base[c])})
    if len(days) > len(qs) + 10:
        rate = {q: np.mean(list(ans[q].values())) for q in qs}
        X = np.array([[1.0, base[d], float(dt.datetime.strptime(d, "%Y-%m-%d %H:%M:%S").weekday() >= 5)]
                      + [float(ans[q][d]) if d in ans[q] else rate[q] for q in qs] for d in days])
        y = np.array([by[d][1] for d in days], float)
        beta, *_ = np.linalg.lstsq(X, y, rcond=None)
        resid = y - X @ beta
        sigma2 = resid @ resid / max(1, len(y) - X.shape[1])
        se = np.sqrt(np.diag(sigma2 * np.linalg.pinv(X.T @ X)))
        for j, q in enumerate(qs):
            b, s = beta[3 + j], se[3 + j]
            for r in out:
                if r["q"] == q.replace("\xa0", " ").strip():
                    r["adj"], r["adj_p"] = float(b), math.erfc(abs(b / s) / math.sqrt(2)) if s > 0 else 1.0
    out.sort(key=lambda r: r.get("adj_p", r["p"]))
    return out
