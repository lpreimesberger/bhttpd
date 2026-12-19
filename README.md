# bhttpd

A static file server for HTTP/1.1 and TLS 1.3, written entirely in Binaric
(`.sexpr` RVSDG modules). No Rust, Python, or JavaScript is involved in the
program itself. URL decoding and string helpers come from published Binaric
packages, not from local reimplementations.

- `serve_http`: plain HTTP/1.1 on `net_listen` / `conn_*`.
- `serve_https`: the same loop with a TLS 1.3 handshake (`tls_accept`) and
  `tls_read` / `tls_write`.

Both serve `GET` and `HEAD` from a rooted directory (`--fs-root`), stream file
bodies in 4096-byte chunks (so files larger than the 65535-byte `buf_new` cap
work), and log each request as `METHOD TARGET STATUS` with `stream_write`.

## Architecture

```
lib/
  parse_request.sexpr    pure: request line -> (code, method code, method, target, path)
  mime_for_path.sexpr    pure: extension -> Content-Type
  reason_phrase.sexpr    pure: status code -> reason phrase
  format_head.sexpr      pure: status + mime + length -> response head
  format_log.sexpr       pure: "METHOD TARGET STATUS\n"
  listen_line.sexpr      pure: "listening on port N\n"
  plain_stream_file.sexpr  effects: fs_read loop -> conn_write (4096-byte chunks)
  plain_send_file.sexpr    effects: fs_stat, fs_open, headers, body, 404
  handle_plain.sexpr       effects: read one request, answer, log; returns the conn
  serve_http.sexpr         entry root: listen, accept loop, conn_close/2
  tls_stream_file.sexpr    effects: TLS twin of plain_stream_file (tls_write)
  tls_send_file.sexpr      effects: TLS twin of plain_send_file
  handle_tls.sexpr         effects: TLS twin of handle_plain (tls_read / tls_write)
  serve_https.sexpr        entry root: listen, accept, tls_accept, tls_close/2 + conn_close/2
test/
  test_*.sexpr             bool wrappers over parse_request / mime_for_path, run by project test
keys/
  author.bpub.json         trusted author key (ML-DSA-87 public key only)
  catalog.bpub.json        trusted catalog key (ML-DSA-87 public key only)
```

Public roots (`binaric.json` → `roots`): `serve_http`, `serve_https`,
`parse_request`, `mime_for_path`, `format_head`, `format_log`, `reason_phrase`.
The bundle target `bhttpd` exports `serve_http` and `serve_https`.

### Path safety

`parse_request` rejects with `400`: a missing or malformed request line, a
version other than `HTTP/1.x`, a target that does not start with `/`, an
undecodable percent escape or invalid UTF-8, a NUL byte, a backslash, or a
`..` segment. Other methods get `405`. `/` maps to `index.html`, the query
string is stripped before decoding, and `+` is kept as a literal plus (this is
path decoding, not form decoding). `fs_open` and `fs_stat` add their own
rooted, symlink-free confinement on top.

### Ordering note for TLS

Capability chains with no data dependency between them are unordered. In
`serve_https`, `conn_close/2` depends only on the conn returned by
`tls_accept`, so without an ordering barrier it can run while the TLS session
is still live, and the session then dies with `EPIPE`. The conn close is
therefore ordered after `tls_close/2` with `seq`:

```
((%conn3 %tcx5 %tcex5) (seq %conn2 %tc5 %tce5))
((%cc5 %cce5) (bedrock conn_close/2 %conn3))
```

## Dependencies and attribution

| Package | Namespace | Source | License | Used for |
| --- | --- | --- | --- | --- |
| `binaric-http` (seq 2, bundle `c3232677…c4176`) | `http` | `https://lpreimesberger.github.io/binaric-http` | MIT, Creative Artistic Technology Camp | `http/url_decode` |
| `binaric-primitives-pure` (seq 1, bundle `acf8ce4d…84dd`) | `prims` | `https://lpreimesberger.github.io/binaric-primitives` | MIT, Creative Artistic Technology Camp | `prims/has_prefix`, `has_suffix`, `contains`, `split_once`, `cut`, `strip_prefix` |

Both packages are signed. Trust is anchored in the copies of the author and
catalog `.bpub.json` keys in `keys/`. The same key files apply to both
packages.

## Build, check, test

```sh
binaric project import-dir lib
binaric project import-dir test
binaric project check
binaric project test
binaric project build --all                     # -> dist/bhttpd.bnr
binaric project sbom -o dist/bhttpd.cdx.json
```

## Run

Create a test cert and a document root (the commands below use `/tmp/bhttpd-test`):

```sh
mkdir -p /tmp/bhttpd-test/www && cd /tmp/bhttpd-test
openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 30 \
  -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1"
printf '<html>hi</html>\n' > www/index.html
printf 'hello\n' > "www/hello world.txt"
head -c 131072 /dev/urandom > www/large.bin
```

Plain HTTP, 7 requests then exit:

```sh
binaric run dist/bhttpd.bnr --root serve_http --allow-net any --allow-crypto --allow-sched \
  --fs-root /tmp/bhttpd-test/www 127.0.0.1 8080 7
```

HTTPS, 7 requests then exit:

```sh
binaric run dist/bhttpd.bnr --root serve_https --allow-net any --allow-crypto --allow-sched \
  --tls-cert /tmp/bhttpd-test/cert.pem --tls-key /tmp/bhttpd-test/key.pem \
  --fs-root /tmp/bhttpd-test/www 127.0.0.1 8443 7
```

The last argument is the request budget. `0` serves forever (see the fuel
note below). `--allow-sched` lets the server run one task per connection:
each connection gets its own task, so a client that connects and stalls does
not block the others. Sockets have a 5 s read/idle timeout and a 10 s write timeout.
A connection stays open for keep-alive requests (HTTP/1.1, up to 100 per connection,
one request per read, no pipelining). A second or later request on a connection
reuses the accept-time Date and log timestamp, so they can lag by up to the idle
timeout. `docs/PROPOSAL_conn_timeouts.md` is the runtime proposal this uses.

```sh
curl --cacert /tmp/bhttpd-test/cert.pem "https://localhost:8443/hello%20world.txt"
```

## Verified

- `binaric project test`: 24/24 pass (15 unit checks, 9 `test/` wrappers).
- Plain HTTP: GET and HEAD on `index.html`, `hello world.txt` (`%20`), and
  `large.bin` (131072 bytes, byte-identical), plus 404, 405, and the raw `..`
  traversal 400.
- HTTPS (self-signed and CA-signed certs): the same requests through curl and
  openssl, with bodies byte-identical.

## Caching and validators

A regular file of at most 1 MiB gets a strong `ETag`: the quoted SHA-256 of its
content (`file_etag`, `sha256_hex`). It is sent with `Cache-Control: no-cache`, so
browsers store the file and revalidate it on every use. A request whose
`If-None-Match` equals the ETag gets `304 Not Modified` with no body. That saves
egress, not server work: the file is still read and hashed on each request.
Error responses are `Cache-Control: no-store`.

Every 200 and 304 also carries `Last-Modified` (from `fs_stat/2`, in epoch milliseconds)
and `Date` (from `clock_now_ms`). A request whose `If-Modified-Since` equals
`Last-Modified` gets `304` when it sends no `If-None-Match`. Equality is checked as text,
not as a date comparison, so an older `If-Modified-Since` is answered in full.

## Compression

When the client sends `Accept-Encoding: gzip` and the type is text, JavaScript, JSON or
SVG, a file of at most 1 MiB is sent as `gzip_compress` level 6 with
`Content-Encoding: gzip`. A gzip response has its own ETag, with `-gzip` before the closing
quote, and `Vary: Accept-Encoding` is sent on every 200 and 304.

## Logs

Each request logs `<UTC time> <ip:port> METHOD TARGET STATUS`, for example
`2026-12-18T10:51:04Z 127.0.0.1:34386 GET / 200`. The address comes from `conn_peer_addr`.

## Known limitations

- Files over 1 MiB are streamed without an `ETag` or gzip, since hashing or compressing
  them would mean reading the whole file into memory.
- `If-None-Match` is recognised only as `If-None-Match:` or `if-none-match:`.

- Forever mode (`max_reqs = 0`) needs `--fuel unlimited` on the run command.
  Without it the server stops with `VM execution ran out of fuel` after about
  50 requests. With it, 300 of 300 requests were served.
- One `conn_read` of up to 4096 bytes per connection. Request heads that span
  more than one read are not handled, and there is no keep-alive. Every
  response has `Connection: close`.
- Directories are not indexed, and `/dir/` is a 404.
- `HEAD` sends headers only. `GET` streams the body in 4096-byte reads.
- Self-signed certs work with curl and openssl. Binaric's own TLS client
  (webpki) rejects a self-signed leaf as its own trust anchor (`EPROTO`, 71),
  so use a CA-signed leaf for those clients.

## Store note (package names)

Earlier binaric builds replaced the whole name table on each package install,
which dropped the other namespace. The current compiler keeps both: after
`binaric pkg sync --manifest binaric.json`, the store lists 22 `http/*` and 51
`prims/*` names with no manual merge.

<!-- bench:begin -->
## Benchmarks

Same machine (16 cores, loopback), same 2612-byte landing page, [oha](https://github.com/hatoo/oha) 1.17.0,
10 s per point after a 2 s warm-up. nginx 1.24 (default config, access log on, gzip on);
bhttpd native is `dist/bhttpd-serve_http`; the bundle is `dist/bhttpd.bnr` run by the Binaric runtime.
oha runs on the same machine, so it shares the CPU with the server under test.
Every request returned 200 with no transport errors in these runs. Raw numbers: `bench/results/results.csv`.
Regenerate with `just bench`.

![throughput](bench/results/throughput.svg)

![p99 latency](bench/results/latency.svg)

| server | connections | req/s (identity) | p50 ms | p99 ms | req/s (gzip) |
|---|---:|---:|---:|---:|---:|
| nginx | 1 | 14,343 | 0.06 | 0.12 | 11,781 |
| nginx | 10 | 104,340 | 0.09 | 0.18 | 73,999 |
| nginx | 50 | 157,781 | 0.26 | 1.09 | 105,016 |
| nginx | 200 | 178,468 | 0.66 | 5.52 | 112,670 |
| bhttpd native (ELF) | 1 | 4,238 | 0.22 | 0.49 | 4,047 |
| bhttpd native (ELF) | 10 | 25,375 | 0.35 | 0.98 | 26,236 |
| bhttpd native (ELF) | 50 | 30,821 | 1.41 | 6.13 | 29,756 |
| bhttpd native (ELF) | 200 | 23,315 | 3.94 | 46.66 | 24,342 |
| bhttpd bundle (Binaric runtime) | 1 | 142 | 6.17 | 13.79 | 159 |
| bhttpd bundle (Binaric runtime) | 10 | 1,116 | 9.90 | 11.76 | 1,033 |
| bhttpd bundle (Binaric runtime) | 50 | 1,302 | 39.17 | 86.73 | 1,074 |
| bhttpd bundle (Binaric runtime) | 200 | 1,239 | 141.07 | 537.09 | 744 |

Reading the numbers:
- nginx is far ahead: about 158k req/s at 50 connections (identity), with `sendfile` in C workers.
- The native bhttpd build reaches about 31k req/s at 50 connections, about a fifth of nginx, and stops improving past 50 connections on this machine.
- The bundle, run by the Binaric runtime (its bytecode VM by default), does about 150 req/s at one connection (6 ms per request) and about 1,100 to 1,300 req/s at 10 to 50 connections.
- bhttpd reads the file and computes its SHA-256 ETag on every request. That is why native gzip and identity are close (about 30k each), while nginx gains much more from identity.
- The bundle's p99 at 200 connections is 2.4 s with gzip. Latency grows with concurrency. I haven't measured the cause yet.
<!-- bench:end -->
