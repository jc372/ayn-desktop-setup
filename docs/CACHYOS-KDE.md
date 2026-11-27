# Same stack on CachyOS / KDE Plasma

Everything except the bar widget is desktop-agnostic: `install.sh` works on any
Arch derivative (it skips the quickshell plugin when `/usr/share/omarchy` is
absent). Differences on CachyOS + KDE:

1. **Packages** — identical, except `nvidia-prime` may come from the CachyOS
   repo and the driver is `nvidia-dkms` (or `nvidia-580xx-dkms` if you keep the
   Pascal branch). Sunshine is in `extra`/AUR rather than the `omarchy` repo.
2. **Session** — Plasma runs on Wayland too, so keep `capture = wlr`; if
   screencopy misbehaves, switch to `capture = kms` (needs the unit to keep
   `CAP_SYS_ADMIN`). Encoding stays `vaapi` on `/dev/dri/renderD129`.
3. **Bar telemetry** — Plasma has no quickshell. Options, in order of how well
   I have seen them work:
   - a **Plasma widget** fed by the same `files/ayn-thermal/thermals.sh`
     (Plasma's command-output / "Command Output" widget can poll it directly);
   - **ksystemstats** custom sensors: CPU package temp and fan RPM are exposed
     by lm-sensors, GPU via NVML;
   - falling back to a small `conky`/`waybar` overlay if Plasma widgets annoy.
4. **Autostart** — `~/.config/autostart/sunshine.desktop` (`Exec=sunshine`) or
   the same user unit; `systemctl --user enable --now app-dev.lizardbyte.app.Sunshine.service`
   works there too.
5. **Cooler daemon** — unchanged: user unit + `loginctl enable-linger`, group `trcc`, udev rules
   come from the TRCC package.

The kernel-module fix (`nct6775 acpi_enforce_resources=lax`) is required there as
well; without it fan RPM reads 0 and any "fan speed" widget shows nothing.
