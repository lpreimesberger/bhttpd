#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 lpreimesberger
# SPDX-License-Identifier: MIT
#
# Checks that the native servers cut off clients that trickle bytes to hold a connection
# (slowloris), and still serve honest slow downloads in full. Takes about two minutes.
# Needs `just native cert` (and python3).
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir "$work/www"
cp demo/www/demo-chain.pem "$work/www/chain.pem"
head -c 3000000 /dev/urandom >"$work/www/big.bin"   # over 1 MiB: streamed in chunks
head -c 1000000 /dev/urandom >"$work/www/mem.bin"   # under 1 MiB: one reply
head -c 16000000 /dev/urandom >"$work/www/huge.bin" # more than the socket buffers hold

http=${HTTP_PORT:-18984} https=${HTTPS_PORT:-18985}
dist/bhttpd-serve_http --fs-root "$work/www" 127.0.0.1 "$http" 0 "" >"$work/http.log" 2>&1 &
hp=$!; pids+=("$hp")
dist/bhttpd-serve_https --key-slot demo="file://$PWD/demo/tls/key.bin" --fs-root "$work/www" \
    demo chain.pem 127.0.0.1 "$https" 0 >"$work/https.log" 2>&1 &
sp=$!; pids+=("$sp")
for url in "http://127.0.0.1:$http" "https://127.0.0.1:$https"; do
    curl -sk --retry 20 --retry-delay 1 --retry-connrefused -o /dev/null "$url/chain.pem"
done

failed=0
# honest slow downloads: every byte must arrive
for url in "http://127.0.0.1:$http" "https://127.0.0.1:$https"; do
    for f in big.bin:100k mem.bin:50k; do
        name=${f%:*}
        if curl -sk --max-time 90 --limit-rate "${f#*:}" -o "$work/got" "$url/$name" \
            && cmp -s "$work/got" "$work/www/$name"; then
            echo "PASS ${url%%:*} $name at ${f#*:}B/s arrives whole"
        else
            echo "FAIL ${url%%:*} $name at ${f#*:}B/s was cut off"; failed=1
        fi
    done
done

# trickling clients: the server must close its side. Each case holds one connection and
# watches the server's socket count fall back to the listener alone.
python3 -I - "$http" "$https" "$hp" "$sp" "$work/www" <<'PY' || failed=1
import os, socket, ssl, sys, time
http, https, hp, sp = map(int, sys.argv[1:5])
www = sys.argv[5]

def sockets(pid):
    n = 0
    for fd in os.listdir(f"/proc/{pid}/fd"):
        try:
            n += os.readlink(f"/proc/{pid}/fd/{fd}").startswith("socket:")
        except OSError:
            pass
    return n

def body_is_prefix(got, name):
    """a cut-off download may be short, but what arrived must match the file"""
    body = got.split(b"\r\n\r\n", 1)[1]
    with open(f"{www}/{name}", "rb") as f:
        return body == f.read(len(body))

def held(name, pid, idle, limit, step):
    """call step() every 2 s until the server drops the connection"""
    start = time.time()
    time.sleep(0.5)
    while sockets(pid) > idle:
        if time.time() - start > limit:
            print(f"FAIL {name}: still held after {limit} s")
            return False
        try:
            step()
        except OSError:
            pass
        time.sleep(2)
    print(f"PASS {name}: closed after {time.time() - start:.0f} s")
    return True

def connect(port, rcvbuf=None):
    s = socket.socket()
    if rcvbuf:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, rcvbuf)
    s.connect(("127.0.0.1", port))
    return s

def client_tls():
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    inc, out = ssl.MemoryBIO(), ssl.MemoryBIO()
    return ctx.wrap_bio(inc, out), inc, out

def handshake(s):
    tls, inc, out = client_tls()
    while True:
        try:
            tls.do_handshake()
            break
        except ssl.SSLWantReadError:
            s.sendall(out.read())
            inc.write(s.recv(65536))
    s.sendall(out.read())
    return tls, out

idle = {p: sockets(p) for p in (hp, sp)}
ok = True

def drip(s, data):
    it = iter(data)
    return lambda: s.send(bytes([next(it)]))

s = connect(https)
tls, inc, out = client_tls()
try:
    tls.do_handshake()
except ssl.SSLWantReadError:
    pass
ok &= held("https handshake, one byte per 2 s", sp, idle[sp], 20, drip(s, out.read()))
s.close()

s = connect(https)
tls, out = handshake(s)
tls.write(b"GET /chain.pem HTTP/1.1\r\nHost: x\r\n\r\n")
ok &= held("https request, one byte per 2 s", sp, idle[sp], 20, drip(s, out.read()))
s.close()

# a reader that takes 1 KiB every 2 s
for kind, port, pid in (("http", http, hp), ("https", https, sp)):
    time.sleep(1)
    s = connect(port, rcvbuf=4096)
    req = b"GET /huge.bin HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
    if kind == "https":
        tls, out = handshake(s)
        tls.write(req)
        s.sendall(out.read())
    else:
        s.sendall(req)
    got = bytearray()

    def read(sock, size):
        data = sock.recv(size)
        got.extend(data)
        return data

    ok &= held(f"{kind} download read at 512 B/s", pid, idle[pid], 75, lambda: read(s, 1024))
    if kind == "http":
        s.settimeout(20)
        try:
            while read(s, 1 << 20):
                pass
        except OSError:
            pass
        if body_is_prefix(bytes(got), "huge.bin"):
            print("PASS http stalled download: what arrived matches the file")
        else:
            print("FAIL http stalled download: bytes are missing from the middle")
            ok = False
    s.close()

sys.exit(0 if ok else 1)
PY
exit $failed
