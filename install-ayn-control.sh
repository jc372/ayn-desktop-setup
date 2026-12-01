#!/usr/bin/env bash
# Install the ayn control panel (Strata / llama.cpp model launcher on the Arc cards).
# Usage: sudo ./install-ayn-control.sh [--password PW]
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
PW="${2:-}"
if [ "${1:-}" = "--password" ] && [ -n "$PW" ]; then PW="$2"; else PW="ayn-$(tr -dc 'a-f0-9' </dev/urandom | head -c12)"; fi
install -d -m 755 /opt/ayn-control
install -d -m 700 /etc/ayn-control /etc/ayn-control/tls
install -m 755 "$SRC/panel.py" /opt/ayn-control/panel.py
install -m 644 "$SRC/profiles.json" /etc/ayn-control/profiles.json
[ -f /etc/ayn-control/extra.json ] || echo '{"services": {}}' > /etc/ayn-control/extra.json
printf 'hermes:%s' "$PW" > /etc/ayn-control/credentials   # plain user:pass, the panel compares the decoded Basic header
chmod 600 /etc/ayn-control/credentials
if [ ! -f /etc/ayn-control/tls/server.crt ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=ayn-control" \
    -keyout /etc/ayn-control/tls/server.key -out /etc/ayn-control/tls/server.crt >/dev/null 2>&1
  chmod 600 /etc/ayn-control/tls/server.key
fi
install -m 644 "$SRC/ayn-control.service" /etc/systemd/system/ayn-control.service
systemctl daemon-reload
systemctl enable --now ayn-control.service
ufw allow from 192.168.60.0/24 to any port 8191 proto tcp comment ayn-control >/dev/null 2>&1 || true
ufw allow in on tailscale0 to any port 8191 >/dev/null 2>&1 || true
echo "ayn-control: https://$(hostname -I | awk '{print $1}'):8191  user=hermes  password=$PW"
