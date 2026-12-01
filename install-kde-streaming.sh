#!/usr/bin/env bash
# install-kde-streaming.sh — Sunshine with a VKMS virtual monitor on KDE Plasma (Wayland).
#
# This is the KDE counterpart to the sway/headless design in docs/REMOTE-DESKTOP.md.
# Capture is capture=kwin (KWin ScreenCast over PipeWire); the "virtual monitor" is a
# KWin output created by krfb-virtualmonitor at stream time (sunshine-vmon-start/stop).
# VKMS is retired: capture=kms cannot see a KWin virtual output. --vkms survives only
# as a dead opt-in for old layouts.
#
# Usage: sudo ./install-kde-streaming.sh [--user jc]
# Idempotent: safe to re-run.
set -euo pipefail

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FILES="$REPO_DIR/files/kde"
TARGET_USER=""

while [ $# -gt 0 ]; do
  case "$1" in
    --user) TARGET_USER="$2"; shift 2 ;;
    --vkms) WANT_VKMS=1; shift ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "run with sudo"

if [ -z "$TARGET_USER" ]; then
  TARGET_USER=${SUDO_USER:-$(loginctl list-sessions --no-legend | awk '$3!="" && $3!="root"{print $3;exit}')}
fi
[ -n "$TARGET_USER" ] || die "could not determine the desktop user; pass --user <name>"
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
TARGET_UID=$(id -u "$TARGET_USER")
[ -d "$TARGET_HOME" ] || die "no home directory for $TARGET_USER"
as_user() { runuser -u "$TARGET_USER" -- env HOME="$TARGET_HOME" XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" PATH="/usr/local/bin:/usr/bin" "$@"; }
user_ctl() { as_user systemctl --user "$@"; }
log "desktop user: $TARGET_USER ($TARGET_HOME)"

# ---- 1. VKMS (opt-in only: --vkms) -----------------------------------------
# A virtual output is NOT the default. Verified the hard way: in a single Plasma
# session, an absolute mouse is mapped across the whole screen *layout*, so a
# virtual monitor only carries the pointer if it is the ONLY output — and switching
# the physical panel off makes plasmashell re-flow and re-assign its panel, clamped
# to the virtual screen's width. Capturing the physical panel keeps one display, one
# pointer and one layout intact (the laptop situation, where this just works).
if [ "${WANT_VKMS:-0}" = "1" ]; then
log "vkms virtual DRM device (opt-in)"
install -m 644 "$FILES/vkms.conf" /etc/modules-load.d/vkms.conf
modprobe vkms
ls /sys/class/drm/*Virtual-1 >/dev/null 2>&1 || die "vkms loaded but no Virtual-1 connector appeared"

# The card is root:root; the desktop user cannot open it for capture otherwise.
install -m 644 "$FILES/71-vkms-perms.rules" /etc/udev/rules.d/71-vkms-perms.rules
udevadm control --reload
udevadm trigger --subsystem-match=drm
usermod -aG video "$TARGET_USER"
echo "    Virtual-1: $(ls -d /sys/class/drm/*Virtual-1 | head -1)"
fi

# ---- 2. session-start wiring ------------------------------------------------
log "session units (virtual monitor, lock at boot)"
install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$TARGET_HOME/.local/bin"
if [ "${WANT_VKMS:-0}" = "1" ]; then
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$FILES/vkms-output"  "$TARGET_HOME/.local/bin/vkms-output"
fi
install -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$FILES/lock-at-boot"   "$TARGET_HOME/.local/bin/lock-at-boot"
install -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$FILES/stream-mode"    "$TARGET_HOME/.local/bin/stream-mode"
install -d -o "$TARGET_USER" -g "$TARGET_USER" "$TARGET_HOME/.config/systemd/user"
if [ "${WANT_VKMS:-0}" = "1" ]; then
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/vkms-output.service" "$TARGET_HOME/.config/systemd/user/"
fi
install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/lock-at-boot.service" "$TARGET_HOME/.config/systemd/user/"

# ---- 3. Sunshine -----------------------------------------------------------
log "sunshine: KWin capture backend + virtual-monitor app"
# krfb-virtualmonitor creates a real KWin output; Sunshine's kwin backend captures it
# over PipeWire. This is the mechanism that works on KDE (verified against the Legion
# setup): capture = kwin, and the "Virtual Monitor" app swaps the virtual output in
# for the duration of the stream.
pacman -S --needed --noconfirm krfb jq >/dev/null || echo "    !! install krfb/jq by hand"
install -m 755 -o root -g root "$FILES/sunshine-vmon-start" /usr/local/bin/sunshine-vmon-start
install -m 755 -o root -g root "$FILES/sunshine-vmon-stop"  /usr/local/bin/sunshine-vmon-stop
# Guard: Sunshine skips the app undo command when a Moonlight client just disconnects
# (the app stays "running"), so the physical output would stay disabled after the
# stream ends -- the desk monitor reads "no signal" until someone re-enables it. Same
# after a Sunshine crash. The timer reconciles the layout on its own.
install -m 755 -o root -g root "$FILES/sunshine-vmon-guard" /usr/local/bin/sunshine-vmon-guard
WAYLAND_DISPLAY_NAME=$(as_user bash -c 'ls /run/user/$UID/wayland-* 2>/dev/null | head -1' | xargs -r basename 2>/dev/null)
WAYLAND_DISPLAY_NAME=${WAYLAND_DISPLAY_NAME:-wayland-0}
for unit in sunshine-vmon-guard.service; do
  sed -e "s|@USER@|$TARGET_USER|g" -e "s|@HOME@|$TARGET_HOME|g" \
      -e "s|@UID@|$TARGET_UID|g" -e "s|@WAYLAND_DISPLAY@|$WAYLAND_DISPLAY_NAME|g" \
      "$FILES/$unit" > "/etc/systemd/system/$unit"
  chmod 644 "/etc/systemd/system/$unit"
done
install -m 644 "$FILES/sunshine-vmon-guard.timer" /etc/systemd/system/sunshine-vmon-guard.timer
systemctl daemon-reload
systemctl enable --now sunshine-vmon-guard.timer
echo "    guard timer: $(systemctl is-active sunshine-vmon-guard.timer) ($WAYLAND_DISPLAY_NAME)"
SUNSHINE_UNIT=app-dev.lizardbyte.app.Sunshine.service
install -d -o "$TARGET_USER" -g "$TARGET_USER" "$TARGET_HOME/.config/sunshine"
install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/sunshine-kde.conf" "$TARGET_HOME/.config/sunshine/sunshine.conf"
# a stream takes the display over: one session means one pointer, so the streamed
# screen is only controllable if the physical panel is off while streaming
install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/apps.json" "$TARGET_HOME/.config/sunshine/apps.json"
# capture=kwin + krfb needs no vkms ordering; the drop-in only exists for the opt-in path
if [ "${WANT_VKMS:-0}" = "1" ]; then
  install -d -o "$TARGET_USER" -g "$TARGET_USER" "$TARGET_HOME/.config/systemd/user/$SUNSHINE_UNIT.d"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/sunshine-after-vkms.conf" \
          "$TARGET_HOME/.config/systemd/user/$SUNSHINE_UNIT.d/after-vkms.conf"
fi

# ---- 4. autologin (the session must exist without anyone at the keyboard) ---
log "autologin"
if systemctl is-enabled lightdm.service >/dev/null 2>&1 || [ -x /usr/sbin/lightdm ]; then
  install -d /etc/lightdm/lightdm.conf.d
  sed "s/^autologin-user=.*/autologin-user=$TARGET_USER/" "$FILES/60-autologin.conf" \
    > /etc/lightdm/lightdm.conf.d/60-autologin.conf
  groupadd -r autologin 2>/dev/null || true
  gpasswd -a "$TARGET_USER" autologin >/dev/null
  echo "    lightdm autologin for $TARGET_USER"
elif [ -d /etc/sddm.conf.d ] || [ -x /usr/bin/sddm ]; then
  mkdir -p /etc/sddm.conf.d
  printf '[Autologin]\nUser=%s\nSession=plasma\nRelogin=false\n' "$TARGET_USER" > /etc/sddm.conf.d/30-autologin.conf
  echo "    sddm autologin for $TARGET_USER"
else
  echo "    !! no supported display manager found; set autologin by hand"
fi

# ---- 5. window placement ---------------------------------------------------
log "kwin placement (keep windows off the virtual monitor)"
bash "$FILES/70-kwin-placement.sh" || echo "    !! could not set placement (no session running?)"

# ---- 6. enable units -------------------------------------------------------
log "enable user units"
user_ctl daemon-reload
enable_units="lock-at-boot.service $SUNSHINE_UNIT"
[ "${WANT_VKMS:-0}" = "1" ] && enable_units="vkms-output.service $enable_units"
# shellcheck disable=SC2086
user_ctl enable $enable_units 2>&1 | sed 's/^/    /' || true

log "done"
cat <<EOF
    Verify with:  sudo ./verify-kde-streaming.sh $TARGET_USER
    Blank desk screen after streaming?  sudo systemctl start sunshine-vmon-guard.service
    Sunshine web UI: https://$(hostname):47990  (set credentials on first visit)
EOF
