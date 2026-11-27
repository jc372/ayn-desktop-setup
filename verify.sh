#!/usr/bin/env bash
# Check every piece ayn-desktop-setup installs. Read-only; exits with the
# number of failed checks. Needs root (reads the desktop user's private home
# and asks ufw for its rules), so it re-execs itself through sudo.
set -uo pipefail

if [ "$(id -u)" -ne 0 ]; then
  exec sudo -n "$0" "$@" || { echo "verify.sh needs root: sudo $0 $*" >&2; exit 1; }
fi

TARGET_USER="${1:-}"
if [ -z "$TARGET_USER" ]; then
  for home in /home/*; do
    [ -d "$home/.config/hypr" ] && { TARGET_USER=$(basename "$home"); break; }
  done
fi
[ -n "$TARGET_USER" ] || { echo "usage: $0 <desktop-user>" >&2; exit 1; }
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
TARGET_UID=$(id -u "$TARGET_USER")

fails=0
ok()   { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; fails=$((fails+1)); }
note() { printf '  ---- %s\n' "$*"; }
as_user() { runuser -u "$TARGET_USER" -- env HOME="$TARGET_HOME" XDG_RUNTIME_DIR="/run/user/$TARGET_UID" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" OMARCHY_PATH=/usr/share/omarchy PATH=/usr/local/bin:/usr/bin "$@"; }

echo "user: $TARGET_USER ($TARGET_HOME)"

echo "[data drive]"
if mountpoint -q /mnt/data; then
  ok "/mnt/data mounted from $(findmnt -no SOURCE /mnt/data) ($(findmnt -no FSTYPE /mnt/data), $(df -h --output=avail /mnt/data | tail -1 | tr -d ' ') free)"
else
  bad "/mnt/data not mounted"
fi
if grep -qE '^[^#[:space:]][^[:space:]]*[[:space:]]+/mnt/data[[:space:]]' /etc/fstab; then
  fstabline=$(grep -E '^[^#[:space:]][^[:space:]]*[[:space:]]+/mnt/data[[:space:]]' /etc/fstab | head -1)
  case "$fstabline" in
    *nofail*) ok "fstab entry persisted (nofail)" ;;
    *)        note "fstab entry has no nofail — a missing disk will block boot" ;;
  esac
  case "$fstabline" in
    *automount*) note "fstab uses x-systemd.automount (mounts on first access, not at boot)" ;;
  esac
else
  bad "no /mnt/data entry in /etc/fstab — will not mount after reboot"
fi

echo "[session: autologin + lock]"
if grep -ql "User=$TARGET_USER" /etc/sddm.conf.d/*.conf 2>/dev/null; then
  ok "sddm autologin for $TARGET_USER ($(grep -h '^Session=' /etc/sddm.conf.d/*.conf 2>/dev/null | tail -1))"
else
  bad "no sddm autologin for $TARGET_USER — the box boots to a greeter and Sunshine stays down"
fi
lock_wants="$TARGET_HOME/.config/systemd/user/graphical-session.target.wants/omarchy-lock-at-boot.service"
[ -L "$lock_wants" ] && ok "lock-at-boot wired into the graphical session" || bad "lock-at-boot unit not wired in"
[ -x /usr/local/bin/omarchy-lock-at-boot ] && ok "lock-at-boot helper installed" || bad "lock-at-boot helper missing"
lockstate=$(as_user omarchy-shell lock status 2>/dev/null || true)
case "$lockstate" in
  *'"locked":true'*)  ok "session is currently locked" ;;
  *'"locked":false'*) note "session unlocked right now (autologin boots lock ~8s after the session starts)" ;;
  *)                  note "lock state unknown (shell not running for $TARGET_USER)" ;;
esac

echo "[ssh]"
systemctl is-active --quiet sshd && ok "sshd active" || bad "sshd not active"
ss -tlnH 'sport = :22' | grep -q . && ok "listening on :22" || bad "nothing listening on :22"

echo "[tailscale]"
systemctl is-active --quiet tailscaled && ok "tailscaled active" || bad "tailscaled not active"
if tailscale status >/dev/null 2>&1; then
  ok "logged in: $(tailscale status | head -1 | awk '{print $1, $2}')"
else
  bad "not logged in — run: sudo tailscale up --hostname ayn"
fi

echo "[firewall]"
if ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw status | grep -q '22/tcp'          && ok "22/tcp allowed"  || bad "22/tcp not allowed"
  ufw status | grep -q '47984:47990/tcp' && ok "sunshine tcp allowed" || bad "sunshine tcp not allowed"
  ufw status | grep -q '47998:48010/udp' && ok "sunshine udp allowed" || bad "sunshine udp not allowed"
  ufw status | grep -q 'tailscale0'      && ok "tailnet interface allowed" || note "tailscale0 rule missing (tailnet inbound will be dropped)"
else
  note "ufw inactive — no host firewall to configure"
fi

echo "[gpu]"
if nvidia-smi --query-gpu=name --format=csv,noheader >/dev/null 2>&1; then
  ok "nvidia: $(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader)"
  ok "$(nvidia-smi --query-gpu=pstate,temperature.gpu,power.draw,utilization.gpu --format=csv,noheader | sed 's/^/now: /')"
else
  bad "nvidia-smi failed"
fi
vulkaninfo --summary 2>/dev/null | grep -q 'NVIDIA GeForce' && ok "vulkan enumerates the NVIDIA GPU" || bad "no NVIDIA Vulkan device"
[ -e /dev/dri/renderD128 ] && ok "DRM render nodes present" || bad "no /dev/dri/renderD*"

echo "[fans / nct6775]"
tach=""
for f in /sys/class/hwmon/hwmon*/fan*_input; do
  v=$(cat "$f" 2>/dev/null) || continue
  [ "${v:-0}" -gt 0 ] && tach="$tach $(basename "$(dirname "$f")")/$(basename "$f" _input)=$v"
done
[ -n "$tach" ] && ok "fan tach:${tach}" || bad "no fan tachometers — nct6775 not loaded (acpi_enforce_resources=lax)"

echo "[trcc / cooler]"
if pacman -Q trcc-linux >/dev/null 2>&1; then
  ok "trcc $(pacman -Q trcc-linux | awk '{print $2}')"
  as_user trcc daemon-status 2>/dev/null | grep -q running && ok "trcc daemon running for $TARGET_USER" || bad "trcc daemon not reachable"
  if as_user trcc status 2>/dev/null | grep -q 'LED 0'; then
    ok "cooler detected: $(as_user trcc status 2>/dev/null | grep -m1 'LED 0')"
    note "$(as_user trcc status 2>/dev/null | grep -E 'mode:|temp source|brightness' | tr '\n' ' ')"
  else
    bad "cooler device not detected"
  fi
  getent group trcc | grep -qw "$TARGET_USER" && ok "$TARGET_USER in group trcc" || bad "$TARGET_USER not in group trcc"
else
  bad "trcc not installed"
fi

echo "[telemetry]"
plugin="$TARGET_HOME/.config/omarchy/plugins/ayn-thermal"
if [ -x "$plugin/thermals.sh" ]; then
  ok "telemetry script present"
  note "$(as_user "$plugin/thermals.sh")"
else
  bad "thermals.sh missing"
fi
[ -f "$plugin/Thermal.qml" ] && ok "bar widget files present" || bad "Thermal.qml missing"
if jq -e '(.bar.layout // {}) | to_entries[] | .value[]? | select(.id == "ayn.thermal")' "$TARGET_HOME/.config/omarchy/shell.json" >/dev/null 2>&1; then
  ok "bar widget live in the bar"
else
  note "bar widget installed but not in the bar (enable: omarchy plugin enable ayn.thermal right)"
fi
if pgrep -u "$TARGET_USER" -c quickshell >/dev/null 2>&1; then
  ok "quickshell running for $TARGET_USER"
else
  note "no quickshell process for $TARGET_USER (log in to load the widget)"
fi

echo "[sunshine]"
if pacman -Q sunshine >/dev/null 2>&1; then
  ok "sunshine $(pacman -Q sunshine | awk '{print $2}')"
  conf="$TARGET_HOME/.config/sunshine/sunshine.conf"
  if [ -f "$conf" ]; then
    ok "config: $(grep -vE '^\s*(#|$)' "$conf" | tr '\n' ' ')"
  else
    bad "sunshine.conf missing"
  fi
  wants="$TARGET_HOME/.config/systemd/user/graphical-session.target.wants/app-dev.lizardbyte.app.Sunshine.service"
  [ -L "$wants" ] && ok "unit wired into $TARGET_USER's graphical session" || bad "sunshine unit not wired into graphical-session.target"
  ss -tlnH 'sport = :47990' | grep -q . && ok "web UI listening on :47990" || note "web UI not listening yet (starts with the desktop session)"

  echo "[sunshine virtual monitor]"
  if as_user "$TARGET_HOME/.local/bin/sunshine-vmon" status 2>/dev/null | grep -q '^HEADLESS'; then
    ok "virtual monitor: $(as_user "$TARGET_HOME/.local/bin/sunshine-vmon" status 2>/dev/null)"
  else
    bad "no HEADLESS output (sunshine-vmon ensure failed)"
  fi
  grep -q '^output_name *= *HEADLESS' "$TARGET_HOME/.config/sunshine/sunshine.conf" 2>/dev/null \
    && ok "sunshine captures the headless output" || note "output_name not set to HEADLESS-* — streams mirror the physical monitor"
  [ -L "$TARGET_HOME/.config/systemd/user/graphical-session.target.wants/sunshine-vmon.service" ] \
    && ok "vmon unit wired into the graphical session" || bad "sunshine-vmon.service not wired in"
else
  bad "sunshine not installed"
fi

echo
if [ "$fails" -eq 0 ]; then echo "all checks passed"; else echo "$fails check(s) failed"; fi
exit "$fails"
