"""Check the 301 uncompressed Autobahn cases for either endpoint."""
from collections import Counter
from pathlib import Path
import json

import sys
report = Path(sys.argv[1] if len(sys.argv) > 1 else "zig-out/autobahn")
cases = json.loads((report / "index.json").read_text())["koko"]
print(Counter(case["behavior"] for case in cases.values()))
bad = []
for key, result in cases.items():
    expected = "INFORMATIONAL" if key in {"7.1.6", "7.13.1", "7.13.2"} else "OK"
    if any(result[k] != expected for k in ("behavior", "behaviorClose")):
        bad.append(key)
if len(cases) != 301 or bad:
    raise SystemExit(f"Received {len(cases)} cases, unexpected results: {bad}")
