# ayn-desktop-setup

Reproducible remote access + thermal telemetry for the **ayn** workstation
(ASUS Z890 AYW GAMING WIFI W, Core Ultra / Arrow Lake-S, GTX 1070, Thermalright
ARGB cooler, Omarchy 4.5). Written after the box was reimaged and every previous
config was lost, so this is the rebuild path for Omarchy *and* for a return to
CachyOS/KDE.

## What it sets up

| Piece | What you get | Mechanic |
|---|---|---|
| SSH | key login as `hermes` from the Hermes host | `sshd` + key in `authorized_keys` |
| Tailnet | node `ayn`, reachable off-LAN | `tailscaled` + `ufw allow in on tailscale0` |
| Sunshine | Moonlight game streaming, auto-starts with the desktop | user unit `app-dev.lizardbyte.app.Sunshine.service`, `capture=wlr`, `encoder=vaapi` |
| Virtual monitor | streams a private headless desktop instead of mirroring the ultrawide | Hyprland `HEADLESS-1` output + `output_name` + per-client resize |
| Cooler | Thermalright ARGB ring on `0416:8001`, temp-linked | `trcc` 9.12.2 + `trcc-daemon` user unit + `trcc` group |
| Board fans | real RPM (`nct6799`) instead of `0 rpm` | `nct6775` with `acpi_enforce_resources=lax` |
| Bar widget | CPU/GPU °C + fan RPM in the Omarchy bar | quickshell plugin `ayn.thermal` |
| GPU | GTX 1070 usable via `prime-run`, Intel iGPU does encoding | `nvidia-580xx` + `nvidia-prime` |
| Data drive | `LABEL=Data` ext4 auto-mounted at `/mnt/data` on every boot, and visible in Files | `/etc/fstab` entry with `nofail` + `x-gvfs-show` |
| Boot | boots straight into the desktop and locks itself, so the session (and Sunshine) is always up | SDDM autologin + `omarchy-lock-at-boot` user unit |

## Quick start

```bash
git clone https://github.com/jc372/ayn-desktop-setup.git
cd ayn-desktop-setup
sudo ./install.sh            # idempotent; --user jc to name the desktop user
sudo tailscale up --hostname ayn
./verify.sh jc               # every check with PASS/FAIL
```

Then log out and back in as the desktop user: Sunshine starts with the graphical
session and the `ayn.thermal` widget appears in the bar. First visit to
`https://ayn:47990` asks you to create the web credentials.

### Why the data drive needs `x-gvfs-show`

GNOME Files only lists mounts the GLib volume monitor considers user-visible.
A root fstab mount under /mnt reports `HintSystem: true` via udisks2 and is
hidden — `gio mount -l` shows only bare drives. The fix is `x-gvfs-show` (plus
`x-gvfs-name=` / `x-gvfs-icon=` for a nicer label) in the fstab options, then a
`systemctl daemon-reload` and a remount. Verify with `gio mount -l`, which should
grow a `Volume(0): Data` / `Mount(0): Data -> file:///mnt/data` entry.

## Multiple users at once — what does NOT work

Omarchy is single-session by design (`omarchy system` offers only logout / reboot /
shutdown / lock) and SDDM hands the seat to one graphical session at a time. Do not
"fix" that with SDDM's `SwitchToGreeter`: on this machine it wedges the display.

    sddm-helper: Failed to take control of "/dev/tty1" ("jc"): Operation not permitted
    sddm: Greeter stopped. SDDM::Auth::HELPER_TTY_ERROR
    sddm: Jumping to VT 1

SDDM starts the greeter on VT1, which the autologin session already occupies, cannot
take it over, jumps there anyway, and leaves seat0 with **no active session**.
Hyprland stays alive and answers its IPC socket, but owns no DRM master, so the
panel shows a frozen frame. Symptom: SSH fine, `loginctl show-seat seat0` has an
empty ActiveSession, `hyprctl monitors` still lists both outputs.

Recovery (no reboot): `sudo systemctl restart sddm` — autologin brings the user back
on a fresh session; running applications are lost. Neither `loginctl activate <id>`
nor `chvt 1` restores a session that logind has already dropped.

The VT-collision is structural here: with autologin there is no greeter at boot, so
the session inherits SDDM's display VT (1), and a later greeter asks for the same VT.

The safe way to have two people logged in: give the second user their own VT and
their own compositor — Ctrl+Alt+F3 for a getty, log in there, then

    uwsm start -e -D Hyprland hyprland.desktop

Both sessions keep running; flip between them with Ctrl+Alt+F1 / Ctrl+Alt+F3. This
never asks SDDM to move the seat. (Not yet exercised on this box — test the VT switch
first; it is the only piece that can surprise you.)

Shared state caveat: each user gets their own PipeWire, D-Bus and Steam session, and
a library owned by one user is not writable by the other (needs a shared group dir).

## Virtual monitor

Sunshine captures a Hyprland **headless output**, not the physical 5120x1440 panel:

    hyprctl output create headless            # once, at session start
    hyprctl eval 'hl.monitor({ output = "HEADLESS-1", mode = "<w>x<h>@<fps>",
                               position = "auto", scale = 1 })'

`~/.local/bin/sunshine-vmon` does that (`ensure` / `up` / `reset` / `status`) and
`sunshine-vmon.service` runs `ensure` from `graphical-session.target`.
`sunshine.conf` sets `output_name = HEADLESS-1`, and the global `prep-cmd` in
`apps.json` calls `sunshine-vmon up` before a stream (Sunshine exports
`SUNSHINE_CLIENT_WIDTH/HEIGHT/FPS`) and `reset` after it, so every Moonlight
client gets a monitor at its own resolution.

Two Hyprland-specific traps:

- `hyprctl keyword monitor ...` is refused on the Lua parser
  ("keyword can't work with non-legacy parsers") — use `hyprctl eval 'hl.monitor({...})'`.
- A headless output has an empty description, so Sunshine logs
  `[wlgrab] Selected monitor [] for streaming`. That is not a failure: pointing
  `output_name` at the physical panel prints its description instead
  (`Selected monitor [Microstep MPG 491C OLED (DP-6)]`), which is how to tell the
  two apart.

The physical monitor stays on and usable; the stream is a separate virtual
desktop. Revert with `output_name = DP-6` in sunshine.conf if you want mirroring.

## Boot behaviour

`/etc/sddm.conf.d/30-autologin.conf` logs `jc` into Hyprland at boot, so Sunshine,
the TRCC daemon and the tailnet come up without anyone at the keyboard.
`omarchy-lock-at-boot.service` then locks the session ~8 s after it starts — but
only when the session began within 5 minutes of boot, so a manual login later in
the day is not locked out. The guard prints its decision to the journal:

    journalctl --user -u omarchy-lock-at-boot -b

Test the lock path without waiting for a reboot (this locks the screen):

    /usr/local/bin/omarchy-lock-at-boot --force

The idle service only runs the screensaver + lock; nothing here suspends the
machine, so it stays reachable.

## Restore from the data drive (no network needed)

The data disk (`sdb1`, ext4, `LABEL=Data`) carries its own copy of this kit:

```
/mnt/data/rebuild/ayn-desktop-setup/     live git clone (git pull to update)
/mnt/data/rebuild/ayn-desktop-setup.tar.gz   snapshot, no .git
/mnt/data/rebuild/RESTORE.md             the 6 commands + gotchas
```

So a reimage becomes: mount the data disk, `cd /mnt/data/rebuild/ayn-desktop-setup`,
`sudo ./install.sh --user jc`. `install.sh` also creates the `/mnt/data` fstab
entry itself (detected by `LABEL=Data`, override with `DATA_LABEL=`/`DATA_MOUNTPOINT=`),
so the mount survives the next reimage too.

## Hardware facts this repo encodes

- GPU 0 is the **Intel Arrow Lake iGPU at `00:02.0`**, GPU 1 is the **GTX 1070 at `01:00.0`**.
  DRM nodes: `renderD128` = NVIDIA, `renderD129` = Intel. The monitor is plugged into the iGPU.
- **NVENC does not work on this box.** ffmpeg 9.0 is built against NVENC API 13.1; the Pascal
  branch driver (580.178.04) tops out at 13.0, so every `h264_nvenc`/`hevc_nvenc` open fails with
  `Function not implemented` (ENOSYS) — in the distro ffmpeg *and* in Sunshine's bundled one.
  Encoding therefore runs on the Intel iGPU (`vaapi`, `adapter_name = /dev/dri/renderD129`), which
  does H.264 High + HEVC Main. The 1070 stays free for rendering.
- Fan tachometers only exist after `nct6775` loads with `acpi_enforce_resources=lax`;
  `asus_wmi` alone exposes temperatures but no RPM. `sensors-detect` is not needed.
- The cooler is an **LED-only** TRCC device (`0416:8001`, 93 LEDs, `segment_count: 0`), so there is
  no seven-segment readout to drive — temperature is shown as a temp-linked colour ramp on the ring
  plus real numbers in the bar widget.
- Omarchy 4 draws its bar with **quickshell** (no waybar, no plasmoids). Bar widgets are plugins:
  `~/.config/omarchy/plugins/<id>/manifest.json` + QML, referenced from `shell.json`
  under `bar.layout.<section>`.

## Verify without trusting the installer

```bash
nvidia-smi --query-gpu=name,driver_version,power.draw,temperature.gpu --format=csv
prime-run glxinfo | grep -i renderer          # NVIDIA GeForce GTX 1070/PCIe/SSE2
ffmpeg -f lavfi -i testsrc -t 2 -vaapi_device /dev/dri/renderD129 \
       -vf format=nv12,hwupload -c:v h264_vaapi -f null -     # encodes clean
trcc system sensors | grep -E 'gpu|fan'
trcc system list-fans
```

Reference numbers from the first successful build (2026-11-27):
`nvidia-smi` 1070 idle P8 139 MHz / 13.5 W, under `prime-run glxgears` P2 860 MHz / 34 W / ~795 fps;
`thermals.sh` → `cpu=56 gpu=45 fanmax=1295 fans=fan1:1295 fan2:1029 fan5:1062 fan6:1041 pwr=14.18 util=10 vram=533`.

## Layout

```
install.sh                  idempotent installer
verify.sh                   read-only PASS/FAIL check
files/sunshine.conf         wlr capture + vaapi encode on renderD129
files/nct6775.conf          module option for fan tachometers
files/modules-load-nct6775.conf
files/trcc-daemon.service   user unit for the cooler daemon
files/ayn-thermal/          quickshell bar widget (manifest + QML + telemetry script)
docs/CACHYOS-KDE.md         same stack on CachyOS/KDE
```

## Gotchas worth remembering

- `omarchy plugin enable` talks to the running shell over IPC — it fails from an SSH session with
  no session bus. Editing `shell.json` directly is equivalent.
- `omarchy` CLI needs `OMARCHY_PATH=/usr/share/omarchy` and a writable `cwd` when run through
  `runuser`.
- udev grants the seated user `uaccess` on the cooler; group `trcc` is what covers headless/lingering
  sessions. Both are set up here, so the daemon works whether or not someone is logged in.
- Sunshine's `adapter_name` is a render node path here, not an index — with the default
  `/dev/dri/renderD128` it tries to VAAPI-encode on the NVIDIA card and dies.
