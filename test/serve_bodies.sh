#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 lpreimesberger
# SPDX-License-Identifier: MIT
#
# Downloads files of many sizes from the native servers, over HTTP and HTTPS, at full speed
# and with a slow client, and compares each body with the file. Needs `just native cert`.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$work/www"
cp demo/www/demo-chain.pem "$work/www/chain.pem"
# either side of 64 KiB (one tls_write) and of 1 MiB (whole-file reply or streamed)
for size in 0 1 4096 64000 65535 65536 65537 131072 400000 1048575 1048576 1048577 3000000; do
    head -c "$size" /dev/urandom > "$work/www/$size.bin"
done
seq 120000 > "$work/www/text.txt"     # under 1 MiB, and still over 64 KiB once gzipped

http=${HTTP_PORT:-18981} https=${HTTPS_PORT:-18982}
dist/bhttpd-serve_http --fs-root "$work/www" 127.0.0.1 "$http" 0 "" >"$work/http.log" 2>&1 & pids+=($!)
dist/bhttpd-serve_https --key-slot demo="file://$PWD/demo/tls/key.bin" --fs-root "$work/www" \
    demo chain.pem 127.0.0.1 "$https" 0 >"$work/https.log" 2>&1 & pids+=($!)
for url in "http://127.0.0.1:$http" "https://127.0.0.1:$https"; do
    curl -sk --retry 20 --retry-delay 1 --retry-connrefused -o /dev/null "$url/1.bin"
done

export work
get() { # url file label [curl args]
    local out; out=$(mktemp -p "$work")
    if curl -sk --max-time 40 "${@:4}" -o "$out" "$1/$2" && cmp -s "$out" "$work/www/$2"; then
        echo "PASS $3 $2"
    else
        echo "FAIL $3 $2 (got $(stat -c %s "$out") of $(stat -c %s "$work/www/$2") bytes)"
    fi
}
jobs_=()
for url in "http://127.0.0.1:$http" "https://127.0.0.1:$https"; do
    for f in "$work"/www/*.bin; do get "$url" "$(basename "$f")" "${url%%:*}" & jobs_+=($!); done
    get "$url" text.txt "${url%%:*} gzip" --compressed & jobs_+=($!)
    get "$url" 1048576.bin "${url%%:*} slow" --limit-rate 300k & jobs_+=($!)
    get "$url" 3000000.bin "${url%%:*} slow" --limit-rate 600k & jobs_+=($!)
done > "$work/results"
wait "${jobs_[@]}"
sort "$work/results"
! grep -q '^FAIL' "$work/results"
