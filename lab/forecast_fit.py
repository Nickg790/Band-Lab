"""Illness-episode labels + early-warning model + recovery forecast, fitted on the WHOOP export (PC only).

Prints coefficients for the app (Engine/Forecast.swift). Personal data stays in data/ (git-ignored)."""
import csv, sys
import numpy as np

path = sys.argv[1] if len(sys.argv) > 1 else "data/whoop_export_2026_12_02/physiological_cycles.csv"
r = list(csv.reader(open(path, encoding="utf-8-sig")))[1:]
def f(x):
    try: return float(x)
    except ValueError: return np.nan
A = np.array([[f(c) for c in x[3:26]] for x in r])[::-1]
rec, rhr, hrv, skin, resp, perf, asleep = A[:, 0], A[:, 1], A[:, 2], A[:, 3], A[:, 12], A[:, 11], A[:, 13]
n = len(A)

def med(x, k=60):
    out = np.full(n, np.nan)
    for i in range(n):
        w = x[max(0, i - k):i]; w = w[~np.isnan(w)]
        if len(w) >= 10: out[i] = np.median(w)
    return out
rb, hb, sb, qb = med(rhr), med(hrv), med(skin), med(resp)
d_rhr, d_hrv, d_skin, d_resp = rhr - rb, np.log(hrv / hb), skin - sb, resp - qb

# sick day: clearly off on BOTH heart signals (resting HR up, HRV down)
sick = (d_rhr >= 6) & (d_hrv <= np.log(0.75))
# episodes: runs of sick days (allow 1-day gaps)
eps = []; i = 0
while i < n:
    if sick[i]:
        j = i
        while j + 1 < n and (sick[j + 1] or (j + 2 < n and sick[j + 2])): j += 1
        eps.append((i, j)); i = j + 1
    else: i += 1
eps = [(a, b) for a, b in eps if b - a + 1 >= 2]      # one bad night isn't an illness
lens = [b - a + 1 for a, b in eps]
print("days", n, "sick days", int(sick.sum()), "episodes", len(eps), "lengths", lens, "median", np.median(lens) if lens else None)

# target: an episode STARTS in the next 1-3 days (and today is not sick)
start = np.zeros(n, bool)
for a, _ in eps: start[a] = True
y = np.array([start[i + 1:i + 4].any() if i + 4 <= n else False for i in range(n)])
inep = np.zeros(n, bool)
for a, b in eps: inep[a:b + 1] = True
def lag(x, k): return np.r_[np.full(k, np.nan), x[:-k]]
X = np.c_[d_rhr, d_hrv, d_skin, d_resp, d_rhr - lag(d_rhr, 2), d_hrv - lag(d_hrv, 2)]
X = np.nan_to_num(X)  # missing = no deviation
m = ~inep & ~np.isnan(rb)
Xm, ym = X[m], y[m]
mu, sd = Xm.mean(0), Xm.std(0) + 1e-9
Z = (Xm - mu) / sd

def fit(Z, y, l2=1.0, it=3000, lr=0.1):
    w = np.zeros(Z.shape[1] + 1)
    Zb = np.c_[np.ones(len(Z)), Z]
    pos = max(1, y.sum()); wt = np.where(y, (len(y) - pos) / pos, 1.0)   # balance the rare class
    for _ in range(it):
        p = 1 / (1 + np.exp(-Zb @ w))
        g = Zb.T @ ((p - y) * wt) / len(y) + l2 * np.r_[0, w[1:]] / len(y)
        w -= lr * g
    return w

# leave-one-episode-region-out style check: time split
k = int(len(Zm := Z) * 0.6)
w = fit(Z[:k], ym[:k])
p = 1 / (1 + np.exp(-np.c_[np.ones(len(Z) - k), Z[k:]] @ w))
from itertools import product
def auc(p, y):
    pos, neg = p[y], p[~y]
    if len(pos) == 0 or len(neg) == 0: return float("nan")
    return (np.mean([[1.0 if a > b else 0.5 if a == b else 0.0 for b in neg] for a in pos]))
print("holdout positives", int(ym[k:].sum()), "AUC", round(auc(p, ym[k:]), 3))
w = fit(Z, ym)
pa = 1 / (1 + np.exp(-np.c_[np.ones(len(Z)), Z] @ w))
print("in-sample AUC", round(auc(pa, ym), 3), "base rate", round(ym.mean(), 3))
# calibrate: map score to real probability by deciles (balanced weights inflate p)
order = np.argsort(pa); q = np.array_split(order, 3)
print("risk bands (score range -> real rate):", [(round(pa[b].min(), 2), round(pa[b].max(), 2), round(ym[b].mean(), 3)) for b in q])
print("mu", mu.round(4).tolist()); print("sd", sd.round(4).tolist()); print("w", w.round(4).tolist())

# tomorrow's recovery from today's numbers (for the forecast card): persistence + mean reversion
rd = rec[~np.isnan(rec)]
x0, x1 = rd[:-1], rd[1:]
b = np.polyfit(x0, x1, 1); print("recovery next-day fit", b.round(3), "MAE", round(np.mean(abs(np.polyval(b, x0) - x1)), 1), "mean", round(rd.mean(), 1))
