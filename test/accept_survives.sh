#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 lpreimesberger
# SPDX-License-Identifier: MIT
#
# Checks that the native servers keep accepting after a connection flood exhausts the task
# limit or the file descriptors, over HTTP and HTTPS, and do not spin while out of
# descriptors. Needs `just native cert` (and python3).
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); pid=
trap '[ -z "$pid" ] || kill "$pid" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$work/www"
cp demo/www/demo-chain.pem "$work/www/chain.pem"
echo ok >"$work/www/index.html"

flood() { # port pid: hold 20 connections for 2 s, print the server's CPU ms over the last 1.5 s
    python3 -I - "$1" "$2" <<'PY'
import os, socket, sys, time
def cpu_ms():
    f = open(f"/proc/{sys.argv[2]}/stat").read().rsplit(")", 1)[1].split()
    return (int(f[11]) + int(f[12])) * 1000 // os.sysconf("SC_CLK_TCK")
held = []
try:
    for _ in range(20):
        held.append(socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=2))
except OSError:
    pass
time.sleep(0.5)
try:
    before = cpu_ms(); time.sleep(1.5); print(cpu_ms() - before)
except OSError:
    print("gone")
for c in held:
    c.close()
PY
}

port=${PORT:-18983} failed=0
# descriptor limits of both parities: a connection takes two, so the parity decides
# whether accept or the next open is the call that runs out
for kind in http https; do
    for limit in tasks:4 fds:11 fds:12 fds:13 fds:14; do
        if [ "$kind" = http ]; then
            cmd=(dist/bhttpd-serve_http --fs-root "$work/www") args=(127.0.0.1 "$port" 0 "")
        else
            cmd=(dist/bhttpd-serve_https --fs-root "$work/www" --key-slot demo="file://$PWD/demo/tls/key.bin")
            args=(demo chain.pem 127.0.0.1 "$port" 0)
        fi
        if [ "${limit%:*}" = tasks ]; then
            "${cmd[@]}" --max-tasks "${limit#*:}" "${args[@]}" >"$work/log" 2>&1 &
        else
            (ulimit -n "${limit#*:}"; exec "${cmd[@]}" "${args[@]}") >"$work/log" 2>&1 &
        fi
        pid=$!
        curl -sk --retry 20 --retry-delay 1 --retry-connrefused -o /dev/null "$kind://127.0.0.1:$port/"
        cpu=$(flood "$port" "$pid")
        sleep 7 # longer than the 5 s read timeout, so held slots are free again
        code=$(curl -sk -m 3 -o /dev/null -w '%{http_code}' "$kind://127.0.0.1:$port/" || true)
        if [ "$code" = 200 ] && [ "$cpu" != gone ] && [ "$cpu" -lt 500 ]; then
            echo "PASS $kind $limit (cpu ${cpu} ms in 1.5 s)"
        else
            echo "FAIL $kind $limit (GET $code, cpu $cpu ms in 1.5 s)"; failed=1
        fi
        kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; pid=
        port=$((port + 1))
    done
done
exit $failed
