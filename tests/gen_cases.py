"""Generate frames with the Python reference so the browser decoder can be checked against it."""
import json, os, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "vendor"))
from whoop5 import synth
from whoop5.decode import decode_frame
from whoop5.framing import build_command

cases = {"commands": [], "frames": []}
for cmd, args, seq in [(145, b"\x01", 1), (34, b"\x00", 2), (3, b"\x01", 9), (22, b"\x00", 200), (147, b"\x00", 5)]:
    cases["commands"].append({"cmd": cmd, "args": list(args), "seq": seq, "hex": build_command(cmd, args, seq).hex()})
for name, raw in [("r18", synth.r18()), ("rt", synth.realtime_hr()), ("range", synth.data_range(500, 300)),
                  ("battery", synth.battery_event()), ("event", synth.event(9))]:
    d = decode_frame(raw)
    keep = {k: v for k, v in d.items() if isinstance(v, (int, float, str, list, type(None), dict))}
    cases["frames"].append({"name": name, "hex": raw.hex(), "py": keep})
print(json.dumps(cases))
