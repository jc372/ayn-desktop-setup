#!/usr/bin/env bash
# verify-kde-streaming.sh — check the KDE/KWin + VKMS streaming setup.
# Usage: sudo ./verify-kde-streaming.sh [user]
set -uo pipefail
U="${1:-${SUDO_USER:-jc}}"
H=$(getent passwd "$U" | cut -d: -f6)
UID_N=$(id -u "$U")
pass=0; fail=0
ok()   { printf '  PASS %s\n' "$*"; pass=$((pass+1)); }
bad()  { printf '  FAIL %s\n' "$*"; fail=$((fail+1)); }
note() { printf '  ---- %s\n' "$*"; }
as_user() { runuser -u "$U" -- env HOME="$H" XDG_RUNTIME_DIR="/run/user/$UID_N" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID_N/bus" PATH="/usr/local/bin:/usr/bin" "$@"; }
UNIT=app-dev.lizardbyte.app.Sunshine.service

echo "user: $U ($H)"

echo "[vkms virtual monitor]"
[ -d /sys/class/drm/card*-Virtual-1 ] || ls -d /sys/class/drm/*Virtual-1 >/dev/null 2>&1 \
  && ok "Virtual-1 connector present ($(ls -d /sys/class/drm/*Virtual-1 | head -1))" \
  || bad "no Virtual-1 connector - vkms not loaded"
[ -f /etc/modules-load.d/vkms.conf ] && ok "vkms loads at boot" || bad "vkms not in modules-load.d"
card=$(ls -d /sys/class/drm/*Virtual-1 | head -1 | sed 's|.*/card||; s|-.*||')
[ "$(stat -c %G /dev/dri/card$card 2>/dev/null)" = video ] && ok "card$card readable by group video" \
  || bad "card$card not group video (Sunshine cannot capture)"
id -nG "$U" | grep -qw video && ok "$U in group video" || bad "$U not in group video"

echo "[session + autologin]"
grep -qs "autologin-user=$U" /etc/lightdm/lightdm.conf.d/60-autologin.conf \
  && ok "lightdm autologin for $U" || note "no lightdm autologin (sddm or manual?)"
as_user systemctl --user is-enabled vkms-output.service >/dev/null 2>&1 \
  && ok "vkms-output.service enabled" || bad "vkms-output.service not enabled"
as_user systemctl --user is-enabled lock-at-boot.service >/dev/null 2>&1 \
  && ok "lock-at-boot.service enabled" || bad "lock-at-boot.service not enabled"

echo "[vmon guard]"
[ -x /usr/local/bin/sunshine-vmon-guard ] && ok "guard installed" || bad "guard missing"
systemctl is-enabled sunshine-vmon-guard.timer >/dev/null 2>&1 \
  && ok "guard timer enabled" || bad "guard timer not enabled"
systemctl is-active sunshine-vmon-guard.timer >/dev/null 2>&1 \
  && ok "guard timer active" || bad "guard timer not active"

echo "[sunshine]"
grep -q '^capture *= *kms' "$H/.config/sunshine/sunshine.conf" 2>/dev/null \
  && ok "capture = kms" || bad "capture not kms"
grep -q '^output_name *= *Virtual-1' "$H/.config/sunshine/sunshine.conf" 2>/dev/null \
  && ok "output_name = Virtual-1" || bad "output_name not Virtual-1"
as_user systemctl --user is-active "$UNIT" >/dev/null 2>&1 \
  && ok "sunshine service active" || bad "sunshine service not active"
ss -ltn 2>/dev/null | grep -q ':47990' && ok "web UI listening on :47990" || bad "nothing on :47990"
code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 https://127.0.0.1:47990/ 2>/dev/null)
[ -n "$code" ] && [ "$code" != 000 ] && ok "web UI answers ($code)" || bad "web UI not answering"
# note: grep -q in a pipeline trips pipefail via SIGPIPE — read the log into a
# variable first, or this check reports a false failure
sun_log=$(as_user journalctl --user -b -u "$UNIT" --no-pager 2>/dev/null || true)
case "$sun_log" in
  *"DRM screencasting: Virtual-1"*) ok "capture target: Virtual-1" ;;
  *) bad "Sunshine is not capturing Virtual-1 (falls back to the physical panel)" ;;
esac
[ -f "$H/.config/sunshine/sunshine_state.json" ] && ok "web credentials configured" \
  || note "no credentials yet - first visit to :47990 sets them"

echo "[desktop behaviour]"
[ "$(as_user kreadconfig6 --file kwinrc --group Windows --key Placement 2>/dev/null)" = UnderMouse ] \
  && ok "kwin placement = UnderMouse (windows stay where the pointer is)" \
  || note "kwin placement is not UnderMouse - windows may land on the virtual monitor"

echo "[other]"
# findmnt has no -q on this util-linux; it exits 1 with "invalid option"
mountpoint -q /mnt/data && ok "data drive mounted" || bad "data drive not mounted"
systemctl is-active tailscaled >/dev/null 2>&1 && ok "tailscaled active" || bad "tailscaled not active"
# tailscale status exits non-zero when logged out, which inverts an &&/|| chain
if tailscale status >/dev/null 2>&1; then ok "tailscale logged in"; else bad "tailscale not logged in"; fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
