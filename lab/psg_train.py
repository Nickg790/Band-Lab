"""Train a 4-stage sleep model (wake / light / deep / REM) on real sleep-lab (PSG) data and test it honestly.

Data: PhysioNet "Motion and heart rate from a wrist-worn wearable and labeled sleep from polysomnography"
(Walch et al. 2019): 31 people, Apple Watch heart rate + 3-axis acceleration, stages scored by sleep technicians
every 30 s. Download it to data/psg/extracted (git-ignored).

Only signals the WHOOP band also provides are used: heart rate and wrist movement, plus time of night.
Every feature is relative to the person's own night (z-scores / percentiles), so the different sensors line up.
Accuracy = leave-one-subject-out (each person is scored by a model that never saw them).

  python lab/psg_train.py data/psg/extracted/<dataset folder>      -> prints accuracy, writes lab/out/stage_model.json
"""
import json
import os
import sys

import numpy as np
from sklearn.ensemble import HistGradientBoostingClassifier
from sklearn.metrics import accuracy_score, cohen_kappa_score, confusion_matrix

EPOCH = 30
CLASSES = ["wake", "light", "deep", "rem"]
STAGE_MAP = {0: 0, 1: 1, 2: 1, 3: 2, 4: 2, 5: 3}       # PSG: 0 wake, 1 N1, 2 N2, 3 N3, 4 N4, 5 REM
WINDOWS = (5, 11, 21, 41)                               # centred windows in epochs (2.5, 5.5, 10.5, 20.5 min)


def load_subject(root, sid):
    lab = np.loadtxt(os.path.join(root, "labels", f"{sid}_labeled_sleep.txt"))
    hr = np.loadtxt(os.path.join(root, "heart_rate", f"{sid}_heartrate.txt"), delimiter=",")
    mo = np.loadtxt(os.path.join(root, "motion", f"{sid}_acceleration.txt"))
    lab = lab[lab[:, 1] >= 0]
    t = lab[:, 0]
    y = np.array([STAGE_MAP.get(int(s), -1) for s in lab[:, 1]])
    keep = y >= 0
    t, y = t[keep], y[keep]
    # per-epoch mean HR (interpolate gaps) and movement = std of acceleration magnitude in the epoch
    hr = hr[(hr[:, 0] >= t[0] - 600) & (hr[:, 0] <= t[-1] + 600)]
    hr_e = np.interp(t + EPOCH / 2, hr[:, 0], hr[:, 1]) if len(hr) > 10 else np.full(len(t), np.nan)
    mo = mo[(mo[:, 0] >= t[0]) & (mo[:, 0] <= t[-1] + EPOCH)]
    mag = np.sqrt((mo[:, 1:4] ** 2).sum(1))
    idx = np.searchsorted(t, mo[:, 0], side="right") - 1
    act = np.zeros(len(t))
    for k in range(len(t)):
        sel = mag[idx == k]
        act[k] = np.std(sel) if len(sel) > 5 else np.nan
    return t, y, hr_e, act


def roll(x, w, fn):
    out = np.full(len(x), np.nan)
    h = w // 2
    for i in range(len(x)):
        s = x[max(0, i - h):i + h + 1]
        s = s[np.isfinite(s)]
        if len(s):
            out[i] = fn(s)
    return out


def features(t, hr, act):
    """Same features the app computes from band data (keep in sync with SleepStageModel.swift)."""
    n = len(t)
    def z(x):
        m, s = np.nanmedian(x), np.nanstd(x) + 1e-6
        return (x - m) / s
    def pct(x):
        order = np.argsort(np.argsort(np.nan_to_num(x, nan=np.nanmedian(x))))
        return order / max(1, n - 1)
    act_l = np.log1p(np.nan_to_num(act, nan=0) * 100)
    hz = z(hr)
    F = {
        "hr_z": hz, "hr_pct": pct(hr), "act_z": z(act_l), "act_pct": pct(act_l),
        "frac_night": np.arange(n) / max(1, n - 1), "mins": np.arange(n) * EPOCH / 60,
    }
    for w in WINDOWS:
        F[f"hr_mean_{w}"] = roll(hz, w, np.mean)
        F[f"hr_std_{w}"] = roll(hz, w, np.std)
        F[f"act_mean_{w}"] = roll(F["act_z"], w, np.mean)
        F[f"act_max_{w}"] = roll(F["act_z"], w, np.max)
    F["hr_diff"] = np.concatenate([[0], np.diff(np.nan_to_num(hz))])
    names = list(F)
    return np.column_stack([F[k] for k in names]), names


def viterbi_smooth(proba, stay=0.92):
    """Hidden-Markov smoothing: stages persist; jumps between stages cost probability (removes flicker)."""
    k = proba.shape[1]
    T = np.full((k, k), (1 - stay) / (k - 1)); np.fill_diagonal(T, stay)
    lp, lT = np.log(proba + 1e-9), np.log(T)
    score = lp[0].copy(); back = np.zeros(proba.shape, int)
    for i in range(1, len(proba)):
        cand = score[:, None] + lT
        back[i] = cand.argmax(0)
        score = cand.max(0) + lp[i]
    path = np.zeros(len(proba), int); path[-1] = score.argmax()
    for i in range(len(proba) - 1, 0, -1):
        path[i - 1] = back[i, path[i]]
    return path


def main(root):
    sids = sorted({f.split("_")[0] for f in os.listdir(os.path.join(root, "labels"))})
    data = {}
    for sid in sids:
        try:
            t, y, hr, act = load_subject(root, sid)
            X, names = features(t, hr, act)
            data[sid] = (X, y)
        except Exception as e:
            print("skip", sid, e)
    print(f"{len(data)} subjects, {sum(len(v[1]) for v in data.values())} epochs")
    params = dict(max_iter=150, learning_rate=0.08, max_leaf_nodes=15, l2_regularization=1.0, random_state=0,
                  class_weight="balanced")
    ys, raw, smooth = [], [], []
    for sid in data:
        tr = [s for s in data if s != sid]
        Xtr = np.vstack([data[s][0] for s in tr]); ytr = np.concatenate([data[s][1] for s in tr])
        m = HistGradientBoostingClassifier(**params).fit(Xtr, ytr)
        p = m.predict_proba(data[sid][0])
        ys.append(data[sid][1]); raw.append(p.argmax(1)); smooth.append(viterbi_smooth(p))
    y, r, s = np.concatenate(ys), np.concatenate(raw), np.concatenate(smooth)
    for label, pred in (("raw", r), ("smoothed", s)):
        print(f"{label}: accuracy {accuracy_score(y, pred)*100:.1f}%  kappa {cohen_kappa_score(y, pred):.2f}")
    cm = confusion_matrix(y, s, labels=range(4))
    print("confusion (rows = lab, cols = model):", CLASSES)
    for i, row in enumerate(cm):
        print(f"  {CLASSES[i]:>5}", row, f"recall {row[i]/max(1,row.sum())*100:.0f}%")
    true_frac = np.bincount(y, minlength=4) / len(y); pred_frac = np.bincount(s, minlength=4) / len(s)
    print("stage share lab vs model:", {c: f"{a*100:.0f}% vs {b*100:.0f}%" for c, a, b in zip(CLASSES, true_frac, pred_frac)})

    final = HistGradientBoostingClassifier(**params).fit(np.vstack([v[0] for v in data.values()]),
                                                          np.concatenate([v[1] for v in data.values()]))
    os.makedirs(os.path.join(os.path.dirname(__file__), "out"), exist_ok=True)
    export(final, names, os.path.join(os.path.dirname(__file__), "out", "stage_model.json"),
           metrics={"accuracy": float(accuracy_score(y, s)), "kappa": float(cohen_kappa_score(y, s)),
                    "subjects": len(data)})


def export(model, names, path, metrics):
    """Trees as plain JSON (feature index, threshold, children, leaf value) for the Swift evaluator."""
    trees = []
    for it in model._predictors:
        per_class = []
        for pred in it:
            nodes = pred.nodes
            per_class.append([[int(n["feature_idx"]), float(n["num_threshold"]), int(n["left"]), int(n["right"]),
                               bool(n["is_leaf"]), float(n["value"]), bool(n["missing_go_to_left"])] for n in nodes])
        trees.append(per_class)
    baseline = model._baseline_prediction.ravel().tolist()
    json.dump({"features": names, "classes": CLASSES, "baseline": baseline, "trees": trees, "windows": WINDOWS,
               "epoch_s": EPOCH, "viterbi_stay": 0.92, "metrics": metrics}, open(path, "w"))
    print("wrote", path, f"({os.path.getsize(path)//1024} KB)")


if __name__ == "__main__":
    main(sys.argv[1])
