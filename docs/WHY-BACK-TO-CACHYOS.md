# Why this box goes back to CachyOS (2026-11-27)

ayn was rebuilt on Omarchy 4.5 (Hyprland + quickshell) and the whole stack was
brought up there: SSH, tailnet, Sunshine, TRCC cooler, nct6775 fan RPM, data drive
auto-mount, clickable telemetry, and a private headless remote desktop on its own
seat. Everything passed `verify.sh`.

It is being reimaged to CachyOS anyway, for reasons that are about fit, not bugs:

- **The remote-desktop goal is a poor match for Omarchy.** Hyprland cannot run
  without KMS (`CBackend::create() failed!`), so a private streamed desktop has to
  be sway — a second, different desktop to maintain. On CachyOS the plan is an
  Omarchy **VM** for that use case instead of bending the host.
- **Omarchy is keyboard-first by design.** Hyprland + quickshell with SUPER-driven
  everything is fine at the keyboard and awkward over Moonlight, where there is no
  muscle memory and clients often swallow combos. A UI-first remote session can be
  built (this repo has one), but it is not what the desktop is.
- The user prefers CachyOS for this machine.

## What still transfers

`install.sh` is desktop-agnostic and works on any Arch derivative; on KDE it skips
the quickshell plugin. `docs/CACHYOS-KDE.md` lists the KDE-specific differences
(session name, Sunshine package source, bar telemetry options). Everything about
the cooler, fans, data drive, firewall, tailnet and VAAPI encoding is unchanged.

Architecture notes that cost real time and are worth keeping — see
`docs/REMOTE-DESKTOP.md` — in particular: Sunshine captures a compositor (not a
display), its only input path is /dev/uinput, a compositor needs a *seat* to read
those devices, seat tags on virtual input devices silently break libinput
enumeration, and `system_tray = false` is mandatory in a headless session.

## Rebuild after imaging

1. `git clone https://github.com/jc372/ayn-desktop-setup && sudo ./install.sh --user <user>`
2. `sudo ./verify.sh <user>` — expects the data drive, fans, TRCC, GPU, firewall,
   tailnet and Sunshine to all come up.
3. Offline copy (if the network is down): `/mnt/data/rebuild/ayn-desktop-setup.tar.gz`.

The 2TB Data drive (`/dev/sdb1`, label `Data`, ext4) is separate from the NVMe the
OS installs to — do not let the installer touch it.
