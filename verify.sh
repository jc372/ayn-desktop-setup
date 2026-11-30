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

echo "[session: login behaviour]"
if grep -ql "User=$TARGET_USER" /etc/sddm.conf.d/*.conf 2>/dev/null; then
  ok "sddm autologin for $TARGET_USER ($(grep -h '^Session=' /etc/sddm.conf.d/*.conf 2>/dev/null | tail -1))"
  note "autologin is what forces other users to log you out — remove 30-autologin.conf for shared use"
else
  ok "no autologin: the box boots to the SDDM greeter, any user can log in"
fi
lock_wants="$TARGET_HOME/.config/systemd/user/graphical-session.target.wants/omarchy-lock-at-boot.service"
if [ -L "$lock_wants" ]; then
  [ -x /usr/local/bin/omarchy-lock-at-boot ] && ok "lock-at-boot wired in (autologin mode)" || bad "lock-at-boot unit wired but helper missing"
else
  note "lock-at-boot not installed (only needed together with autologin)"
fi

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
# grep -q in a pipeline trips pipefail via SIGPIPE (same trap as the sunshine log
# check below): read the output into a variable first.
arc=$(lspci -nn 2>/dev/null | grep -i '8086:e20b' || true)
if [ -n "$arc" ]; then
  ok "Arc B580 present: $arc ($(lspci -nnk -s 03:00.0 2>/dev/null | sed -n 's/.*Kernel driver in use: //p'))"
else
  note "no Arc B580 on this host"
fi
vulkaninfo --summary 2>/dev/null | grep -q 'B580' && ok "vulkan enumerates the Arc B580" || bad "no B580 Vulkan device"
vainfo --display drm --device /dev/dri/renderD129 2>/dev/null | grep -q 'VAEntrypointEncSlice'   && ok "VAAPI encodes on renderD129" || note "no VAAPI encode on renderD129 (panel still on the iGPU?)"
[ -e /dev/dri/renderD128 ] && ok "DRM render nodes present" || bad "no /dev/dri/renderD*"
if command -v nvidia-smi >/dev/null 2>&1; then
  bad "nvidia-smi still installed (the NVIDIA card is gone)"
else
  ok "no NVIDIA userspace left"
fi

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

echo "[sunshine: headless remote desktop]"
if pacman -Q sunshine >/dev/null 2>&1; then
  ok "sunshine $(pacman -Q sunshine | awk '{print $2}')"
  conf="$TARGET_HOME/.config/sunshine/sunshine.conf"
  if [ -f "$conf" ]; then
    ok "config: $(grep -vE '^\s*(#|$)' "$conf" | tr '\n' ' ')"
  else
    bad "sunshine.conf missing"
  fi
  grep -q '^system_tray *= *false' "$conf" 2>/dev/null \
    && ok "system_tray off (a failed tray is fatal in a headless session)" \
    || bad "system_tray not disabled — sunshine exits with 'System tray is not initialized'"
  grep -q '^output_name *= *HEADLESS' "$conf" 2>/dev/null \
    && ok "captures the headless output" || note "output_name not HEADLESS-* — streams will mirror the physical monitor"
  legacy="$TARGET_HOME/.config/systemd/user/graphical-session.target.wants/app-dev.lizardbyte.app.Sunshine.service"
  [ -e "$legacy" ] && bad "a graphical-session Sunshine unit is still wired in (port 47990 collision)" \
                   || ok "no competing graphical-session Sunshine unit"

  echo "[remote desktop: sway headless]"
  pacman -Q sway >/dev/null 2>&1 && ok "sway $(pacman -Q sway | awk '{print $2}')" || bad "sway not installed"
  systemctl is-enabled remote-desktop.service >/dev/null 2>&1 \
    && ok "system unit remote-desktop.service enabled (login-independent)" \
    || bad "remote-desktop.service not enabled — the remote desktop will not come up by itself"
  loginctl list-seats --no-legend 2>/dev/null | grep -qw seat1 \
    && ok "seat1 exists (discrete GPU tagged as its own seat)" \
    || note "no seat1 — the session runs without a separate seat"
  seat=$(loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$TARGET_USER" '$3==u && $4=="seat1"{print $1}' | head -1)
  [ -n "$seat" ] && ok "graphical session $seat for $TARGET_USER on seat1" \
                 || note "no session on seat1 right now"
  if pgrep -u "$TARGET_USER" -f "sway -c .*remote.conf" >/dev/null; then
    ok "headless sway running (pid $(pgrep -u "$TARGET_USER" -f "sway -c .*remote.conf" | head -1))"
  else
    bad "headless sway not running"
  fi
  mode=$(as_user "$TARGET_HOME/.local/bin/remote-resize" status 2>/dev/null | tr -d '\r')
  [ -n "$mode" ] && ok "output: $mode" || bad "remote-resize could not read HEADLESS-1"
  rpid=$(pgrep -u "$TARGET_USER" -f "sway -c .*remote.conf" | head -1)
  if [ -n "$rpid" ]; then
    ninp=$(runuser -u "$TARGET_USER" -- env HOME="$TARGET_HOME" XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
             SWAYSOCK="/run/user/$TARGET_UID/sway-ipc.$TARGET_UID.$rpid.sock" \
             swaymsg -t get_inputs 2>/dev/null | jq 'length' 2>/dev/null || echo 0)
    if [ "${ninp:-0}" -gt 0 ]; then
      ok "input devices visible to the compositor: $ninp"
    else
      bad "no input devices in the headless compositor — Moonlight keyboard/mouse/gamepad reach nothing"
    fi
  fi
  systemctl is-active remote-desktop.service >/dev/null 2>&1 \
    && ok "remote-desktop.service active" || bad "remote-desktop.service not active"
  if pgrep -u "$TARGET_USER" -x waybar >/dev/null; then
    ok "clickable bar (waybar) running in the remote session"
  else
    bad "waybar not running — the remote session is a bare desktop"
  fi
  ss -tlnH 'sport = :47990' | grep -q . && ok "web UI listening on :47990" || bad "nothing listening on :47990"
  code=$(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:47990/ 2>/dev/null)
  case "$code" in 401|200) ok "web UI answers ($code, auth required)" ;; *) bad "web UI not answering (got '$code')" ;; esac
  if avahi-browse -rtp _nvstream._tcp 2>/dev/null | grep -q ayn; then
    ok "advertising _nvstream._tcp as ayn"
  else
    note "not advertising on _nvstream._tcp (mDNS) — Moonlight needs the host added by IP"
  fi
  grep -q 'Selected monitor' "$TARGET_HOME/.local/state/remote-desktop.log" 2>/dev/null \
    && ok "capture target: $(grep -h 'Selected monitor' "$TARGET_HOME/.local/state/remote-desktop.log" | tail -1 | sed 's/.*\[wlgrab\] //')" \
    || note "no capture line yet (no stream attempted since start)"
else
  bad "sunshine not installed"
fi

echo
if [ "$fails" -eq 0 ]; then echo "all checks passed"; else echo "$fails check(s) failed"; fi
exit "$fails"
