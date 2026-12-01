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

### When the desk screen stays blank after a stream

Sunshine runs an app's `undo` command when the app is closed — **not** when a Moonlight
client simply disconnects (the app stays "running" on the host) and not when Sunshine
restarts or crashes. `sunshine-vmon-stop` then never fires: `krfb-virtualmonitor` keeps
running, DP-3 stays disabled, and the monitor at the desk shows "no signal" while
Plasma, Sunshine and the session are all perfectly healthy. Seen on 2026-11-30 after a
22:26 disconnect left the panel dark until the next afternoon.

`sunshine-vmon-guard` (systemd timer, every 2 min) reconciles it:

    no layout state + no krfb      -> nothing to do
    layout state + krfb gone       -> stale: run sunshine-vmon-stop now
    layout state + krfb, no client -> tear down after 3 runs (~6 min without a
                                      Moonlight control connection on 47984/47989/48010)
    krfb without layout state      -> orphan: kill it and restore

The layout-state file (`$XDG_RUNTIME_DIR/sunshine-vmon-layout.json`) is what makes this
safe: it only exists because a virtual-monitor stream started, so the guard never fights
a monitor the user disabled by hand in the display settings.

Heal by hand at any time:

    sudo systemctl start sunshine-vmon-guard.service
    sudo -u jc env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 \
         DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus /usr/local/bin/sunshine-vmon-stop

Remotes as the desk user: `hermes` connects over SSH and cannot open jc's Wayland socket,
so `kscreen-doctor` must be run through `sudo -u jc env ...` — called directly it aborts
(SIGABRT, empty output, exit 134) and looks like a broken tool.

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
