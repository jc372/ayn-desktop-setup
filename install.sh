#!/usr/bin/env bash
# ayn-desktop-setup — rebuild the ayn workstation's remote access, cooler and
# thermal telemetry from scratch on Arch derivatives (Omarchy / CachyOS / EndeavourOS).
#
# Usage:  sudo ./install.sh [--user jc] [--skip-sunshine] [--skip-trcc]
#                              [--autologin] [--widget]
# Idempotent: safe to re-run; each step reports what it did.
set -euo pipefail

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FILES="$REPO_DIR/files"
TRCC_VERSION="${TRCC_VERSION:-9.12.2}"
TARGET_USER=""
DO_SUNSHINE=1
DO_TRCC=1
DO_AUTOLOGIN=0   # opt-in: autologin is what forces other users to log this one out
DO_WIDGET=0

while [ $# -gt 0 ]; do
  case "$1" in
    --user) TARGET_USER="$2"; shift 2 ;;
    --skip-sunshine) DO_SUNSHINE=0; shift ;;
    --skip-trcc) DO_TRCC=0; shift ;;
    --autologin) DO_AUTOLOGIN=1; shift ;;
    --no-autologin) DO_AUTOLOGIN=0; shift ;;
    --widget) DO_WIDGET=1; shift ;;
    -h|--help) sed -n '2,7p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '    !! %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run with sudo (or as root)"

# ---- pick the desktop user -------------------------------------------------
if [ -z "$TARGET_USER" ]; then
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
    TARGET_USER="$SUDO_USER"
  else
    for home in /home/*; do
      [ -d "$home" ] || continue
      if [ -d "$home/.config/hypr" ] || [ -d "$home/.config/omarchy" ]; then
        TARGET_USER=$(basename "$home"); break
      fi
    done
  fi
fi
[ -n "$TARGET_USER" ] || die "could not determine the desktop user; pass --user <name>"
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
TARGET_UID=$(id -u "$TARGET_USER")
[ -d "$TARGET_HOME" ] || die "home directory for $TARGET_USER not found"
log "desktop user: $TARGET_USER (uid $TARGET_UID, $TARGET_HOME)"

run_user() { runuser -u "$TARGET_USER" -- env HOME="$TARGET_HOME" XDG_RUNTIME_DIR="/run/user/$TARGET_UID" PATH="/usr/local/bin:/usr/bin" "$@"; }
user_systemctl() { run_user systemctl --user "$@"; }

# ---- 1. packages -----------------------------------------------------------
log "packages"
# Intel box: no NVIDIA driver stack. The B580 needs the Intel media/GL/Vulkan/OpenCL
# stack (python-nvidia-ml-py is only useful with an NVIDIA card, for trcc's GPU sensor).
PKGS=(openssh tailscale sunshine python-hid python-dbus
      python-gobject vulkan-tools vulkan-intel libva-utils mesa-utils ffmpeg usbutils
      lm_sensors jq intel-media-driver intel-gpu-tools intel-compute-runtime
      level-zero-loader)
pacman -S --needed --noconfirm "${PKGS[@]}"

# ---- 2. services -----------------------------------------------------------
log "ssh + tailscale services"
systemctl enable --now sshd
systemctl enable --now tailscaled
tailscale status >/dev/null 2>&1 && tailscale status | head -2 || \
  warn "tailscale is not logged in yet: run 'sudo tailscale up --hostname \$(hostname)' and open the printed URL"

# ---- 3. kernel module for board fans --------------------------------------
log "nct6775 (ASUS Super-IO fans + PWM)"
install -m 644 "$FILES/nct6775.conf"              /etc/modprobe.d/nct6775.conf
install -m 644 "$FILES/modules-load-nct6775.conf" /etc/modules-load.d/nct6775.conf
modprobe nct6775 || warn "modprobe nct6775 failed — fan RPM will be missing until reboot"
for f in /sys/class/hwmon/hwmon*/name; do
  [ "$(cat "$f" 2>/dev/null)" = nct6799 ] && echo "    nct6799 present at ${f%/name}"
done

# ---- 4. firewall ----------------------------------------------------------
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q 'Status: active'; then
  log "ufw rules"
  ufw allow 22/tcp comment 'ssh' >/dev/null
  ufw allow 47984:47990/tcp comment 'sunshine' >/dev/null
  ufw allow 48010/tcp comment 'sunshine' >/dev/null
  ufw allow 47998:48010/udp comment 'sunshine' >/dev/null
  ufw allow in on tailscale0 comment 'tailnet' >/dev/null
  echo "    ssh, sunshine, tailnet0 allowed"
else
  warn "ufw not active — skipping firewall rules"
fi

# ---- 5. TRCC (Thermalright cooler) ---------------------------------------
if [ "$DO_TRCC" -eq 1 ]; then
  log "TRCC $TRCC_VERSION"
  if ! pacman -Q trcc-linux >/dev/null 2>&1 || ! trcc --version 2>/dev/null | grep -q "$TRCC_VERSION"; then
    tmp=$(mktemp -d)
    base="https://github.com/Lexonight1/thermalright-trcc-linux/releases/download/v$TRCC_VERSION"
    curl -sSL -o "$tmp/pkg" "$base/trcc-linux-$TRCC_VERSION-1-any.pkg.tar.zst"
    curl -sSL -o "$tmp/sums" "$base/SHA256SUMS.txt"
    ( cd "$tmp" && grep "trcc-linux-$TRCC_VERSION-1-any.pkg.tar.zst" sums | sed "s|trcc-linux-$TRCC_VERSION-1-any.pkg.tar.zst|pkg|" | sha256sum -c - ) \
      || die "TRCC package checksum mismatch"
    pacman -U --noconfirm "$tmp/pkg"
    rm -rf "$tmp"
  else
    echo "    already installed"
  fi

  getent group trcc >/dev/null || groupadd --system trcc
  usermod -aG trcc "$TARGET_USER"
  udevadm control --reload-rules
  udevadm trigger -s hidraw || true
  udevadm trigger -s usb    || true

  # one-time device config (root can reach the device without the group)
  trcc led temp-source 0416:8001 cpu  >/dev/null 2>&1 || warn "could not set LED temp source"
  trcc led mode 0416:8001 temp_linked >/dev/null 2>&1 || warn "could not set LED mode"

  install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$TARGET_HOME/.config/systemd/user"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/trcc-daemon.service" \
          "$TARGET_HOME/.config/systemd/user/trcc-daemon.service"
  loginctl enable-linger "$TARGET_USER"
  for i in $(seq 1 20); do [ -S "/run/user/$TARGET_UID/bus" ] && break; sleep 0.5; done
  user_systemctl daemon-reload
  user_systemctl enable --now trcc-daemon.service
  sleep 2
  run_user trcc daemon-status 2>/dev/null | head -1 || true
fi

# ---- 6. Sunshine on a private headless desktop --------------------------
# Sunshine captures a compositor. Hyprland cannot start without KMS (Aquamarine
# aborts), so the remote desktop is sway on the wlroots headless backend. Input
# is the hard part: Sunshine injects through /dev/uinput, which only a compositor
# *with a seat* can read — hence the discrete GPU is tagged as seat1 and the
# session is parked there via PAMName=login.
if [ "$DO_SUNSHINE" -eq 1 ]; then
  log "sunshine (private headless desktop on seat1)"
  pacman -Q sway >/dev/null 2>&1 || pacman -S --needed --noconfirm sway >/dev/null \
    || die "sway is required for the headless remote desktop"
  pacman -Q swaybg >/dev/null 2>&1 || pacman -S --needed --noconfirm swaybg wmenu >/dev/null || true

  # the streaming user must be able to write /dev/uinput and read the devices it
  # creates; libinput then opens them directly (libseat's noop backend)
  id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx input || usermod -aG input "$TARGET_USER"

  install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 700 "$TARGET_HOME/.config/sunshine"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 600 "$FILES/sunshine.conf" \
          "$TARGET_HOME/.config/sunshine/sunshine.conf"
  install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 755 \
          "$TARGET_HOME/.config/sway" "$TARGET_HOME/.local/bin" \
          "$TARGET_HOME/.local/state" "$TARGET_HOME/.config/systemd/user"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/sway-remote.conf" \
          "$TARGET_HOME/.config/sway/remote.conf"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$FILES/remote-desktop" \
          "$TARGET_HOME/.local/bin/remote-desktop"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$FILES/input-seed" \
          "$TARGET_HOME/.local/bin/input-seed"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$FILES/remote-resize" \
          "$TARGET_HOME/.local/bin/remote-resize"
  # the remote session is UI-first: a clickable bar, launcher and taskbar, so it is
  # usable with a mouse alone (the local Omarchy desktop stays keyboard-driven)
  pacman -Q waybar >/dev/null 2>&1 || pacman -S --needed --noconfirm waybar wofi >/dev/null || warn "could not install waybar/wofi"
  install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$TARGET_HOME/.config/waybar"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/waybar-config.jsonc" \
          "$TARGET_HOME/.config/waybar/config.jsonc"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/waybar-style.css" \
          "$TARGET_HOME/.config/waybar/style.css"
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$FILES/waybar-thermals" \
          "$TARGET_HOME/.local/bin/waybar-thermals"
  if [ ! -f "$TARGET_HOME/.config/sunshine/apps.json" ]; then
    install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/apps.json" \
            "$TARGET_HOME/.config/sunshine/apps.json"
  fi

  install -o root -g root -m 644 "$FILES/71-input-uinput.rules" /etc/udev/rules.d/71-input-uinput.rules
  install -o root -g root -m 644 "$FILES/72-seat1-dgpu.rules" /etc/udev/rules.d/72-seat1-dgpu.rules
  # the seat rule names one specific PCI slot; drop it on other machines
  if ! grep -q "$(basename "$(readlink -f /sys/class/drm/card1/device)" 2>/dev/null)" /sys/class/drm/card1/device/uevent 2>/dev/null; then
    warn "card1 is not the PCI device in 72-seat1-dgpu.rules — adjust the slot before relying on seat1"
  fi
  udevadm control --reload
  udevadm trigger --action=change /sys/class/drm/card1 2>/dev/null || true

  install -o root -g root -m 644 "$FILES/remote-desktop.service" /etc/systemd/system/remote-desktop.service
  systemctl daemon-reload
  systemctl enable --now remote-desktop.service >/dev/null 2>&1 || warn "could not enable remote-desktop.service"

  # one Sunshine per user: a graphical-session instance would fight for 47990
  wants="$TARGET_HOME/.config/systemd/user/graphical-session.target.wants"
  rm -f "$wants/app-dev.lizardbyte.app.Sunshine.service" "$wants/sunshine-vmon.service"
  rm -f "$TARGET_HOME/.config/systemd/user/default.target.wants/remote-desktop.service"
  echo "    system unit remote-desktop.service: sway on seat1 + Sunshine (login-independent)"
  echo "    capture: HEADLESS-1 -> VAAPI on the Intel iGPU; input: /dev/uinput via group input"
fi

# ---- 7. data drive -------------------------------------------------------
DATA_LABEL="${DATA_LABEL:-Data}"
DATA_MOUNTPOINT="${DATA_MOUNTPOINT:-/mnt/data}"
log "data drive (LABEL=$DATA_LABEL -> $DATA_MOUNTPOINT)"
DATA_DEV=$(blkid -L "$DATA_LABEL" 2>/dev/null || true)
if [ -n "$DATA_DEV" ]; then
  UUID=$(blkid -s UUID -o value "$DATA_DEV")
  FSTYPE=$(blkid -s TYPE -o value "$DATA_DEV" || echo ext4)
  mkdir -p "$DATA_MOUNTPOINT"
  OPTS="defaults,nosuid,nodev,nofail,x-systemd.device-timeout=10s,x-gvfs-show,x-gvfs-name=$DATA_LABEL,x-gvfs-icon=drive-harddisk"
  if grep -q "UUID=$UUID" /etc/fstab; then
    if grep "UUID=$UUID" /etc/fstab | grep -q 'x-gvfs-show'; then
      echo "    already in /etc/fstab (with x-gvfs-show)"
    else
      # present but invisible in GNOME Files: rewrite the line with the gvfs hints
      cp -a /etc/fstab "/etc/fstab.bak-$(date +%Y%m%dT%H%M%S)"
      UUID="$UUID" MP="$DATA_MOUNTPOINT" FS="$FSTYPE" OPTS="$OPTS" python3 - <<'PY'
import os, re
uuid, mp, fs, opts = (os.environ[k] for k in ("UUID", "MP", "FS", "OPTS"))
p = "/etc/fstab"
out = []
for line in open(p).read().splitlines():
    if line.startswith(f"UUID={uuid}"):
        out.append(f"UUID={uuid}\t{mp}\t{fs}\t{opts}\t0 2")
    else:
        out.append(line)
open(p, "w").write("\n".join(out) + "\n")
PY
      echo "    /etc/fstab: added x-gvfs-show so the drive lists in Files"
      systemctl daemon-reload
      umount "$DATA_MOUNTPOINT" 2>/dev/null || true
      mount "$DATA_MOUNTPOINT" 2>/dev/null || true
    fi
  else
    cp -a /etc/fstab "/etc/fstab.bak-$(date +%Y%m%dT%H%M%S)"
    printf 'UUID=%s\t%s\t%s\t%s\t0 2\n' "$UUID" "$DATA_MOUNTPOINT" "$FSTYPE" "$OPTS" >> /etc/fstab
    echo "    added to /etc/fstab (nofail, x-gvfs-show, mounts with local-fs.target)"
  fi
  systemctl daemon-reload
  mountpoint -q "$DATA_MOUNTPOINT" || systemctl start "$(systemd-escape --path "$DATA_MOUNTPOINT").mount"
  findmnt --output TARGET,SOURCE,FSTYPE "$DATA_MOUNTPOINT" || warn "could not mount $DATA_MOUNTPOINT"
else
  warn "no filesystem with LABEL=$DATA_LABEL found — skipping (set DATA_LABEL=... to override)"
fi

# ---- 8. autologin + lock on boot ----------------------------------------
if [ "$DO_AUTOLOGIN" -eq 1 ]; then
  log "autologin ($TARGET_USER) + lock on boot"
  SESSION_NAME="${SESSION_NAME:-hyprland-uwsm}"
  [ -f "/usr/share/wayland-sessions/$SESSION_NAME.desktop" ] || SESSION_NAME=hyprland
  install -d -m 755 /etc/sddm.conf.d
  sed -e "s/^User=.*/User=$TARGET_USER/" -e "s/^Session=.*/Session=$SESSION_NAME/" \
      "$FILES/sddm-30-autologin.conf" > /etc/sddm.conf.d/30-autologin.conf
  chmod 644 /etc/sddm.conf.d/30-autologin.conf
  echo "    /etc/sddm.conf.d/30-autologin.conf: User=$TARGET_USER Session=$SESSION_NAME"

  install -o root -g root -m 755 "$FILES/omarchy-lock-at-boot" /usr/local/bin/omarchy-lock-at-boot
  install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$FILES/omarchy-lock-at-boot.service" \
          "$TARGET_HOME/.config/systemd/user/omarchy-lock-at-boot.service"
  wants="$TARGET_HOME/.config/systemd/user/graphical-session.target.wants"
  install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$wants"
  ln -sfn "$TARGET_HOME/.config/systemd/user/omarchy-lock-at-boot.service" "$wants/omarchy-lock-at-boot.service"
  chown -h "$TARGET_USER:$TARGET_USER" "$wants/omarchy-lock-at-boot.service"
  if [ -S "/run/user/$TARGET_UID/bus" ]; then
    user_systemctl daemon-reload
    user_systemctl enable omarchy-lock-at-boot.service >/dev/null 2>&1 || true
  fi
  echo "    lock-at-boot enabled: an autologin session locks ~8s after the session starts"
  echo "    (a manual login later than 5 min after boot is not locked)"
fi

# ---- 9. bar widget (Omarchy / quickshell) -------------------------------
if [ -d /usr/share/omarchy ]; then
  log "quickshell bar widget (ayn.thermal)"
  plugdir="$TARGET_HOME/.config/omarchy/plugins/ayn-thermal"
  WIDGET_WAS_PRESENT=0
  [ -d "$plugdir" ] && WIDGET_WAS_PRESENT=1
  install -d -o "$TARGET_USER" -g "$TARGET_USER" -m 755 "$plugdir"
  for f in manifest.json Thermal.qml thermals.sh; do
    install -o "$TARGET_USER" -g "$TARGET_USER" -m $( [ "$f" = thermals.sh ] && echo 755 || echo 644 ) \
            "$FILES/ayn-thermal/$f" "$plugdir/$f"
  done

  shelljson="$TARGET_HOME/.config/omarchy/shell.json"
  if [ "$WIDGET_WAS_PRESENT" -eq 1 ] && [ "$DO_WIDGET" -eq 0 ]; then
    echo "    already installed — leaving the bar layout alone (use --widget to force it back)"
  elif [ -f "$shelljson" ]; then
    tmp=$(mktemp)
    jq 'if ((.bar.layout.right // []) | any(.id == "ayn.thermal")) then .
        else .bar.layout.right = ((.bar.layout.right // []) + [{id: "ayn.thermal", showFan: true}]) end' \
       "$shelljson" > "$tmp" && install -o "$TARGET_USER" -g "$TARGET_USER" -m 644 "$tmp" "$shelljson"
    rm -f "$tmp"
    echo "    shell.json: ayn.thermal placed in bar.layout.right"
  else
    warn "no $shelljson — add {id: \"ayn.thermal\"} to bar.layout.right yourself"
  fi
  echo "    relogin as $TARGET_USER (or 'omarchy-shell shell rescanPlugins') to load it"
else
  warn "omarchy not installed — skipping the bar widget (see docs/CACHYOS-KDE.md)"
fi

log "done — run ./verify.sh for the full check"
echo "    sunshine web UI: https://$(hostname):47990 (set credentials on first visit)"
