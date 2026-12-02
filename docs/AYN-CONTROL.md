# ayn control panel

One page to decide what the Arc cards are doing: big models, several models, or nothing.

- URL: `https://<ayn>:8191` — no login: the page is internal (ufw allows 192.168.60.0/24 and tailscale0
  only, same as Legion's panel). Re-enable the prompt with `"auth": {"enabled": true}` in profiles.json
  (the credentials file is `user:pass`).
- Code: `/opt/ayn-control/panel.py`, config `/etc/ayn-control/profiles.json` (+ `extra.json` for servers created in the UI)
- Unit: `ayn-control.service` (root), drives model servers through `systemctl --user -M hermes@.host`

## What it shows
Machine RAM/CPU/disks, per-card VRAM in use with the processes holding it (xe reports `drm-total-vram0`
in fdinfo, KiB), the model library under `/mnt/data/strata/Models` and `/mnt/data/models`, and every
configured server with live `/v1/models` context plus the last measured prefill/decode from its engine log.

## Workload sets
`big-m` (Gyro-M 125B, 131k), `quick-s` (Gyro-S fully resident), `coder`, `dual` (two models, needs the
second card), `idle`. Sets stop what they do not need before starting what they do.

## Servers
- `persistent` services start through their own unit (`strata-gyrom.service`).
- everything else is launched as a transient `ayn-<key>` user unit from a generated profile in
  `~hermes/.local/state/strata/panel/<key>.json`.
- llama.cpp servers get `source /opt/intel/oneapi/setvars.sh` first — without the oneAPI env,
  `llama-server` reports "No device of requested type available" even though the SYCL build is fine.

## Second card
When more than one discrete card is present, strata rows grow a `+ 2nd card` button that starts the
server with `--peer-device 1 --peer-reserve-mib 600` (second GPU as an expert-cache tier instead of a
separate server). `dual` still means two independent servers on different ports.

## Traps
- Credentials file is **plain** `user:pass`; the panel compares it to the decoded Basic header. A
  base64 file makes every request 401.
- ufw syntax: `ufw allow from 192.168.60.0/24 to any port 8191 proto tcp comment ayn-control`
  (`allow 8191/tcp from ...` is rejected).
- The GPU needs ~1 GB free VRAM; a running game makes strata exit with "this card cannot hold even
  the smallest start" and the panel will say started-but-not-answering.

## Servers and ports

Every Strata model is served on **:8080** — one endpoint, whichever model is loaded. `shared_port` in
`profiles.json` decides it; a service's own `port` field is ignored for the Strata engine (llama.cpp
entries keep theirs). Starting a model stops whatever else holds :8080 first, so the page never produces
two servers on the same port. The **Unload :8080** button (next to the Servers heading) stops every Strata
server, whatever its key, and leaves the port free — that is the "get it off the GPU" button.
