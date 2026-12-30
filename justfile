# bhttpd: a small static web server written in Binaric.
#
# Run `just` with no arguments to list what you can do.
# The usual flow: `just demo` (builds, then serves the demo site on http://localhost:18888).
#
# You need: `just`, the `binaric` compiler on your PATH, and `openssl` for HTTPS.
# Set BINARIC=/path/to/binaric to use a compiler outside your PATH.

set shell := ["bash", "-euo", "pipefail", "-c"]

bin := env_var_or_default("BINARIC", "binaric")
bundle := "dist/bhttpd.bnr"
demo_root := "demo/www"
tls_dir := "demo/tls"
http_port := "18888"
https_port := "18443"

# List the recipes (the default).
default:
    @just --list

# Check that the compiler is installed and say which version it is.
doctor:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! command -v {{bin}} >/dev/null 2>&1; then
        echo "binaric is not on your PATH." >&2
        echo "Install the Binaric compiler, or run: BINARIC=/path/to/binaric just demo" >&2
        exit 1
    fi
    echo "binaric: $({{bin}} --version | head -1)"
    if command -v openssl >/dev/null 2>&1; then echo "openssl: ok"; else echo "openssl: missing (only needed for HTTPS)"; fi

# Load the library and the test wrappers into the store (run before check/test/build).
import:
    {{bin}} project import-dir lib
    {{bin}} project import-dir test

# Type-check the whole project.
check: import
    {{bin}} project check

# Run the unit and wrapper tests.
test: import
    {{bin}} project test
    {{bin}} store run test_acme_chain_accepts --store .binaric --fuel unlimited | grep -F 'Bool(true)' >/dev/null

# Build the unsigned bundle at dist/bhttpd.bnr (runs check and test first).
build: import check test
    {{bin}} project build --all
    @echo "built {{bundle}}"

# Make a self-signed P-384 certificate and key slot for localhost (once, for HTTPS). Safe to rerun.
cert:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p {{tls_dir}}
    if [ -f {{tls_dir}}/key.bin ] && [ -f {{demo_root}}/demo-chain.pem ]; then
        echo "certificate already exists in {{tls_dir}}/"
        exit 0
    fi
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes -days 30 \
        -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
        -keyout {{tls_dir}}/key.pem -out {{tls_dir}}/cert.pem 2>/dev/null
    # the key slot wants the bare 48-byte scalar
    openssl ec -in {{tls_dir}}/key.pem -noout -text 2>/dev/null | sed -n '/priv:/,/pub:/p' \
        | grep -vE 'priv:|pub:' | tr -d ' :\n' | xxd -r -p | tail -c 48 > {{tls_dir}}/key.bin
    cp {{tls_dir}}/cert.pem {{demo_root}}/demo-chain.pem
    echo "made {{tls_dir}}/cert.pem (self-signed, localhost, 30 days)"

# Serve the demo site over plain HTTP at http://localhost:18888 (Ctrl-C to stop).
demo port=http_port: build
    @echo "serving {{demo_root}} at http://127.0.0.1:{{port}}/ (Ctrl-C to stop)"
    {{bin}} run {{bundle}} --root serve_http --allow-net any --allow-crypto --allow-sched \
        --fs-root {{demo_root}} --fuel unlimited 127.0.0.1 {{port}} 0 ""

# Serve the demo site over HTTPS at https://localhost:18443 (Ctrl-C to stop).
demo-tls port=https_port: build cert
    @echo "serving {{demo_root}} at https://127.0.0.1:{{port}}/ (self-signed; use curl -k)"
    {{bin}} run {{bundle}} --root serve_https --allow-net any --allow-crypto --allow-sched \
        --key-slot demo=file://{{justfile_directory()}}/{{tls_dir}}/key.bin \
        --fs-root {{demo_root}} --fuel unlimited demo demo-chain.pem 127.0.0.1 {{port}} 0

# Build native x86-64 Linux programs: dist/bhttpd-serve_http and dist/bhttpd-serve_https.
native: build
    {{bin}} compile {{bundle}} --root serve_http -o dist/bhttpd-serve_http
    {{bin}} compile {{bundle}} --root serve_https -o dist/bhttpd-serve_https
    @echo "built dist/bhttpd-serve_http and dist/bhttpd-serve_https (native x86-64 ELF)"

# Download files of many sizes from the native servers and compare every byte (HTTP and HTTPS),
# then check the servers survive connection floods and cut off slow clients.
test-serve: native cert
    test/serve_bodies.sh
    test/accept_survives.sh
    test/slow_clients.sh

# Gather everything the server needs into dist/deploy/ (native programs, units, scripts).
package: test-serve
    {{bin}} compile {{bundle}} --root renew -o dist/bhttpd-renew
    rm -rf dist/deploy && mkdir -p dist/deploy
    cp dist/bhttpd-serve_http dist/bhttpd-serve_https dist/bhttpd-renew deploy/* dist/deploy/

# Copy the package to a server and install it: just deploy root@host (needs ssh as root).
deploy host: package
    ssh {{host}} 'mkdir -p /root/bhttpd-deploy'
    scp dist/deploy/* {{host}}:/root/bhttpd-deploy/
    ssh {{host}} /root/bhttpd-deploy/install.sh

# Refresh the generated parts of the landing page in site/ from a signed bundle and a Topos release.
site-build signed_bundle topos_tarball:
    python3 tools/build_site.py {{signed_bundle}} {{topos_tarball}}

# Serve the landing page locally with the native HTTP program (Ctrl-C to stop).
site port=http_port: native
    BINARIC_FS_ROOT="{{justfile_directory()}}/site" "{{justfile_directory()}}/dist/bhttpd-serve_http" 127.0.0.1 {{port}} 0 ""

# Copy the landing page to a server's web root. Live at once; other files there are kept.
site-deploy host:
    tar -C site --mode=a+rX -cz $(ls site) | ssh {{host}} 'tar -xz --no-same-owner -C /var/www/html'

# Serve the demo with the native HTTP program (Ctrl-C to stop). Folder comes from BINARIC_FS_ROOT.
demo-native port=http_port: native
    @echo "serving {{demo_root}} natively at http://127.0.0.1:{{port}}/ (Ctrl-C to stop)"
    BINARIC_FS_ROOT="{{justfile_directory()}}/{{demo_root}}" \
        "{{justfile_directory()}}/dist/bhttpd-serve_http" 127.0.0.1 {{port}} 0 ""

# Serve the demo with the native HTTPS program (Ctrl-C to stop).
demo-native-tls port=https_port: native cert
    @echo "serving {{demo_root}} natively at https://127.0.0.1:{{port}}/ (self-signed; use curl -k)"
    BINARIC_FS_ROOT="{{justfile_directory()}}/{{demo_root}}" \
        "{{justfile_directory()}}/dist/bhttpd-serve_https" \
        --key-slot demo=file://{{justfile_directory()}}/{{tls_dir}}/key.bin \
        demo demo-chain.pem 127.0.0.1 {{port}} 0

# Benchmark nginx, the native server and the bundle with oha (about 10 min). Needs nginx on :80.
bench duration="10s": native
    bench/run.sh {{duration}}
    python3 bench/report.py
    @echo "results in bench/results/ and the README benchmark section"

# Serve any folder: just serve ./some/folder 8080 (plain HTTP, Ctrl-C to stop).
serve folder="demo/www" port="8080": build
    {{bin}} run {{bundle}} --root serve_http --allow-net any --allow-crypto --allow-sched \
        --fs-root {{folder}} --fuel unlimited 127.0.0.1 {{port}} 0 ""

# Start the demo in the background, fetch a page, and stop it. A quick "does it work?".
smoke port=http_port: build
    #!/usr/bin/env bash
    set -euo pipefail
    log=$(mktemp)
    {{bin}} run {{bundle}} --root serve_http --allow-net any --allow-crypto --allow-sched \
        --fs-root {{demo_root}} --fuel unlimited 127.0.0.1 {{port}} 2 "" >"$log" 2>&1 &
    pid=$!
    trap 'kill $pid 2>/dev/null || true' EXIT
    sleep 2
    code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:{{port}}/index.html")
    code404=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:{{port}}/nope")
    wait $pid || true
    echo "GET /index.html -> $code (expected 200)"
    echo "GET /nope       -> $code404 (expected 404)"
    cat "$log"
    [ "$code" = "200" ] && [ "$code404" = "404" ] && echo "smoke: ok"

# Delete the built bundle and the demo certificate (keeps the source).
clean:
    rm -rf dist {{tls_dir}} {{demo_root}}/demo-chain.pem
    @echo "removed dist/ and {{tls_dir}}/"
