"""Build data/report.html: band nights vs WHOOP, recovery model accuracy, 2-year trends, journal effects.

  python report.py
"""
from __future__ import annotations

import datetime as dt
import html
import json
import os
import sqlite3
from collections import defaultdict

import numpy as np

import analysis
from models import features, journal_effects, sleep_performance_est, train_recovery, whoop_nights

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "data", "report.html")


def day(t: float) -> str:
    return dt.datetime.fromtimestamp(t).strftime("%a %b %d")


def hm(t: float) -> str:
    return dt.datetime.fromtimestamp(t).strftime("%H:%M")


def num(v, d=0, unit=""):
    return "–" if v is None or (isinstance(v, float) and not np.isfinite(v)) else f"{v:.{d}f}{unit}"


def build() -> str:
    db = sqlite3.connect(analysis.DB, timeout=60)
    band = analysis.compute(db)
    whoop = whoop_nights(db)
    model, stats = train_recovery(db)

    # --- band nights: our metrics, our recovery estimate, WHOOP's value for the same night when it exists
    last = db.execute("SELECT sleep_need_min, sleep_consistency FROM whoop_cycles WHERE sleep_need_min > 0 "
                      "ORDER BY cycle_start DESC LIMIT 1").fetchone() or (480, 80)
    w_by_day = {dt.datetime.fromtimestamp(w["t"]).date(): w for w in whoop}
    series = [dict(w) for w in whoop]
    band_rows = []
    for m in band:
        sp = sleep_performance_est(m["asleep_min"], last[0], last[1])
        row = {"t": m["onset"], "source": "band", "hrv": m["hrv"], "rhr": m["rhr"], "sp": sp, "resp": m["resp_rate"],
               "temp": m["skin_temp_c"], "spo2": m["spo2"], "asleep_h": m["asleep_min"] / 60,
               "strain": m["cycle_strain"]}
        series.append(row)
        band_rows.append((m, row))
    series.sort(key=lambda s: s["t"])
    X = features(series)
    # HistGradientBoosting handles missing values (NaN) natively
    pred = {id(s): float(p) for s, p in zip(series, model.predict(X))}

    night_rows = []
    for m, row in band_rows:
        w = w_by_day.get(dt.datetime.fromtimestamp(m["onset"]).date())
        night_rows.append((m, row, pred[id(row)], w))

    # --- monthly trends from the WHOOP export (plus band nights)
    months: dict[str, dict[str, list]] = defaultdict(lambda: defaultdict(list))
    for s in series:
        k = dt.datetime.fromtimestamp(s["t"]).strftime("%Y-%m")
        for key in ("recovery", "hrv", "rhr", "asleep_h"):
            v = s.get(key) if s["source"] == "whoop" or key != "recovery" else pred[id(s)]
            if v is not None and np.isfinite(v):
                months[k][key].append(v)
    month_keys = sorted(months)

    def trend(key):
        return [{"m": k, "v": float(np.mean(months[k][key])), "n": len(months[k][key])} for k in month_keys
                if months[k][key]]

    effects = journal_effects(db)[:14]

    rec_n, rec_lo, rec_hi = db.execute("SELECT COUNT(*), MIN(unix_s), MAX(unix_s) FROM r18").fetchone()
    first_w = min(w["t"] for w in whoop)
    data = {"trends": {k: trend(k) for k in ("recovery", "hrv", "rhr", "asleep_h")}, "effects": effects}

    rows_html = []
    for m, row, p, w in night_rows:
        rows_html.append(
            "<tr>"
            f"<td>{day(m['onset'])}</td><td>{hm(m['onset'])}–{hm(m['wake'])}</td>"
            f"<td>{num(m['asleep_min'] / 60, 1)}</td><td>{num(m['hrv'])}</td><td>{num(m['rhr'])}</td>"
            f"<td>{num(m['resp_rate'], 1)}</td><td>{num(m['skin_temp_c'], 1)}</td><td>{num(m['spo2'], 1)}</td>"
            f"<td>{num(m['cycle_strain'], 1)}</td><td><b>{num(p)}%</b></td>"
            f"<td>{num(w['recovery']) + '%' if w else '–'}</td></tr>")
    compare = [(p, w["recovery"]) for _, _, p, w in night_rows if w and w["recovery"] is not None]
    compare_txt = (f"On the {len(compare)} nights both cover, our estimate was on average "
                   f"{np.mean([abs(a - b) for a, b in compare]):.1f} points from WHOOP's."
                   if compare else "No overlapping nights yet: the older-data pass will add some (about Nov 10–21).")

    return TEMPLATE.format(
        generated=dt.datetime.now().strftime("%b %d, %Y %H:%M"),
        band_hours=f"{rec_n / 3600:,.0f}", band_span=f"{day(rec_lo)} – {day(rec_hi)}" if rec_lo else "–",
        nights=len(band), whoop_days=len(whoop), whoop_span=f"{dt.datetime.fromtimestamp(first_w):%b %Y} – now",
        mae=f"{stats['mae']:.1f}", within5=f"{stats['within5'] * 100:.0f}", test_n=stats["test_nights"],
        train_n=stats["train_nights"], rows="\n".join(rows_html), compare=compare_txt,
        data=json.dumps(data))


TEMPLATE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Band report</title>
<style>
:root {{ --bg:#0d0d0d; --surface:#1a1a19; --ink:#f0efec; --ink2:#c3c2b7; --muted:#898781; --grid:#2c2c2a;
  --line:#3987e5; --pos:#3987e5; --neg:#e66767; --mid:#383835; }}
@media (prefers-color-scheme: light) {{ :root {{ --bg:#f9f9f7; --surface:#fcfcfb; --ink:#0b0b0b; --ink2:#52514e;
  --muted:#898781; --grid:#e1e0d9; --line:#2a78d6; --pos:#2a78d6; --neg:#e34948; --mid:#f0efec; }} }}
* {{ box-sizing:border-box }}
body {{ margin:0; background:var(--bg); color:var(--ink); font:15px/1.5 -apple-system,system-ui,Segoe UI,sans-serif; }}
main {{ max-width:980px; margin:0 auto; padding:28px 18px 60px; }}
h1 {{ font-size:24px; margin:0 0 4px; }} h2 {{ font-size:17px; margin:34px 0 6px; }}
.sub, .note {{ color:var(--ink2); font-size:13.5px; }}
.tiles {{ display:grid; grid-template-columns:repeat(auto-fit,minmax(170px,1fr)); gap:10px; margin-top:18px; }}
.tile {{ background:var(--surface); border:1px solid var(--grid); border-radius:12px; padding:14px; }}
.tile b {{ display:block; font-size:26px; font-variant-numeric:tabular-nums; }}
.tile span {{ color:var(--ink2); font-size:13px; }}
.scroll {{ overflow-x:auto; background:var(--surface); border:1px solid var(--grid); border-radius:12px; }}
table {{ border-collapse:collapse; width:100%; font-size:13.5px; font-variant-numeric:tabular-nums; }}
th, td {{ padding:8px 10px; text-align:right; border-bottom:1px solid var(--grid); white-space:nowrap; }}
th:first-child, td:first-child, th:nth-child(2), td:nth-child(2) {{ text-align:left; }}
th {{ color:var(--muted); font-weight:500; font-size:12px; }}
.charts {{ display:grid; grid-template-columns:repeat(auto-fit,minmax(420px,1fr)); gap:12px; }}
.chart {{ background:var(--surface); border:1px solid var(--grid); border-radius:12px; padding:12px 12px 6px; position:relative; }}
.chart h3 {{ margin:0; font-size:14px; }} .chart .now {{ color:var(--ink2); font-size:12.5px; }}
svg text {{ fill:var(--muted); font-size:11px; }}
.tip {{ position:absolute; pointer-events:none; background:var(--bg); color:var(--ink); border:1px solid var(--grid);
  border-radius:8px; padding:6px 9px; font-size:12.5px; display:none; white-space:nowrap; }}
.eff {{ background:var(--surface); border:1px solid var(--grid); border-radius:12px; padding:8px 12px; }}
.erow {{ display:grid; grid-template-columns:minmax(0,1.3fr) 1fr 62px; align-items:center; gap:10px; padding:7px 0;
  border-bottom:1px solid var(--grid); font-size:13.5px; }}
.erow:last-child {{ border-bottom:0; }}
.bar {{ position:relative; height:14px; }} .bar .axis {{ position:absolute; left:50%; top:-3px; bottom:-3px; width:1px; background:var(--muted); }}
.bar i {{ position:absolute; top:0; height:14px; border-radius:4px; }}
.val {{ text-align:right; font-variant-numeric:tabular-nums; }}
.small {{ color:var(--muted); font-size:12px; }}
</style></head><body><main>
<h1>Your band report</h1>
<div class="sub">Built from raw band data and your WHOOP export · {generated}</div>
<div class="tiles">
  <div class="tile"><b>{band_hours} h</b><span>raw band data recovered<br>{band_span}</span></div>
  <div class="tile"><b>{nights}</b><span>nights computed from raw data</span></div>
  <div class="tile"><b>{whoop_days}</b><span>days of WHOOP history<br>{whoop_span}</span></div>
  <div class="tile"><b>±{mae}</b><span>recovery points vs WHOOP, average<br>{within5}% of nights within 5</span></div>
</div>

<h2>Nights from your band</h2>
<div class="note">Calculated by us from second-by-second band data. Recovery is our model's estimate. {compare}</div>
<div class="scroll"><table>
<tr><th>Night</th><th>Asleep</th><th>Sleep h</th><th>HRV ms</th><th>Resting HR</th><th>Breaths/min</th>
<th>Skin °C</th><th>SpO₂ %</th><th>Strain</th><th>Recovery (ours)</th><th>WHOOP</th></tr>
{rows}
</table></div>

<h2>Learning from WHOOP</h2>
<div class="note">The recovery model was tested the strict way: each of your most recent {test_n} nights was predicted by a model that
had only seen the nights before it: on average {mae} points from WHOOP's own score. It uses your HRV, resting heart rate,
sleep, breathing and skin temperature compared with your own recent baselines.</div>

<h2>Two years at a glance</h2>
<div class="note">Monthly averages. Hover or tap a point for the value.</div>
<div class="charts" id="charts"></div>

<h2>What moves your recovery</h2>
<div class="note">From your journal: recovery points on mornings after <b>yes</b> versus <b>no</b>, adjusted so habits that
happen together (and your recent baseline) don't get mixed up. Blue helps, red hurts. Sorted by how reliable the
effect is. These are associations from your own data, not proof of cause.</div>
<div class="eff" id="effects"></div>
</main>
<script>
const DATA = {data};
const css = (v) => getComputedStyle(document.documentElement).getPropertyValue(v).trim();
const specs = [["recovery","Recovery","%",0],["hrv","HRV","ms",0],["rhr","Resting heart rate","bpm",1],["asleep_h","Sleep","h",1]];
const charts = document.getElementById("charts");
for (const [key,label,unit,dec] of specs) {{
  const pts = DATA.trends[key]; if (!pts.length) continue;
  const W=440,H=170,L=34,R=10,T=12,B=24;
  const vs=pts.map(p=>p.v), lo=Math.min(...vs), hi=Math.max(...vs), pad=(hi-lo)*0.15||1;
  const y0=lo-pad, y1=hi+pad;
  const X=i=>L+(W-L-R)*(pts.length===1?0.5:i/(pts.length-1)), Y=v=>T+(H-T-B)*(1-(v-y0)/(y1-y0));
  const ticks=[y0+pad, (y0+y1)/2, y1-pad];
  let svg=`<svg viewBox="0 0 ${{W}} ${{H}}" width="100%" role="img" aria-label="${{label}} by month">`;
  for (const t of ticks) svg+=`<line x1="${{L}}" x2="${{W-R}}" y1="${{Y(t)}}" y2="${{Y(t)}}" stroke="${{css('--grid')}}" stroke-width="1"/>`+
      `<text x="${{L-6}}" y="${{Y(t)+4}}" text-anchor="end">${{t.toFixed(dec)}}</text>`;
  pts.forEach((p,i)=>{{ if (i%3===0) svg+=`<text x="${{X(i)}}" y="${{H-6}}" text-anchor="middle">${{p.m.slice(2).replace('-','/')}}</text>`; }});
  svg+=`<path d="${{pts.map((p,i)=>(i?'L':'M')+X(i)+' '+Y(p.v)).join(' ')}}" fill="none" stroke="${{css('--line')}}" stroke-width="2" stroke-linejoin="round"/>`;
  svg+=`<line class="cross" y1="${{T}}" y2="${{H-B}}" stroke="${{css('--muted')}}" stroke-width="1" visibility="hidden"/>`;
  svg+=`<circle class="dot" r="4.5" fill="${{css('--line')}}" stroke="${{css('--surface')}}" stroke-width="2" visibility="hidden"/>`;
  svg+=`<rect x="${{L}}" y="0" width="${{W-L-R}}" height="${{H}}" fill="transparent" class="hit"/></svg>`;
  const last=pts[pts.length-1];
  const el=document.createElement("div"); el.className="chart";
  el.innerHTML=`<h3>${{label}}</h3><div class="now">latest month ${{last.v.toFixed(dec)}} ${{unit}}</div>${{svg}}<div class="tip"></div>`;
  charts.appendChild(el);
  const s=el.querySelector("svg"), tip=el.querySelector(".tip"), cross=s.querySelector(".cross"), dot=s.querySelector(".dot");
  const move=(ev)=>{{ const r=s.getBoundingClientRect(); const x=(ev.clientX-r.left)*W/r.width;
    let i=Math.round((x-L)/(W-L-R)*(pts.length-1)); i=Math.max(0,Math.min(pts.length-1,i)); const p=pts[i];
    cross.setAttribute("x1",X(i)); cross.setAttribute("x2",X(i)); cross.setAttribute("visibility","visible");
    dot.setAttribute("cx",X(i)); dot.setAttribute("cy",Y(p.v)); dot.setAttribute("visibility","visible");
    tip.style.display="block"; tip.innerHTML=`<b>${{p.m}}</b> · ${{p.v.toFixed(dec)}} ${{unit}} <span class="small">(${{p.n}} days)</span>`;
    const px=X(i)*r.width/W; tip.style.left=Math.min(px+14, r.width-tip.offsetWidth)+"px"; tip.style.top="44px"; }};
  s.addEventListener("pointermove",move); s.addEventListener("pointerdown",move);
  s.addEventListener("pointerleave",()=>{{tip.style.display="none";cross.setAttribute("visibility","hidden");dot.setAttribute("visibility","hidden");}});
}}
const eff=document.getElementById("effects");
const val=e=>e.adj!=null?e.adj:e.diff, pv=e=>e.adj_p!=null?e.adj_p:e.p;
const maxAbs=Math.max(...DATA.effects.map(e=>Math.abs(val(e))),1);
for (const e of DATA.effects) {{
  const v=val(e), w=Math.abs(v)/maxAbs*50, pos=v>=0, p=pv(e);
  const conf = p<0.01?"strong evidence":p<0.05?"likely real":p<0.2?"weak evidence":"no clear effect";
  const extra=[e.hrv!=null?`HRV ${{e.hrv>=0?'+':''}}${{e.hrv.toFixed(1)}} ms`:'', e.rhr!=null?`resting HR ${{e.rhr>=0?'+':''}}${{e.rhr.toFixed(1)}} bpm`:''].filter(Boolean).join(' · ');
  eff.insertAdjacentHTML("beforeend", `<div class="erow"><div>${{e.q}}<div class="small">${{conf}} (p=${{p.toFixed(3)}}) · yes ${{e.ny}} days, no ${{e.nn}} · ${{extra}}</div></div>
   <div class="bar"><div class="axis"></div><i style="${{pos?`left:50%`:`right:50%`}};width:${{w}}%;background:${{pos?css('--pos'):css('--neg')}}"></i></div>
   <div class="val">${{pos?'+':''}}${{v.toFixed(1)}}</div></div>`);
}}
</script></body></html>"""


if __name__ == "__main__":
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as fh:
        fh.write(build())
    print("wrote", OUT)
