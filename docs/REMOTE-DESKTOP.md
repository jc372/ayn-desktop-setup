# Private remote desktop alongside a local user

Goal: one user streams a *private* desktop with Moonlight while a different user
is logged in at the physical monitor — same machine, same time, no shared screen.

This works on ayn: the remote session renders `HEADLESS-1` with sway on the
wlroots headless backend, Sunshine captures it and encodes with VAAPI on the
Intel iGPU, and the session owns its own seat (`seat1`, tagged onto the discrete
GPU) so keyboard, mouse and gamepad reach it.

## Why it is built this way

Each of these was established by testing on the machine, not by assumption.

| Constraint | Evidence |
|---|---|
| Hyprland cannot host the remote session | `AQ_NO_KMS_REQUIRED=1 AQ_DRM_DEVICES=/dev/null Hyprland` → `CBackend::create() failed!`. Aquamarine requires KMS. |
| sway can | `WLR_BACKENDS=headless sway` renders `HEADLESS-1` with no DRM device at all — it opens render nodes only, never a `card*` node. |
| Sunshine has no X11 capture | capture backends present are `kms` and `wlr` only. The XTEST input code is linked, but with no `x11` capture there is nothing to inject into. |
| Sunshine input is uinput-only | inputtino (`UinputKeyboard`/`UinputMouse`); no virtual-keyboard/pointer Wayland protocols. |
| A compositor needs a seat for input | with no seat, `libinput initialization failed, no input devices` → `sway: wlr_backend_finish: Assertion failed`. |
| Zero devices at startup = no hotplug | libinput is only initialised with the device list present at start; hence `input-seed`, an inert keyboard that exists solely so libinput starts. |
| logind refuses the devices anyway | with a real `seat1` session, `libseat/backend/logind.c: Could not take device: Operation not permitted` — even with `ID_SEAT=seat1`, `TAG+="seat"`, an active VT-less session, and the device listed in `loginctl seat-status seat1`. |
| libseat's `noop` backend works | `LIBSEAT_BACKEND=noop` makes libinput open device nodes with the process's own credentials. Result: `swaymsg -t get_seats` → `capabilities: 3` (pointer+keyboard) with `libvirtualhid_Keyboard` and `libvirtualhid_Mouse_(Absolute)` attached. |
| A failed tray is fatal | `Error: System tray is not initialized` → `Main loop has exited`. Requires `system_tray = false` and `QT_QPA_PLATFORM=offscreen`. |
| PAM sessions escape the unit's cgroup | `PAMName=login` puts sway in its own session scope, so `systemctl restart` does **not** kill it. The launcher must clean up its own processes or it silently adopts a stale compositor. |

## Wiring

| Piece | Path | Role |
|---|---|---|
| system unit | `/etc/systemd/system/remote-desktop.service` | `User=jc`, `PAMName=login`, `XDG_SEAT=seat1`, backend/env; starts at boot |
| launcher | `~/.local/bin/remote-desktop` | kills stale processes, starts `input-seed`, starts sway, resolves `SWAYSOCK`/`WAYLAND_DISPLAY`, then execs Sunshine |
| seed device | `~/.local/bin/input-seed` | inert virtual keyboard so libinput initialises |
| compositor config | `~/.config/sway/remote.conf` | `HEADLESS-1 2560x1440@60Hz`, background, terminal, Alt+Tab bindings |
| Sunshine config | `~/.config/sunshine/sunshine.conf` | `capture=wlr`, `output_name=HEADLESS-1`, `encoder=vaapi`, `system_tray=false` |
| client sizing | `~/.local/bin/remote-resize` | `up`/`reset`/`status` via `swaymsg`, called from `apps.json` prep-cmd |
| udev | `/etc/udev/rules.d/71-input-uinput.rules` | uinput + `Sunshine*`/`libvirtualhid*` device ownership |
| udev | `/etc/udev/rules.d/72-seat1-dgpu.rules` | tags the discrete GPU's PCI slot as `seat1` |

Group membership matters: the streaming user must be in `input` (write
`/dev/uinput`, read the created event nodes). That is what `noop` needs.

## Setting this up on another machine

1. `sudo ./install.sh --user <desktop-user>` — installs packages, udev rules, the
   system unit, configs, and adds the user to `input`.
2. Adjust the two machine-specific bits in `install.sh`/rules:
   - `72-seat1-dgpu.rules` names the PCI slot; check with
     `readlink -f /sys/class/drm/card*/device` and pick the discrete card.
   - `sunshine.conf`'s `adapter_name` (render node for the encoder) — find the
     right one with `vainfo -d /dev/dri/renderD*`.
3. `sudo ./verify.sh <desktop-user>` — every check should pass, including
   `input devices visible to the compositor`.
4. In Moonlight: add the host (or pick it up over mDNS), then enable
   "capture system keyboard shortcuts" so Alt+Tab reaches the session.

## UI-first on purpose

The local Omarchy desktop is keyboard-driven (Hyprland + quickshell, SUPER bindings).
That is a poor fit when the machine is remote — there is no muscle memory for a
compositor you are not sitting at, and Moonlight may not deliver combos at all.
So the streamed session is deliberately the opposite:

  - waybar across the top with clickable Apps / Terminal / Files buttons
  - `wlr/taskbar` in the centre: open windows are icons you can click to focus,
    middle-click to close
  - `wofi --show drun` as the application menu (searchable, mouse-driven)
  - live CPU/GPU temps, hottest board fan and GPU wattage in the bar
    (`waybar-thermals`, reading hwmon by name and nvidia-smi)
  - dialogs and launchers float instead of tiling

Everything is also bound to keys for convenience, but nothing requires them.

Alternative not built: run Hyprland nested inside this headless sway (Aquamarine has
a Wayland backend) to stream the real Omarchy UI. That restores quickshell and the
SUPER bindings, at the cost of a second compositor and the same keyboard-first
navigation.

## Seat tags on input devices are a trap

Tagging the virtual input devices `ID_SEAT=seat1` (which looks necessary when the
session lives on seat1) silently kills all input: wlroots filters libinput's udev
enumeration by the session's seat, and with `LIBSEAT_BACKEND=noop` the session has no
seat of its own, so anything tagged to another seat is filtered out and never opened.
Symptom: `swaymsg -t get_inputs` returns `[]` with no error in the log at all.

Only the GPU carries a seat tag. Input devices must stay untagged, and access is by
file ownership instead (`71-input-uinput.rules` hands `/dev/uinput` and the created
`event*` nodes to the streaming user).

Related trap: adding the streaming user to group `input` also works, but it lets the
remote compositor open the **physical** keyboard and mouse — the local user's typing
then appears in the streamed desktop. Own only the nodes Sunshine creates.

## Known gaps

- **Audio** needs a PipeWire instance in the streaming user's session; from a
  system service Sunshine has none (`Couldn't set default-sink [auto_null]`).
  Enable `pipewire`/`wireplumber` user units with linger, or accept video-only.
- **Mirroring** the streamed output onto a physical monitor attached to the
  discrete card (play locally *and* stream) is not configured yet. Hyprland does
  this natively; on sway the equivalent needs verifying before it is documented
  as working.
- **Seat1 is optional** for video: without it the desktop still streams, only
  input is lost. It exists because a seat is the only route to device access.
