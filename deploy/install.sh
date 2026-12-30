#!/usr/bin/env bash
# Install on the server, as root, from the unpacked deploy folder. Safe to rerun: it
# replaces programs and units, and never overwrites keys or bhttpd.env.
set -euo pipefail
cd "$(dirname "$0")"

# fail before changing anything if this machine cannot run the programs
command -v openssl >/dev/null || { echo "openssl is required" >&2; exit 1; }
[ -x /usr/sbin/nft ] || { echo "nftables is required (apt install nftables)" >&2; exit 1; }
./bhttpd-serve_http --binaric-help >/dev/null || { echo "these programs do not run here (they need x86-64 and glibc 2.39 or newer)" >&2; exit 1; }

id bhttpd >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin bhttpd
install -d /usr/local/lib/bhttpd /var/www/html
install -d -m 750 -g bhttpd /etc/bhttpd
install -m 755 bhttpd-serve_http bhttpd-serve_https bhttpd-renew renew.sh /usr/local/lib/bhttpd/
install -m 644 bhttpd.nft /usr/local/lib/bhttpd/
install -m 644 bhttpd-firewall.service bhttpd-http.service bhttpd-https.service bhttpd-renew.service bhttpd-renew.timer /etc/systemd/system/

# P-384 keys as the bare 48-byte scalar the key slots want. In the SEC1 DER form openssl
# writes for this curve, the scalar is the 48 bytes after an 8-byte header.
for name in acct leaf; do
    key=/etc/bhttpd/$name.bin
    [ -f "$key" ] && continue
    openssl ecparam -name secp384r1 -genkey -noout -outform DER | dd bs=1 skip=8 count=48 status=none > "$key.new"
    [ "$(stat -c %s "$key.new")" = 48 ] || { echo "could not make $name key" >&2; exit 1; }
    chown root:bhttpd "$key.new"; chmod 640 "$key.new"; mv "$key.new" "$key"
done

systemctl daemon-reload
# the connection limit goes on before the servers start
systemctl enable bhttpd-firewall.service
systemctl restart bhttpd-firewall.service
if [ ! -f /etc/bhttpd/bhttpd.env ]; then
    install -m 644 bhttpd.env.example /etc/bhttpd/bhttpd.env
    echo "Now edit /etc/bhttpd/bhttpd.env, then run this script again."
    exit 0
fi
systemctl enable bhttpd-http.service bhttpd-renew.timer
systemctl restart bhttpd-http.service bhttpd-renew.timer
systemctl start bhttpd-renew.service
# pick up a new program even when the certificate did not need renewing
systemctl try-restart bhttpd-https.service
