#!/usr/bin/env bash
# Benchmark the bhttpd bundle (run by the Binaric runtime), the native bhttpd binary,
# and nginx, all serving the same 2612-byte page, with oha.
#
# Usage: bench/run.sh [duration]     (default 10s per point; run `just native` first)
# Needs: oha, curl, python3, a running nginx on 127.0.0.1:80 serving the page at /,
#        and dist/bhttpd.bnr plus dist/bhttpd-serve_http (from `just native`).
# Writes bench/results/results.csv (one row per server x headers x connections).
set -euo pipefail

cd "$(dirname "$0")/.."
DUR="${1:-10s}"
OUT=bench/results
RAW="$OUT/raw"
mkdir -p "$RAW"
CSV="$OUT/results.csv"
ROOT="$PWD/demo/www"
CONNS="1 10 50 200"
PORT_BUNDLE=18888
PORT_NATIVE=18986
NGINX_URL="http://127.0.0.1/"
BUNDLE_URL="http://127.0.0.1:$PORT_BUNDLE/index.html"
NATIVE_URL="http://127.0.0.1:$PORT_NATIVE/index.html"

for f in dist/bhttpd.bnr dist/bhttpd-serve_http; do
    [ -e "$f" ] || { echo "missing $f: run 'just native' first" >&2; exit 1; }
done
curl -s -m 3 -o /dev/null "$NGINX_URL" || { echo "nginx is not answering on $NGINX_URL" >&2; exit 1; }

wait_up() {  # wait_up url
    for _ in $(seq 1 60); do
        curl -s -m 2 -o /dev/null "$1" && return 0
        sleep 0.5
    done
    echo "server at $1 did not come up" >&2
    return 1
}

bench_point() {  # server_name url headers_name extra_header conns
    local name=$1 url=$2 hname=$3 hdr=$4 c=$5
    local file="$RAW/${name}_${hname}_c${c}.json"
    local args=(--no-tui --output-format json -z "$DUR" -c "$c")
    [ -n "$hdr" ] && args+=(-H "$hdr")
    oha "${args[@]}" "$url" > "$file"
    echo "  $name $hname c=$c done"
}

run_server() {  # run_server name url  (the caller starts the server first)
    local name=$1 url=$2
    wait_up "$url"
    oha --no-tui --output-format json -z 2s -c 10 "$url" >/dev/null   # warm-up, not recorded
    for hname in gzip identity; do
        local hdr=""
        [ "$hname" = identity ] && hdr="Accept-Encoding: identity"
        for c in $CONNS; do
            bench_point "$name" "$url" "$hname" "$hdr" "$c"
        done
    done
}

echo "== nginx"
run_server nginx "$NGINX_URL"

echo "== native bhttpd"
BINARIC_FS_ROOT="$ROOT" dist/bhttpd-serve_http 127.0.0.1 "$PORT_NATIVE" 0 "" > /dev/null 2>&1 &
NATIVE_PID=$!
run_server native_bhttpd "$NATIVE_URL" || true
kill "$NATIVE_PID" 2>/dev/null || true
wait "$NATIVE_PID" 2>/dev/null || true

echo "== bhttpd bundle (Binaric runtime)"
binaric run dist/bhttpd.bnr --root serve_http --allow-net any --allow-crypto --allow-sched \
    --fs-root "$ROOT" --fuel unlimited 127.0.0.1 "$PORT_BUNDLE" 0 "" > /dev/null 2>&1 &
BUNDLE_PID=$!
run_server bundle_bhttpd "$BUNDLE_URL" || true
kill "$BUNDLE_PID" 2>/dev/null || true
wait "$BUNDLE_PID" 2>/dev/null || true

python3 bench/summarise.py "$RAW" "$CSV"
echo "wrote $CSV"
