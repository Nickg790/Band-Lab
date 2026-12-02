const W = require("../web/whoop5.js");
const cases = JSON.parse(require("fs").readFileSync(0, "utf8"));
let fail = 0;
const ok = (c, m) => { if (!c) { fail++; console.log("FAIL", m); } };
for (const c of cases.commands) ok(W.hex(W.buildCommand(c.cmd, c.args, c.seq)) === c.hex, `command ${c.cmd}`);
for (const f of cases.frames) {
  const raw = Uint8Array.from(Buffer.from(f.hex, "hex"));
  // feed in awkward BLE-sized chunks through the reassembler
  const ra = new W.Reassembler(); let got = [];
  for (let i = 0; i < raw.length; i += 20) got.push(...ra.feed(raw.subarray(i, i + 20)));
  ok(got.length === 1 && W.hex(got[0]) === f.hex, `reassemble ${f.name}`);
  const js = W.decodeFrame(raw), py = f.py;
  if (f.name === "r18") {
    ok(js.heart_rate === py.heart_rate, "r18 hr"); ok(JSON.stringify(js.rr_ms) === JSON.stringify(py.rr_ms), "r18 rr");
    ok(js.skin_temp_c === py.skin_temp_c, `r18 temp ${js.skin_temp_c} vs ${py.skin_temp_c}`);
    ok(js.spo2_percent === py.spo2_percent, "r18 spo2"); ok(js.band_state === py.band_state, "r18 state");
    ok(js.unix_s === py.unix_s, "r18 time");
  } else if (f.name === "rt") {
    ok(js.heart_rate === py.heart_rate && JSON.stringify(js.rr_ms) === JSON.stringify(py.rr_ms) && js.unix_s === py.unix_s, "realtime");
  } else if (f.name === "range") {
    const pf = py.fields;
    ok(js.range && js.range.write_page === pf.write_page && js.range.trim_page === pf.trim_page &&
       js.range.total_pages === pf.total_pages && js.range.pages_behind === pf.pages_behind &&
       js.range.newest_clock_s === pf.newest_unix, `range ${JSON.stringify(js.range)} vs ${JSON.stringify(pf)}`);
  } else if (f.name === "battery") {
    ok(js.battery_percent === py.payload.soc_percent, `battery ${js.battery_percent} vs ${py.payload.soc_percent}`);
  } else if (f.name === "event") {
    ok(js.event === py.event && js.event_name === py.event_name, `event ${js.event_name} vs ${py.event_name}`);
  }
  // a corrupted frame must be rejected
  const bad = raw.slice(); bad[bad.length - 6] ^= 0xff; ok(!W.isValid(bad), `crc reject ${f.name}`);
}
try { W.buildCommand(25); ok(false, "FORCE_TRIM must be refused"); } catch { }
try { W.buildCommand(159); ok(false, "LOCK_DEVICE must be refused"); } catch { }
console.log(fail ? `${fail} failures` : `all checks passed (${cases.commands.length} commands, ${cases.frames.length} frames)`);
process.exit(fail ? 1 : 0);
