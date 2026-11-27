# Sunshine on CachyOS + KDE Plasma (Wayland)

## What actually works: capture the physical panel

    capture = kms
    output_name = DP-3      # whatever your real connector is called
    encoder   = vaapi

Plus a global `prep-cmd` that locks the session when a stream connects, so the desk is
secure and the stream shows the locker until the right password is typed over
Moonlight. That is the whole design. It works because there is **one display, one
pointer, one layout** — the same reason it "just works" on a laptop.

## Why a virtual monitor is a trap on a single Plasma session

Tried at length on 2026-11-27 and abandoned. The mechanics, in order:

1. A virtual output only carries the pointer if it is the **only** output. One Plasma
   session has one pointer, and Sunshine's absolute mouse is mapped across the whole
   screen *layout*, not across the captured monitor. With the panel also enabled, the
   stream shows an empty screen and the cursor is on the physical display — exactly
   what the user reported: "the pointer I was controlling was on the main monitor".
2. Making the virtual output the only screen means disabling the panel, and that is
   destructive: plasmashell re-flows and **re-assigns its panel** (it landed on the
   virtual screen, clamped to 1920 wide), and screen indices shuffle between
   `screenCount`/`screenGeometry` calls. Recovery is a plasmashell restart plus
   re-pinning the panel via the scripting API:
   `ps[i].screen = <widest screen>; ps[i].location="bottom"; ps[i].lengthMode="fill"`.
3. Two outputs at the same origin (both 0,0) produce the "screen inside a screen"
   look — the locker renders inside the virtual area.

VKMS itself works (`vkms` module, `Virtual-1`, Sunshine `capture=kms` maps it, KWin
drives it on the iGPU with OpenGL ES), and `install-kde-streaming.sh --vkms` still
sets it up — but it is only usable when the virtual output is the sole screen, which
costs the panel layout. Not worth it on a machine you also sit at.

## Other traps found along the way

- **Sunshine enumerates KMS monitors only at startup**; changing outputs later has no
  effect until restart (no new monitor list is logged).
- **DRM card numbering shifts between boots** — never pin `adapter_name`; let Sunshine
  map by `output_name` across all cards.
- **The display manager is lightdm here, not SDDM**, and autologin needs membership of
  group `autologin`.
- **sudoers last-match wins**: CachyOS ships `10-installer` granting
  `%wheel ALL=(ALL) ALL`, so a NOPASSWD drop-in named `10-*` is overridden. Name it `99-*`.
- **`loginctl lock-session` from a user unit fails** with "requires interactive
  authentication"; lock through the session's own bus instead:
  `qdbus6 org.freedesktop.ScreenSaver /ScreenSaver Lock`.
- **`findmnt` has no `-q`** on this util-linux; use `mountpoint -q`.
- **`loginctl` LockedHint stays `no`** under kscreenlocker even when locked.
