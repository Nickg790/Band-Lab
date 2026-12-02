// WHOOP 5.0 / MG protocol core for the browser: framing, CRCs, command building, decoding.
// Ported from the MIT-licensed wearable5.0 Python reference decoder (vendor/whoop5).
(function (root) {
  "use strict";

  const SOF = 0xaa, FORMAT1 = 0x01, MIN_FRAME = 16;

  const CMD = {
    TOGGLE_REALTIME_HR: 3, REPORT_VERSION_INFO: 7, ABORT_HISTORY: 20, SEND_HISTORY: 22,
    GET_BATTERY: 26, GET_DATA_RANGE: 34, GET_HELLO: 145, GET_CLOCK: 147,
  };
  // Read-only allow-list: nothing that trims, erases, updates firmware or locks the band.
  const SAFE = new Set(Object.values(CMD));

  const EVENTS = { 3: "BATTERY_LEVEL", 7: "CHARGING_ON", 8: "CHARGING_OFF", 9: "WRIST_ON", 10: "WRIST_OFF",
    11: "BLE_CONNECTION_UP", 12: "BLE_CONNECTION_DOWN", 14: "DOUBLE_TAP", 15: "BOOT", 18: "PAIRING_MODE",
    23: "BLE_BONDED", 33: "BLE_REALTIME_HR_ON", 34: "BLE_REALTIME_HR_OFF" };
  const BAND_STATE = ["WAKE", "STILL", "SLEEP", "UP"];

  function crc16modbus(bytes) {
    let crc = 0xffff;
    for (const b of bytes) {
      crc ^= b;
      for (let i = 0; i < 8; i++) crc = crc & 1 ? (crc >>> 1) ^ 0xa001 : crc >>> 1;
    }
    return crc & 0xffff;
  }

  const CRC32_TABLE = (() => {
    const t = new Uint32Array(256);
    for (let n = 0; n < 256; n++) {
      let c = n;
      for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
      t[n] = c >>> 0;
    }
    return t;
  })();

  function crc32(bytes) {
    let c = 0xffffffff;
    for (const b of bytes) c = CRC32_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
  }

  const u16 = (b, o) => b[o] | (b[o + 1] << 8);
  const i16 = (b, o) => { const v = u16(b, o); return v >= 0x8000 ? v - 0x10000 : v; };
  const u32 = (b, o) => (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) >>> 0;
  const f32 = (b, o) => new DataView(b.buffer, b.byteOffset + o, 4).getFloat32(0, true);
  const hex = (b) => Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");

  function buildCommand(command, args = [], sequence = 0) {
    if (!SAFE.has(command)) throw new Error(`refusing non-read command ${command}`);
    const body = [35, sequence & 0xff, command & 0xff, ...args];
    while (body.length % 4) body.push(0);
    const declared = body.length + 4;
    const header = [SOF, FORMAT1, declared & 0xff, declared >> 8, 0x00, 0x01];
    const h = crc16modbus(header);
    header.push(h & 0xff, h >> 8);
    const c = crc32(body);
    return new Uint8Array([...header, ...body, c & 0xff, (c >>> 8) & 0xff, (c >>> 16) & 0xff, c >>> 24]);
  }

  function isValid(raw) {
    if (raw.length < MIN_FRAME || raw[0] !== SOF || raw[1] !== FORMAT1) return false;
    const declared = u16(raw, 2);
    if (declared + 8 !== raw.length || (declared - 4) % 4) return false;
    if (crc16modbus(raw.subarray(0, 6)) !== u16(raw, 6)) return false;
    return crc32(raw.subarray(8, raw.length - 4)) === u32(raw, raw.length - 4);
  }

  // Joins BLE notification fragments into complete, CRC-checked frames.
  class Reassembler {
    constructor() { this.buf = new Uint8Array(0); }
    feed(chunk) {
      const merged = new Uint8Array(this.buf.length + chunk.length);
      merged.set(this.buf); merged.set(chunk, this.buf.length);
      let buf = merged;
      const out = [];
      for (;;) {
        let start = -1;
        for (let i = 0; i + 1 < buf.length; i++) if (buf[i] === SOF && buf[i + 1] === FORMAT1) { start = i; break; }
        if (start < 0) {
          this.buf = buf.length && buf[buf.length - 1] === SOF ? buf.slice(-1) : new Uint8Array(0);
          return out;
        }
        buf = buf.subarray(start);
        if (buf.length < 4) break;
        const total = u16(buf, 2) + 8;
        if (total < MIN_FRAME || total > 4096) { buf = buf.subarray(1); continue; }
        if (buf.length < total) break;
        const cand = buf.slice(0, total);
        if (!isValid(cand)) { buf = buf.subarray(1); continue; }
        out.push(cand);
        buf = buf.subarray(total);
      }
      this.buf = buf.slice();
      return out;
    }
  }

  function decodeR18(raw) {
    const temp = u16(raw, 73) * 0.01;
    const spo2 = raw[82];
    const rr = [];
    for (let i = 0; i < Math.min(raw[23], 4); i++) { const v = u16(raw, 24 + 2 * i); if (v) rr.push(v); }
    return {
      heart_rate: raw[22], rr_ms: rr,
      dynamic_accel_g: f32(raw, 41),
      steps: u16(raw, 57),
      activity_class: raw[63],
      skin_temp_c: temp >= 5 && temp <= 45 ? Math.round(temp * 100) / 100 : null,
      spo2_percent: spo2 >= 70 && spo2 <= 100 ? spo2 : null,
      band_state: BAND_STATE[(raw[81] >> 4) & 3],
    };
  }

  function decodeFrame(raw) {
    const t = raw[8];
    if (t === 36) {
      const body = raw.subarray(13, raw.length - 4);
      const d = { packet: "COMMAND_RESPONSE", command: raw[10], result: raw[12], body };
      if (d.result === 1) {
        if (d.command === CMD.GET_DATA_RANGE && body.length >= 65) {
          const write = u32(body, 9), trim = u32(body, 13), total = u32(body, 21);
          const behind = total && write < total && trim < total ? (write >= trim ? write - trim : total - trim + write) : null;
          const clk = (v) => (v === 0 || v === 0xffffffff ? null : v);
          d.range = { write_page: write, trim_page: trim, total_pages: total, pages_behind: behind,
            trim_clock_s: clk(u32(body, 41)), newest_clock_s: clk(u32(body, 57)) };
        } else if (d.command === CMD.GET_HELLO && body.length >= 98) {
          d.hello = { battery_percent: u32(body, 1) / 10, unix_s: u32(body, 6),
            firmware: `${body[91]}.${body[92]}.${body[93]}.${u32(body, 94)}` };
        } else if (d.command === CMD.GET_CLOCK && body.length >= 5) {
          d.clock_s = u32(body, 1);
        } else if (d.command === CMD.GET_BATTERY && body.length >= 4) {
          d.battery_raw = u32(body, 0);
        }
      }
      return d;
    }
    if (t === 40) {
      const rr = [];
      for (let i = 0; i < Math.min(raw[17], 64); i++) {
        const o = 18 + 2 * i;
        if (o + 2 > raw.length - 4) break;
        const v = u16(raw, o); if (v) rr.push(v);
      }
      return { packet: "REALTIME_DATA", unix_s: u32(raw, 10), heart_rate: raw[16], rr_ms: rr };
    }
    if (t === 43 || t === 47) {
      const d = { packet: t === 47 ? "HISTORICAL_DATA" : "REALTIME_RAW_DATA", layout: raw[9], unix_s: u32(raw, 15) };
      if (d.layout === 18 && raw.length === 124) Object.assign(d, decodeR18(raw));
      return d;
    }
    if (t === 49) {
      return { packet: "METADATA", meta_type: raw[10], unix_s: u32(raw, 11),
        end_token: raw.length - 4 >= 29 ? raw.slice(21, 29) : null };
    }
    if (t === 48) {
      const ev = raw[10];
      const d = { packet: "EVENT", event: ev, event_name: EVENTS[ev] || `EVENT_${ev}`, unix_s: u32(raw, 12) };
      if (ev === 3 && raw.length - 4 >= 23) {
        const soc = u16(raw, 21) / 10;
        if (soc >= 0 && soc <= 100) d.battery_percent = soc;
      }
      return d;
    }
    return { packet: `TYPE_${t}` };
  }

  const api = { CMD, SAFE, crc16modbus, crc32, buildCommand, isValid, Reassembler, decodeFrame, hex };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.Whoop5 = api;
})(typeof window !== "undefined" ? window : globalThis);
