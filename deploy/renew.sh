#!/usr/bin/env bash
# Get or renew the certificate, then restart the HTTPS server. Runs as root from
# bhttpd-renew.service; the ACME client itself runs as the unprivileged bhttpd user.
# Does nothing while the current certificate is from the same ACME server, names DOMAIN and
# every ALIASES entry
# and has more than 30 days left. `renew.sh --force` skips that check.
set -euo pipefail

CONF=${CONF:-/etc/bhttpd/bhttpd.env}
BIN=${BIN:-/usr/local/lib/bhttpd}
KEYS=${KEYS:-/etc/bhttpd}
RUNAS=${RUNAS-"runuser -u bhttpd --"}
OWNER=${OWNER-bhttpd}
SYSTEMCTL=${SYSTEMCTL-systemctl}
set -a; . "$CONF"; set +a

chain="$SITE/.tls/chain.pem"
issuer="$SITE/.tls/acme-host"

# DOMAIN plus the optional comma-separated ALIASES: every name goes on the one certificate
names="$DOMAIN${ALIASES:+,$ALIASES}"

covers_all_names() {
    local name
    for name in ${names//,/ }; do
        openssl x509 -in "$chain" -noout -checkhost "$name" | grep -q 'does match' || return 1
    done
}

if [ "${1:-}" != --force ] && [ -f "$chain" ] && [ "$(cat "$issuer" 2>/dev/null)" = "$ACME_HOST" ] \
    && openssl x509 -in "$chain" -noout -checkend $((30 * 86400)) >/dev/null \
    && covers_all_names; then
    echo "certificate for $names is current"
    exit 0
fi

# the only directories under SITE that the server user may write
for d in "$SITE/.tls" "$SITE/.well-known" "$SITE/.well-known/acme-challenge"; do
    install -d ${OWNER:+-o "$OWNER"} -m 755 "$d"
done

# renew exits 0 even when issuance fails, so read its first line: the ok flag
out=$($RUNAS "$BIN/bhttpd-renew" --fs-root "$SITE" ${TLS_CA:+--tls-ca "$TLS_CA"} \
    --key-slot "acct=file://$KEYS/acct.bin" --key-slot "leaf=file://$KEYS/leaf.bin" \
    acct leaf "$names" "$EMAIL" .tls/chain.pem "$ACME_HOST" "$ACME_PORT" "$ACME_DIR")
printf '%s\n' "$out"
if [ "$(printf '%s\n' "$out" | head -n 1)" != true ]; then
    echo "renewal FAILED; the previous certificate, if any, is unchanged" >&2
    exit 1
fi

printf '%s\n' "$ACME_HOST" > "$issuer"
$SYSTEMCTL enable bhttpd-https.service
$SYSTEMCTL restart bhttpd-https.service
echo "installed a new certificate for $names"
