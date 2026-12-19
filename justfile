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

# Run the 24 unit and wrapper tests.
test: import
    {{bin}} project test

# Build the unsigned bundle at dist/bhttpd.bnr (runs check and test first).
build: import check test
    {{bin}} project build --all
    @echo "built {{bundle}}"

# Make a self-signed certificate for localhost (once, for HTTPS). Safe to rerun.
cert:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p {{tls_dir}}
    if [ -f {{tls_dir}}/cert.pem ] && [ -f {{tls_dir}}/key.pem ]; then
        echo "certificate already exists in {{tls_dir}}/"
        exit 0
    fi
    openssl req -x509 -newkey rsa:2048 -nodes -days 30 \
        -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
        -keyout {{tls_dir}}/key.pem -out {{tls_dir}}/cert.pem 2>/dev/null
    echo "made {{tls_dir}}/cert.pem (self-signed, localhost, 30 days)"

# Serve the demo site over plain HTTP at http://localhost:18888 (Ctrl-C to stop).
demo port=http_port: build
    @echo "serving {{demo_root}} at http://127.0.0.1:{{port}}/ (Ctrl-C to stop)"
    {{bin}} run {{bundle}} --root serve_http --allow-net any --allow-crypto --allow-sched \
        --fs-root {{demo_root}} --fuel unlimited 127.0.0.1 {{port}} 0

# Serve the demo site over HTTPS at https://localhost:18443 (Ctrl-C to stop).
demo-tls port=https_port: build cert
    @echo "serving {{demo_root}} at https://127.0.0.1:{{port}}/ (self-signed; use curl -k)"
    {{bin}} run {{bundle}} --root serve_https --allow-net any --allow-crypto --allow-sched \
        --tls-cert {{tls_dir}}/cert.pem --tls-key {{tls_dir}}/key.pem \
        --fs-root {{demo_root}} --fuel unlimited 127.0.0.1 {{port}} 0

# Build native x86-64 Linux programs: dist/bhttpd-serve_http and dist/bhttpd-serve_https.
native: build
    {{bin}} compile {{bundle}} --root serve_http -o dist/bhttpd-serve_http
    {{bin}} compile {{bundle}} --root serve_https -o dist/bhttpd-serve_https
    @echo "built dist/bhttpd-serve_http and dist/bhttpd-serve_https (native x86-64 ELF)"

# Serve the demo with the native HTTP program (Ctrl-C to stop). Folder comes from BINARIC_FS_ROOT.
demo-native port=http_port: native
    @echo "serving {{demo_root}} natively at http://127.0.0.1:{{port}}/ (Ctrl-C to stop)"
    BINARIC_FS_ROOT="{{justfile_directory()}}/{{demo_root}}" \
        "{{justfile_directory()}}/dist/bhttpd-serve_http" 127.0.0.1 {{port}} 0

# Serve the demo with the native HTTPS program (Ctrl-C to stop). Cert from BINARIC_TLS_CERT/KEY.
demo-native-tls port=https_port: native cert
    @echo "serving {{demo_root}} natively at https://127.0.0.1:{{port}}/ (self-signed; use curl -k)"
    BINARIC_FS_ROOT="{{justfile_directory()}}/{{demo_root}}" \
        BINARIC_TLS_CERT="{{justfile_directory()}}/{{tls_dir}}/cert.pem" \
        BINARIC_TLS_KEY="{{justfile_directory()}}/{{tls_dir}}/key.pem" \
        "{{justfile_directory()}}/dist/bhttpd-serve_https" 127.0.0.1 {{port}} 0

# Benchmark nginx, the native server and the bundle with oha (about 10 min). Needs nginx on :80.
bench duration="10s": native
    bench/run.sh {{duration}}
    python3 bench/report.py
    @echo "results in bench/results/ and the README benchmark section"

# Serve any folder: just serve ./some/folder 8080 (plain HTTP, Ctrl-C to stop).
serve folder="demo/www" port="8080": build
    {{bin}} run {{bundle}} --root serve_http --allow-net any --allow-crypto --allow-sched \
        --fs-root {{folder}} --fuel unlimited 127.0.0.1 {{port}} 0

# Start the demo in the background, fetch a page, and stop it. A quick "does it work?".
smoke port=http_port: build
    #!/usr/bin/env bash
    set -euo pipefail
    log=$(mktemp)
    {{bin}} run {{bundle}} --root serve_http --allow-net any --allow-crypto --allow-sched \
        --fs-root {{demo_root}} --fuel unlimited 127.0.0.1 {{port}} 2 >"$log" 2>&1 &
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
    rm -rf dist {{tls_dir}}
    @echo "removed dist/ and {{tls_dir}}/"
