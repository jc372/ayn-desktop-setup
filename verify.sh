#!/usr/bin/env bash
# Check every piece ayn-desktop-setup installs. Read-only. Exit code = failures.
set -uo pipefail
TARGET_USER="${1:-$(ls -1 /home | head -1)}"
fails=0
ok()   { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; fails=$((fails+1)); }
note() { printf '  ---- %s\n' "$*"; }
as_user() { runuser -u "$TARGET_USER" -- env HOME="/home/$TARGET_USER" XDG_RUNTIME_DIR="/run/user/$(id -u "$TARGET_USER")" "$@"; }

echo "user: $TARGET_USER"

echo "[ssh]"
systemctl is-active --quiet sshd && ok "sshd active" || bad "sshd not active"
ss -tlnH 'sport = :22' | grep -q . && ok "listening on :22" || bad "nothing on :22"

echo "[tailscale]"
systemctl is-active --quiet tailscaled && ok "tailscaled active" || bad "tailscaled not active"
tailscale status >/dev/null 2>&1 && ok "logged in: $(tailscale status | head -1 | cut -c1-40)" || bad "not logged in (tailscale up)"

echo "[firewall]"
if ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw status | grep -q '22/tcp' && ok "22/tcp allowed" || bad "22/tcp not allowed"
  ufw status | grep -q '47984:47990/tcp' && ok "sunshine tcp allowed" || bad "sunshine tcp not allowed"
else
  note "ufw inactive"
fi

echo "[gpu]"
nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null | grep -q . \
  && ok "nvidia: $(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader)" || bad "nvidia-smi failed"
vulkaninfo --summary 2>/dev/null | grep -q 'NVIDIA GeForce' && ok "vulkan sees the NVIDIA GPU" || bad "no NVIDIA Vulkan device"
ls /dev/dri/renderD128 >/dev/null 2>&1 && ok "DRM render nodes present" || bad "no /dev/dri/renderD*"

echo "[fans]"
grep -lq . /sys/class/hwmon/hwmon*/fan1_input 2>/dev/null && \
  ok "fan tach: $(for f in /sys/class/hwmon/hwmon*/fan1_input; do echo -n "$(cat "$f" 2>/dev/null) "; done) rpm" || bad "no fan tachometers (nct6775 not loaded)"

echo "[trcc / cooler]"
pacman -Q trcc-linux >/dev/null 2>&1 && ok "trcc $(pacman -Q trcc-linux | awk '{print $2}')" || bad "trcc not installed"
as_user trcc daemon-status 2>/dev/null | grep -q running && ok "trcc daemon running for $TARGET_USER" || bad "trcc daemon not reachable"
as_user trcc status 2>/dev/null | grep -q 'LED 0' && ok "cooler device detected" || bad "cooler device not detected"
as_user trcc status 2>/dev/null | grep -oE 'mode: *[A-Z_]+' | head -1 | sed 's/^/  ---- /'

echo "[telemetry]"
as_user /home/$TARGET_USER/.config/omarchy/plugins/ayn-thermal/thermals.sh 2>/dev/null | sed 's/^/  ---- /'
[ -f /home/$TARGET_USER/.config/omarchy/plugins/ayn-thermal/Thermal.qml ] && ok "bar widget installed" || bad "bar widget missing"
jq -e '.bar.layout.right[]? | select(.id == "ayn.thermal")' /home/$TARGET_USER/.config/omarchy/shell.json >/dev/null 2>&1 \
  && ok "bar widget in shell.json" || bad "bar widget not in shell.json"

echo "[sunshine]"
pacman -Q sunshine >/dev/null 2>&1 && ok "sunshine $(pacman -Q sunshine | awk '{print $2}')" || bad "sunshine not installed"
systemctl --user --machine="$TARGET_USER@.host" is-enabled app-dev.lizardbyte.app.Sunshine.service >/dev/null 2>&1 \
  && ok "sunshine unit enabled" || note "sunshine unit enable state needs a login session to confirm"

echo
if [ "$fails" -eq 0 ]; then echo "all checks passed"; else echo "$fails check(s) failed"; fi
exit "$fails"
