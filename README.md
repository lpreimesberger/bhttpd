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
binaric run dist/bhttpd.bnr --root serve_http --allow-net any \
  --fs-root /tmp/bhttpd-test/www 127.0.0.1 8080 7
```

HTTPS, 7 requests then exit:

```sh
binaric run dist/bhttpd.bnr --root serve_https --allow-net any --allow-crypto \
  --tls-cert /tmp/bhttpd-test/cert.pem --tls-key /tmp/bhttpd-test/key.pem \
  --fs-root /tmp/bhttpd-test/www 127.0.0.1 8443 7
```

The last argument is the request budget. `0` serves forever (see the fuel
note below).

```sh
curl --cacert /tmp/bhttpd-test/cert.pem "https://localhost:8443/hello%20world.txt"
```

## Verified

- `binaric project test`: 19/19 pass (13 unit checks, 6 `test/` wrappers).
- Plain HTTP: GET and HEAD on `index.html`, `hello world.txt` (`%20`), and
  `large.bin` (131072 bytes, byte-identical), plus 404, 405, and the raw `..`
  traversal 400.
- HTTPS (self-signed and CA-signed certs): the same requests through curl and
  openssl, with bodies byte-identical.

## Known limitations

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
