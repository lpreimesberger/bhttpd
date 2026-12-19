#!/usr/bin/env python3
"""Draw bench/results/throughput.svg and latency.svg from results.csv, and rewrite the
benchmark section of README.md between the <!-- bench:begin --> and <!-- bench:end --> markers.
No dependencies beyond the Python standard library."""
import csv
import math
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
rows = list(csv.DictReader(open(ROOT / "bench/results/results.csv")))
NAMES = {"nginx": "nginx", "native_bhttpd": "bhttpd native (ELF)", "bundle_bhttpd": "bhttpd bundle (Binaric runtime)"}
COLORS = {"nginx": "#2f6f73", "native_bhttpd": "#c4572a", "bundle_bhttpd": "#6b6a63"}
CONNS = sorted({int(r["connections"]) for r in rows})


def series(server, headers, field):
    pts = {int(r["connections"]): float(r[field]) for r in rows
           if r["server"] == server and r["headers"] == headers}
    return [(c, pts[c]) for c in CONNS]


def svg_chart(title, field, ylabel, path):
    W, H, L, R, T, B = 800, 420, 90, 250, 50, 60
    pw, ph = W - L - R, H - T - B
    values = [float(r[field]) for r in rows if r["headers"] == "identity"]
    lo = 10 ** math.floor(math.log10(min(values)))
    hi = 10 ** math.ceil(math.log10(max(values)))

    def x(c):
        i = CONNS.index(c)
        return L + pw * i / (len(CONNS) - 1)

    def y(v):
        return T + ph * (1 - (math.log10(v) - math.log10(lo)) / (math.log10(hi) - math.log10(lo)))

    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" font-family="Georgia, serif" font-size="13">',
           f'<rect width="{W}" height="{H}" fill="#f6f1e7"/>',
           f'<text x="{L}" y="28" font-size="17" fill="#1d2a2f">{title}</text>']
    d = lo
    while d <= hi:
        out.append(f'<line x1="{L}" x2="{L+pw}" y1="{y(d):.1f}" y2="{y(d):.1f}" stroke="#e2d9c6"/>')
        out.append(f'<text x="{L-8}" y="{y(d)+4:.1f}" text-anchor="end" fill="#1d2a2f">{(f'{d:,.0f}' if d >= 1 else f'{d:g}')}</text>')
        d *= 10
    for c in CONNS:
        out.append(f'<text x="{x(c):.1f}" y="{T+ph+20}" text-anchor="middle" fill="#1d2a2f">{c}</text>')
    out.append(f'<text x="{L+pw/2}" y="{H-14}" text-anchor="middle" fill="#1d2a2f">concurrent connections (oha -c)</text>')
    out.append(f'<text transform="translate(18,{T+ph/2}) rotate(-90)" text-anchor="middle" fill="#1d2a2f">{ylabel} (log scale)</text>')
    for i, server in enumerate(["nginx", "native_bhttpd", "bundle_bhttpd"]):
        pts = series(server, "identity", field)
        poly = " ".join(f"{x(c):.1f},{y(v):.1f}" for c, v in pts)
        out.append(f'<polyline points="{poly}" fill="none" stroke="{COLORS[server]}" stroke-width="2.5"/>')
        for c, v in pts:
            out.append(f'<circle cx="{x(c):.1f}" cy="{y(v):.1f}" r="4" fill="{COLORS[server]}"/>')
        ly = T + 20 + i * 22
        out.append(f'<line x1="{L+pw+18}" x2="{L+pw+40}" y1="{ly}" y2="{ly}" stroke="{COLORS[server]}" stroke-width="2.5"/>')
        out.append(f'<text x="{L+pw+46}" y="{ly+4}" fill="#1d2a2f">{NAMES[server]}</text>')
    out.append('</svg>')
    path.write_text("\n".join(out) + "\n")


def table():
    lines = ["| server | connections | req/s (identity) | p50 ms | p99 ms | req/s (gzip) |",
             "|---|---:|---:|---:|---:|---:|"]
    for server in ["nginx", "native_bhttpd", "bundle_bhttpd"]:
        for c in CONNS:
            ident = next(r for r in rows if r["server"] == server and r["headers"] == "identity" and int(r["connections"]) == c)
            gz = next(r for r in rows if r["server"] == server and r["headers"] == "gzip" and int(r["connections"]) == c)
            lines.append(f"| {NAMES[server]} | {c} | {float(ident['requests_per_sec']):,.0f} | "
                         f"{float(ident['p50_ms']):.2f} | {float(ident['p99_ms']):.2f} | {float(gz['requests_per_sec']):,.0f} |")
    return "\n".join(lines)


svg_chart("Throughput: same 2612-byte page, identity encoding", "requests_per_sec", "requests per second",
          ROOT / "bench/results/throughput.svg")
svg_chart("p99 latency: same page", "p99_ms", "p99 latency, ms", ROOT / "bench/results/latency.svg")

section = f"""<!-- bench:begin -->
## Benchmarks

Same machine (16 cores, loopback), same 2612-byte landing page, [oha](https://github.com/hatoo/oha) 1.17.0,
10 s per point after a 2 s warm-up. nginx 1.24 (default config, access log on, gzip on);
bhttpd native is `dist/bhttpd-serve_http`; the bundle is `dist/bhttpd.bnr` run by the Binaric runtime.
oha runs on the same machine, so it shares the CPU with the server under test.
Every request returned 200 with no transport errors in these runs. Raw numbers: `bench/results/results.csv`.
Regenerate with `just bench`.

![throughput](bench/results/throughput.svg)

![p99 latency](bench/results/latency.svg)

{table()}

Reading the numbers:
- nginx is far ahead: about 158k req/s at 50 connections (identity), with `sendfile` in C workers.
- The native bhttpd build reaches about 31k req/s at 50 connections, about a fifth of nginx, and stops improving past 50 connections on this machine.
- The bundle, run by the Binaric runtime (its bytecode VM by default), does about 150 req/s at one connection (6 ms per request) and about 1,100 to 1,300 req/s at 10 to 50 connections.
- bhttpd reads the file and computes its SHA-256 ETag on every request. That is why native gzip and identity are close (about 30k each), while nginx gains much more from identity.
- The bundle's p99 at 200 connections is 2.4 s with gzip. Latency grows with concurrency. I haven't measured the cause yet.
<!-- bench:end -->"""

readme = ROOT / "README.md"
text = readme.read_text()
pattern = re.compile(r"<!-- bench:begin -->.*?<!-- bench:end -->", re.S)
if pattern.search(text):
    text = pattern.sub(lambda _: section, text)
else:
    text = text.rstrip() + "\n\n" + section + "\n"
readme.write_text(text)
print("wrote charts and README section")
