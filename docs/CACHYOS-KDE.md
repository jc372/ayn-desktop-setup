# Sunshine on CachyOS + KDE Plasma (Wayland) — virtual monitor

## The working design (mirrors the Legion machine)

Sunshine 2026.1123 has a **`kwin` capture backend** (KWin ScreenCast over PipeWire).
That is what makes a virtual monitor possible on KDE: `krfb-virtualmonitor` creates a
real KWin output, and Sunshine is pointed at it by name.

    capture = kwin          # sunshine.conf
    output_name = DP-3      # default: the physical panel

Two apps in `apps.json`:

  Desktop          streams the physical panel as-is (5120x1440 here)
  Virtual Monitor  runs `/usr/local/bin/sunshine-vmon-start` before the stream and
                   `sunshine-vmon-stop` after it

`sunshine-vmon-start` creates `Virtual-sunshine-vmon` at the Moonlight client's
resolution, makes it primary, disables every other enabled output, and rewrites
`output_name`. `sunshine-vmon-stop` restores `output_name`, kills the virtual output,
re-enables the outputs from a `kscreen-doctor --json` snapshot, and re-pins the panel.

### Why the physical outputs are disabled during a stream

One Plasma session has one pointer, and Sunshine's absolute mouse is mapped across the
whole screen *layout*. A virtual output therefore only receives the pointer if it is
the **only** output — otherwise the stream shows a screen you cannot move the cursor
on.

### The panel trap (this is what breaks, and the fix)

Disabling the physical output makes plasmashell re-flow its panel onto whatever screen
remains, clamped to that screen's width — the panel ends up on the virtual screen at
1920 px wide and the physical desktop is left without one. Both hooks therefore
re-pin the panel through PlasmaShell's scripting API:

    qdbus6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript '
    var n=screenCount,t=0,w=0;for(var s=0;s<n;s++){var g=screenGeometry(s);if(g.width>w){w=g.width;t=s;}}
    var ps=panels();for(var i=0;i<ps.length;i++){ps[i].screen=t;ps[i].location="bottom";ps[i].lengthMode="fill";ps[i].height=44;}'

If the panel is ever left on the wrong screen, the same snippet repairs it, and a
`kquitapp6 plasmashell && setsid plasmashell &` forces a clean rebuild.

## Dead ends, recorded so they are not repeated

- **VKMS** (`vkms` module, `Virtual-1`) does create a capturable DRM output and Sunshine's
  `kms` backend maps it — but it is not needed once `capture = kwin` is used, and any
  design that toggles outputs on a live session hits the panel trap above.
- **`capture = kms` alone** cannot see a KWin virtual output (it is not a DRM device).
  That was the wrong conclusion that sent this down the VKMS path.
- **`loginctl lock-session`** from a user unit fails with "requires interactive
  authentication"; use `qdbus6 org.freedesktop.ScreenSaver /ScreenSaver Lock`.
- **sudoers last-match wins**: name NOPASSWD drop-ins `99-*` or CachyOS's
  `10-installer` (`%wheel ALL=(ALL) ALL`) overrides them.
- **`findmnt` has no `-q`** here; use `mountpoint -q`.
- **`loginctl` LockedHint stays `no`** under kscreenlocker.
- **The display manager is lightdm**, not SDDM; autologin needs group `autologin`.
- **Sunshine enumerates monitors only at startup** when using `kms`; the `kwin` backend
  resolves the output name per stream, which is why the app hook can switch it live.
