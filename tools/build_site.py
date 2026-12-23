#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 lpreimesberger
# SPDX-License-Identifier: MIT
"""Refresh the generated parts of site/ (the landing page).

    tools/build_site.py <bhttpd.bnr> <topos-build.tar.gz>

Writes site/data/*.json, site/topos/, and the package list and counts in site/index.html
(between the <!-- name:begin --> and <!-- name:end --> markers). Everything else in
index.html is written by hand. Needs `binaric` on PATH, and the network for the directory.
"""
import gzip, html, json, pathlib, re, subprocess, sys, tarfile, urllib.parse, urllib.request

SITE = pathlib.Path(__file__).resolve().parent.parent / "site"
DIRECTORY = "https://thatcatcamp.github.io/binaric-directory/"
LETTER = {"io": "i", "clock": "t", "fs": "f", "net": "n", "crypto": "c", "sched": "s"}
WORDS = {"io": "input and output", "clock": "clock", "fs": "files", "net": "network", "crypto": "keys and hashing", "sched": "tasks"}


def op_letter(node):
    """One window: '.' for a pure op, else the letter of the outside thing it touches."""
    if node["kind"] == "bedrock":
        eff = node.get("effect") or ""
        names = eff if isinstance(eff, list) else re.split(r"[ ,|+]+", eff)
        return next((LETTER[n] for n in names if n in LETTER), "." if not eff or eff == "pure" else "x")
    return "s" if node["kind"] in ("spawn", "typed") else "."


def cells(graph):
    subs = graph["subgraphs"]
    index = {s["hash"]: i for i, s in enumerate(subs)}
    out = []
    for s in subs:
        calls = [t if isinstance(t, str) else t["hash"] for t in s["call_targets"]]
        out.append({
            "n": s["name"] or s["hash"][:8], "h": s["hash"][:12],
            "o": "".join(op_letter(n) for r in s["regions"] for n in r["nodes"]),
            "c": sorted({index[h] for h in calls if h in index}),
            "e": "".join(LETTER.get(e, "x") for e in s["derived_effect_names"]),
            "r": int(s["is_root"]), "s": int(s["sealed"] or "/" in (s["name"] or "")),  # exported bundles drop the flag
        })
    return out


def get_json(path):
    with urllib.request.urlopen(DIRECTORY + path, timeout=60) as r:
        return json.load(r)


def dump(path, obj):
    path.write_text(json.dumps(obj, separators=(",", ":")) + "\n")


def pad_for_tls(root):
    """Workaround: tls_send_file sends files up to 1 MiB with one tls_write, which takes at
    most 64 KiB, so bigger responses are cut short. Files over 1 MiB are streamed and arrive
    whole. Pad scripts that don't gzip under the limit. Drop this once tls_send_file loops.
    """
    for f in root.rglob("*.js"):
        data = f.read_bytes()
        if len(data) <= 1 << 20 and len(gzip.compress(data, 6)) > 60_000:
            f.write_bytes(data + b"\n" * ((1 << 20) + 1 - len(data)))


def fill(page, name, body):
    page, n = re.subn(rf"(<!-- {name}:begin -->).*?(<!-- {name}:end -->)",
                      lambda m: m[1] + body + m[2], page, flags=re.S)
    if not n:
        sys.exit(f"index.html has no {name} markers")
    return page


def topos_url(pkg, cell=None):
    url = DIRECTORY + "topos/index.html?graph=" + urllib.parse.quote("../" + pkg["graph_url"], safe="")
    return url + (f"#/cell/{urllib.parse.quote(cell['n'], safe='')}@{cell['h']}" if cell else "")


def package_html(pkg, cs):
    e = html.escape
    short = pkg["name"].removeprefix("binaric-")
    roots = [c for c in cs if c["r"]]
    can = ", ".join(WORDS.get(x, x) for x in pkg["effects"])
    links = "".join(f'<li><a href="{e(topos_url(pkg, c))}">{e(c["n"])}</a></li>' for c in roots)
    return f'''
<li class="pkg" data-find="{e((pkg["name"] + " " + pkg["description"] + " " + " ".join(c["n"] for c in roots)).lower())}" data-uses="{e(can or "pure")}">
<a class="block" href="{e(topos_url(pkg))}" tabindex="-1" aria-hidden="true"><canvas data-pkg="{e(pkg["name"])}"></canvas></a>
<h3><a href="{e(topos_url(pkg))}">{e(short)}</a></h3>
<p>{e(pkg["description"] or pkg["summary"])}</p>
<p class="uses">{"Uses " + e(can) if can else "Pure"}</p>
<details><summary>{len(roots)} {"function" if len(roots) == 1 else "functions"}</summary><ul>{links}</ul></details>
</li>'''


def main(bundle, topos):
    graph = json.loads(subprocess.run(["binaric", "bundle", "inspect", bundle, "--graph-json"],
                                      check=True, capture_output=True).stdout)
    if not graph["bundle"]["signature_status"].startswith("verified"):
        sys.exit("refusing an unsigned bundle: the page says it is signed")
    city = cells(graph)
    dump(SITE / "data/bhttpd.json", city)

    with tarfile.open(topos) as tar:
        tar.extractall(SITE / "topos", filter="data")
    pad_for_tls(SITE / "topos")
    dump(SITE / "topos/samples/bhttpd.graph.json", graph)

    index = get_json("v1/index.json")
    packages, blocks = {}, []
    for pkg in index["packages"]:
        cs = cells(get_json(pkg["graph_url"]))
        packages[pkg["name"]] = cs
        blocks.append(package_html(pkg, cs))
    dump(SITE / "data/packages.json", packages)

    page = (SITE / "index.html").read_text()
    page = fill(page, "packages", "".join(blocks) + "\n")
    page = fill(page, "package-count", str(len(blocks)))
    page = fill(page, "cells", str(len(city)))
    page = fill(page, "ops", f'{sum(len(c["o"]) for c in city):,}')
    page = fill(page, "bundle", graph["bundle"]["bundle_id"][:12])
    page = fill(page, "functions", "".join(f'<option value="{html.escape(c["n"])}">' for c in sorted(city, key=lambda c: c["n"])))
    (SITE / "index.html").write_text(page)
    print(f"{len(city)} cells, {len(blocks)} packages")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
