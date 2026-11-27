# Sunshine on CachyOS + KDE Plasma (Wayland) — verified 2026-11-27

A virtual monitor that Sunshine streams, on a Plasma host, that comes up by itself
after a reboot and locks itself once it has.

    sudo ./install-kde-streaming.sh --user jc
    sudo ./verify-kde-streaming.sh jc        # 17 checks

Result: `Virtual-1` (VKMS) at 1920x1080 sits to the right of the physical panel.
Sunshine captures it with `capture = kms`; the physical screen stays yours.

## Why this shape

Sunshine on Linux captures through exactly four backends — `kms`, `wlr`, `x11`,
`nvfbc`. KWin is not wlroots, so `wlr` screencopy is unavailable; this build has no
portal backend; and a KWin-internal virtual output is not a DRM device, so `kms`
cannot see it. The only virtual monitor KWin can drive *and* Sunshine can capture is
a real DRM device: **VKMS**, the kernel's virtual KMS driver.

## Traps, in the order they bit

1. **Sunshine enumerates KMS monitors only at startup.** Enabling an output later
   produces no new monitor list (journal line count does not move). If the virtual
   monitor is not up before Sunshine starts, it logs
   `Couldn't map 'Virtual-1' ... Falling back to the first output` and silently
   streams the **physical panel** — which is what "everything was open on the
   virtual monitor" actually was. Fix: `vkms-output.service` plus a Sunshine
   drop-in with `Wants=`/`After=` it.
2. **Card numbering changes between boots** (VKMS was `card2` on one boot, `card1`
   on the next). Never pin `adapter_name`. Match udev on `DRIVERS=="faux_driver"`
   and let Sunshine map by `output_name` across all cards.
3. **VKMS modes stop at 4096 wide**, so it cannot mirror a 5120x1440 panel. The
   virtual screen is its own 1920x1080 area, not a clone.
4. **KWin's default `Smart` placement prefers empty screens**, so new windows and
   restored sessions land on the virtual monitor. Set `Placement=UnderMouse`; if
   windows are still restored there, the saved session is the culprit — back it up
   (`~/.config/session` → `.bak`) and let the next login start clean.
5. **The display manager here is lightdm, not SDDM** (`/etc/lightdm/lightdm.conf.d`),
   and autologin also needs the user in group `autologin`.
6. **sudoers last-match wins.** CachyOS ships `10-installer` granting
   `%wheel ALL=(ALL) ALL`; a drop-in named `10-hermes-nopasswd` is read *before* it
   and therefore overridden — every sudo still asks for a password. Name it `99-*`.
7. **`loginctl` LockedHint stays `no` under kscreenlocker**, so it is not a usable
   lock check; the lock itself works (`loginctl lock-session`).
8. KWin composites on the iGPU (`OpenGL ES`, Mesa ARL) and feeds the VKMS output
   from there — GPU-rendered, not llvmpipe. `ffmpeg -f kmsgrab` on the VKMS card
   fails on its dumb buffers, but Sunshine's GPU→RAM→GPU fallback reads them fine.
9. **No tray icon until `system_tray = true`** — with it off, Sunshine looks dead
   even while serving. The web UI also needs credentials set on first visit.

## What is not set up here

Input: Sunshine's uinput devices reach KWin normally, which is the whole advantage
over the sway design in `docs/REMOTE-DESKTOP.md` — no second seat, no seat tags, no
libinput filtering. Audio capture is untested. Moonlight pairing is untested from
this host (no client available): the encoder list resolves to `h264_vaapi` /
`hevc_vaapi` / `av1_vaapi` on the Intel iGPU, since NVENC is dead on Pascal.

## Controlling the streamed screen (2026-11-27, second round)

A virtual output alone is not a usable remote desktop: one Plasma session has **one
pointer**, and it stays on whichever screen the user is on. Streaming Virtual-1 while
DP-3 is also enabled gives a picture of an empty screen and a cursor you cannot move.

So a stream takes the display over. `files/kde/apps.json` installs a global
`prep-cmd`: `stream-mode start` disables the physical panel when a client connects,
which forces the pointer, window focus and all new windows onto Virtual-1;
`stream-mode stop` brings the panel back and bounces the virtual output so KWin
relocates windows to the physical screen again.

Verified by disabling DP-3 and screenshotting the result: the Plasma panel, open
windows and the cursor all live on Virtual-1 at 1920x1080 and are clickable.
