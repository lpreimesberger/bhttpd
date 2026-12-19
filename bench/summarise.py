#!/usr/bin/env python3
"""Turn the oha JSON files in bench/results/raw into bench/results/results.csv."""
import csv
import glob
import json
import os
import re
import sys

raw_dir, out_csv = sys.argv[1], sys.argv[2]
rows = []
for path in sorted(glob.glob(os.path.join(raw_dir, "*.json"))):
    m = re.match(r"(.+?)_(gzip|identity)_c(\d+)\.json$", os.path.basename(path))
    if not m:
        continue
    server, hname, conns = m.group(1), m.group(2), int(m.group(3))
    with open(path) as f:
        d = json.load(f)
    s, p = d["summary"], d["latencyPercentiles"]
    non_200 = sum(v for k, v in d["statusCodeDistribution"].items() if k != "200")
    # "aborted due to deadline" is oha stopping requests when the timer ends: not an error.
    errors = sum(v for k, v in d.get("errorDistribution", {}).items() if k != "aborted due to deadline")
    rows.append({
        "server": server,
        "headers": hname,
        "connections": conns,
        "requests_per_sec": round(s["requestsPerSec"], 1),
        "p50_ms": round(p["p50"] * 1000, 3),
        "p90_ms": round(p["p90"] * 1000, 3),
        "p99_ms": round(p["p99"] * 1000, 3),
        "success_rate": round(s["successRate"], 5),
        "non_200": non_200,
        "transport_errors": errors,
        "bytes_per_response": s["sizePerRequest"],
    })

order = {"nginx": 0, "native_bhttpd": 1, "bundle_bhttpd": 2}
rows.sort(key=lambda r: (order.get(r["server"], 9), r["headers"], r["connections"]))
with open(out_csv, "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)
print(f"{len(rows)} rows")
