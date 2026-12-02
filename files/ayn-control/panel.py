#!/usr/bin/env python3
"""Ayn control panel: what Strata/llama.cpp serves, sized for big and multi-model work."""
import base64, glob, json, os, re, ssl, subprocess, threading, time, urllib.request, urllib.error
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BASE = "/etc/ayn-control"
CONF = os.path.join(BASE, "profiles.json")
EXTRA = os.path.join(BASE, "extra.json")
CREDFILE = os.path.join(BASE, "credentials")
TLS = os.path.join(BASE, "tls")
PORT = 8191
USER = "hermes"
HOME = "/home/hermes"
STRATA = os.path.join(HOME, ".local/bin/strata")
STATEDIR = os.path.join(HOME, ".local/state/strata")
PANELDIR = os.path.join(STATEDIR, "panel")
LAUNCHDIR = os.path.join(STATEDIR, "launch")
MODEL_DIRS = ["/mnt/data/strata/Models", "/mnt/data/models"]
LOCK = threading.Lock()
CARD_CACHE = {"t": 0, "v": None}


def sh(cmd, timeout=120):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout.strip(), p.stderr.strip()
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"
    except Exception as e:
        return 1, "", str(e)


def load_conf():
    with open(CONF) as f:
        conf = json.load(f)
    services = conf.setdefault("services", {})
    if os.path.exists(EXTRA):
        try:
            with open(EXTRA) as f:
                services.update(json.load(f).get("services", {}))
        except Exception:
            pass
    return conf


def save_extra(services):
    with open(EXTRA, "w") as f:
        json.dump({"services": services}, f, indent=1)


def creds():
    with open(CREDFILE) as f:
        return f.read().strip()


def userctl(*args, timeout=120):
    return sh(["systemctl", "--user", "-M", USER + "@.host"] + list(args), timeout)


def unit_of(svc, key):
    return svc.get("unit") or ("ayn-" + key)


def is_active(svc, key):
    rc, out, _ = userctl("is-active", unit_of(svc, key))
    return out.strip() or "unknown"


def is_enabled(svc, key):
    rc, out, _ = userctl("is-enabled", unit_of(svc, key))
    return out.strip() or "no"


def http_json(url, timeout=4):
    try:
        with urllib.request.urlopen(urllib.request.Request(url), timeout=timeout) as r:
            return json.loads(r.read())
    except Exception:
        return None


def wait_up(svc, key, port, timeout):
    t0 = time.time()
    end = t0 + timeout
    while time.time() < end:
        st = is_active(svc, key)
        if st == "active" and http_json("http://127.0.0.1:%d/health" % port, 3):
            return True
        if st in ("failed", "inactive"):
            return False
        if st == "unknown" and time.time() - t0 > 20:
            return False
        time.sleep(2)
    return False


def why_dead(key, n=3):
    """The last thing the engine said, so the page explains the failure instead of hanging."""
    lines = []
    try:
        with open(os.path.join(PANELDIR, key + ".engine.log"), errors="replace") as f:
            lines = [l.strip() for l in f.read().splitlines() if l.strip()][-n:]
    except Exception:
        pass
    if not lines:
        rc, out, err = sh(["sudo", "-u", USER, "env", "XDG_RUNTIME_DIR=/run/user/1001",
                           "journalctl", "--user", "-u", "ayn-" + key, "-n", "3",
                           "--no-pager", "-o", "cat"], 20)
        lines = [l.strip() for l in (out or err).splitlines() if l.strip()][-n:]
    return "why: " + (" | ".join(l[:170] for l in lines) if lines else "no log from the engine")


def wait_down(svc, key, timeout):
    end = time.time() + timeout
    while time.time() < end:
        if is_active(svc, key) in ("inactive", "failed", "unknown"):
            return True
        time.sleep(1.5)
    return False


def mem():
    info = {}
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                k, v = line.split(":", 1)
                info[k] = int(v.strip().split()[0])
    except Exception:
        pass
    tot = info.get("MemTotal", 0) / 1048576
    avail = info.get("MemAvailable", 0) / 1048576
    sw_t = info.get("SwapTotal", 0) / 1048576
    sw_f = info.get("SwapFree", 0) / 1048576
    return {"total_gb": round(tot, 1), "used_gb": round(tot - avail, 1),
            "avail_gb": round(avail, 1), "pct": round(100 * (tot - avail) / tot, 1) if tot else 0,
            "swap_used_gb": round(sw_t - sw_f, 1), "swap_total_gb": round(sw_t, 1)}


def cpu_pct():
    def s():
        with open("/proc/stat") as f:
            v = [int(x) for x in f.readline().split()[1:]]
        return sum(v), v[3] + (v[4] if len(v) > 4 else 0)
    try:
        a = s(); time.sleep(0.25); b = s()
        dt, di = b[0] - a[0], b[1] - a[1]
        return round(100.0 * (dt - di) / dt, 1) if dt else 0.0
    except Exception:
        return 0.0


def la():
    try:
        return [round(float(x), 2) for x in open("/proc/loadavg").read().split()[:3]]
    except Exception:
        return [0, 0, 0]


def uptime():
    try:
        s = float(open("/proc/uptime").read().split()[0])
        d, h, m = int(s // 86400), int(s % 86400 // 3600), int(s % 3600 // 60)
        return ("%dd %dh %dm" % (d, h, m)) if d else ("%dh %dm" % (h, m))
    except Exception:
        return "?"


def disks():
    out = []
    for path in ("/", "/mnt/data"):
        try:
            st = os.statvfs(path)
            tot = st.f_blocks * st.f_frsize / 2**30
            free = st.f_bavail * st.f_frsize / 2**30
            out.append({"label": path, "total_gb": round(tot, 1), "free_gb": round(free, 1),
                        "used_pct": round(100 * (tot - free) / tot, 1) if tot else 0})
        except Exception:
            pass
    return out


def clinfo_devices():
    rc, out, _ = sh(["clinfo"], 20)
    devs, cur = [], {}
    for line in out.splitlines():
        line = line.strip()
        if line.startswith("Device Name"):
            if cur:
                devs.append(cur)
            cur = {"name": line.split(None, 3)[-1].strip()}
        elif line.startswith("Global memory size") and cur:
            m = re.search(r"\(([\d.]+)GiB\)", line)
            if m:
                cur["gb"] = float(m.group(1))
    if cur:
        devs.append(cur)
    return devs


def drm_clients():
    """Per-pid GPU memory from fdinfo (xe reports drm-total-vram0 in KiB), keyed by PCI address."""
    by_pci, procs = {}, {}
    for fd in glob.glob("/proc/[0-9]*/fdinfo/*"):
        try:
            with open(fd) as f:
                txt = f.read()
        except Exception:
            continue
        if "drm-pdev" not in txt:
            continue
        pdev, got = None, 0
        for line in txt.splitlines():
            if line.startswith("drm-pdev:"):
                pdev = line.split(":", 1)[1].strip()
            elif re.match(r"drm-total-(vram0|local0):", line):
                try:
                    got = max(got, int(line.split(":", 1)[1].split()[0]))
                except Exception:
                    pass
        if not pdev or not got:
            continue
        by_pci[pdev] = by_pci.get(pdev, 0) + got * 1024
        pid = fd.split("/")[2]
        procs[(pdev, pid)] = procs.get((pdev, pid), 0) + got * 1024
    return by_pci, procs


def comm(pid):
    try:
        return open("/proc/%s/comm" % pid).read().strip()
    except Exception:
        return "?"


def gpus():
    now = time.time()
    if CARD_CACHE["v"] is not None and now - CARD_CACHE["t"] < 5:
        return CARD_CACHE["v"]
    devs = clinfo_devices()
    by_pci, procs = drm_clients()
    cards = []
    for c in sorted(glob.glob("/sys/class/drm/card[0-9]*")):
        if not re.match(r"card\d+$", os.path.basename(c)):
            continue
        pdir = os.path.join(c, "device")
        pci = os.path.realpath(pdir).split("/")[-1]
        drv = os.path.basename(os.path.realpath(os.path.join(pdir, "driver")))
        rc, out, _ = sh(["lspci", "-s", pci.replace("0000:", ""), "-mm"], 10)
        q = re.findall(r'"([^"]*)"', out or "")
        name = (q[1] + " " + q[2]).strip() if len(q) >= 3 else pci
        tot = None
        key = "B580" if "B580" in name else ("Graphics" if "Intel Graphics" in name or "Intel(R) Graphics" in name else None)
        for d in devs:
            if key and key in d["name"]:
                if key == "Graphics" and "Arc" in d["name"]:
                    continue
                tot = d.get("gb")
                break
        used = by_pci.get(pci, 0) / 2**30
        plist = []
        for (pdev, pid), b in procs.items():
            if pdev == pci:
                plist.append({"pid": pid, "name": comm(pid), "gb": round(b / 2**30, 2)})
        plist.sort(key=lambda x: -x["gb"])
        cards.append({"pci": pci, "driver": drv, "name": name,
                      "total_gb": round(tot, 2) if tot else None,
                      "used_gb": round(used, 2),
                      "free_gb": round(max(0.0, tot - used), 2) if tot else None,
                      "pct": round(100 * used / tot, 1) if tot else None,
                      "procs": plist[:6]})
    CARD_CACHE.update({"t": now, "v": cards})
    return cards


def tail(path, n=65536):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - n))
            return f.read().decode("utf-8", "replace")
    except Exception:
        return ""


def engine_stats(logpath):
    txt = tail(logpath)
    spd = re.findall(r"(\d+) generated in (\d+) ms \(([\d.]+) tok/s\)", txt)
    hit = re.findall(r"decode expert cache hit rate: ([\d.]+)%", txt)
    pre = re.findall(r"read in (\d+) ms \(([\d.]+) tok/s\)", txt)
    out = {}
    if spd:
        out["tokens"], out["decode_tps"] = int(spd[-1][0]), float(spd[-1][2])
    if hit:
        out["cache_hit"] = float(hit[-1])
    if pre:
        out["prefill_tps"] = float(pre[-1][1])
    for line in txt.splitlines()[::-1]:
        if "VRAM free with everything loaded" in line:
            m = re.search(r"(\d+) MiB of VRAM free", line)
            if m:
                out["vram_free_mib"] = int(m.group(1))
            break
    return out


def templates_by_model():
    """Map model gguf path -> strata launch profile that references it."""
    out = {}
    for p in glob.glob(os.path.join(LAUNCHDIR, "*.json")):
        if p.endswith(".choices.json"):
            continue
        try:
            d = json.load(open(p))
        except Exception:
            continue
        a = d.get("args") or []
        if "--native" in a:
            i = a.index("--native")
            if i + 1 < len(a):
                out[a[i + 1]] = p
    return out


def models():
    tpl = templates_by_model()
    out = []
    for d in MODEL_DIRS:
        for p in glob.glob(os.path.join(d, "**", "*.gguf"), recursive=True):
            if os.path.basename(p).startswith("mmproj"):
                continue
            try:
                sz = os.path.getsize(p) / 1e9
            except Exception:
                continue
            q = re.search(r"(IQ\d_[A-Z0-9]+|TQ\d_\d|Q\d_K_[A-Z0-9]+|Q\d_\d|BF16|F16)", os.path.basename(p))
            out.append({"name": os.path.basename(p), "path": p, "size_gb": round(sz, 1),
                        "quant": q.group(1) if q else "?",
                        "strata": p in tpl, "template": tpl.get(p), "engine": "strata" if p in tpl else "llama"})
    out.sort(key=lambda x: -x["size_gb"])
    return out


def service_row(key, svc, conf):
    row = dict(svc)
    row["key"] = key
    row["state"] = is_active(svc, key) if svc.get("unit") or svc.get("transient") else is_active(svc, key)
    row["on"] = row["state"] == "active"
    row["unit"] = unit_of(svc, key)
    row["enabled"] = is_enabled(svc, key) if svc.get("persistent") else "-"
    port = svc.get("port")
    row["live"] = None
    if row["on"] and port:
        d = http_json("http://127.0.0.1:%d/v1/models" % port, 3)
        if d and d.get("data"):
            m = d["data"][0]
            row["live"] = {"id": m.get("id"), "ctx": m.get("max_model_len"),
                           "output": (m.get("limit") or {}).get("output")}
    logp = svc.get("log")
    if not logp and svc.get("profile"):
        cand = os.path.join(PANELDIR, key + ".engine.log")
        if os.path.exists(cand):
            logp = cand
        else:
            try:
                logp = json.load(open(svc["profile"])).get("log")
            except Exception:
                logp = None
    row["stats"] = engine_stats(logp) if logp else {}
    return row


def state():
    conf = load_conf()
    svcs = {k: service_row(k, v, conf) for k, v in conf.get("services", {}).items()}
    active_set = None
    for pkey, p in conf.get("profile_sets", {}).items():
        ok = all(svcs.get(k, {}).get("on") for k in p.get("on", [])) and \
             all(not svcs.get(k, {}).get("on") for k in p.get("off", []))
        if ok:
            active_set = pkey
            break
    cards = gpus()
    discrete = len([c for c in cards if c.get("total_gb") and c["total_gb"] < 40])
    return {"host": os.uname().nodename,
            "stats": {"la": la(), "cpu_pct": cpu_pct(), "mem": mem(), "disks": disks(), "uptime": uptime()},
            "gpus": cards, "discrete_cards": discrete,
            "services": svcs, "profile_sets": conf.get("profile_sets", {}),
            "active_set": active_set, "links": conf.get("links", []),
            "models": models()}


def strata_start(key, svc, peer=False, ctx=None):
    tpl = svc.get("template") or svc.get("profile")
    if not tpl or not os.path.exists(tpl):
        return {"ok": False, "log": ["no launch template for " + key]}
    d = json.load(open(tpl))
    args = list(d.get("args") or [])
    if ctx:
        if "--max-context" in args:
            args[args.index("--max-context") + 1] = str(ctx)
        else:
            args += ["--max-context", str(ctx)]
    if peer:
        if "--peer-device" in args:
            args[args.index("--peer-device") + 1] = "1"
        else:
            args += ["--peer-device", "1", "--peer-reserve-mib", "600"]
    os.makedirs(PANELDIR, exist_ok=True)
    d["args"] = args
    d["host"] = "0.0.0.0"
    d["port"] = int(svc["port"])
    d["log"] = os.path.join(PANELDIR, key + ".engine.log")
    path = os.path.join(PANELDIR, key + ".json")
    with open(path, "w") as f:
        json.dump(d, f, indent=1)
    sh(["chown", "-R", USER + ":" + USER, PANELDIR], 20)
    cmd = ["systemd-run", "--user", "-M", USER + "@.host", "--unit", "ayn-" + key, "--collect",
           "--property=WorkingDirectory=" + d.get("cwd", HOME),
           STRATA, "serve", "--profile", path, "--host", "0.0.0.0", "--port", str(svc["port"])]
    rc, out, err = sh(cmd, 120)
    return {"ok": rc == 0, "log": [(out or err or "started")[:400]]}


def llama_start(key, svc, ctx=None):
    model = svc.get("model")
    if not model or not os.path.exists(model):
        return {"ok": False, "log": ["model missing: %s" % model]}
    inner = ["/usr/bin/llama-server", "-m", model, "--host", "0.0.0.0",
             "--port", str(svc["port"]), "-c", str(ctx or svc.get("ctx") or 8192),
             "-ngl", str(svc.get("ngl", 99)), "--alias", key]
    if svc.get("device"):
        inner += ["--device", svc["device"]]
    # llama.cpp needs the oneAPI runtime env (setvars) to enumerate the SYCL devices
    cmd = ["systemd-run", "--user", "-M", USER + "@.host", "--unit", "ayn-" + key, "--collect",
           "/bin/bash", "-lc",
           "source /opt/intel/oneapi/setvars.sh >/dev/null 2>&1; exec " + " ".join(inner)]
    rc, out, err = sh(cmd, 120)
    return {"ok": rc == 0, "log": [(out or err or "started")[:400]]}


def start_service(key, svc, peer=False, ctx=None):
    """Persistent units start via systemctl; anything else runs as a transient unit."""
    if svc.get("persistent") or svc.get("unit"):
        rc, out, err = userctl("start", unit_of(svc, key))
        return {"ok": rc == 0, "log": [(out or err or "started")[:400]]}
    if svc.get("engine") == "strata":
        return strata_start(key, svc, peer, ctx)
    return llama_start(key, svc, ctx)


def act(key, action, peer=False, ctx=None):
    conf = load_conf()
    if key == "__unload":
        key = next((k for k, s in conf.get("services", {}).items() if s.get("engine") == "strata"), key)
    svc = conf.get("services", {}).get(key)
    if not svc:
        return {"ok": False, "log": ["unknown server " + key]}, 404
    svc = dict(svc)
    shared = int(conf.get("shared_port") or 8080)
    if svc.get("engine") == "strata":
        svc["port"] = shared
    if not LOCK.acquire(blocking=False):
        return {"ok": False, "log": ["another change is already running"]}, 409
    try:
        log = []
        if action == "stop":
            rc, out, err = userctl("stop", unit_of(svc, key))
            ok = wait_down(svc, key, 90)
            log.append("stop %s: rc=%s %s" % (key, rc, (out or err)[:200]))
            for k2, s2 in conf.get("services", {}).items():
                p2 = shared if s2.get("engine") == "strata" else int(s2.get("port") or 0)
                if k2 != key and p2 == int(svc["port"]) and is_active(s2, k2) == "active":
                    userctl("stop", unit_of(s2, k2))
                    wait_down(s2, k2, 90)
                    log.append("unloaded %s: freed :%d" % (k2, int(svc["port"])))
            log.append("stopped" if ok else "still " + is_active(svc, key))
            return {"ok": ok, "log": log}, 200
        if action == "unload":
            for k2, s2 in conf.get("services", {}).items():
                p2 = shared if s2.get("engine") == "strata" else int(s2.get("port") or 0)
                if p2 == int(svc["port"]) and is_active(s2, k2) == "active":
                    userctl("stop", unit_of(s2, k2))
                    wait_down(s2, k2, 90)
                    log.append("unloaded %s" % k2)
            return {"ok": True, "log": log or ["nothing running on :%d" % int(svc["port"])]}, 200
        if action == "boot":
            on = peer
            rc, out, err = userctl("enable" if on else "disable", unit_of(svc, key))
            return {"ok": rc == 0, "log": ["%s at boot %s: %s" % (key, "on" if on else "off", (out or err)[:200])]}, 200
        if is_active(svc, key) == "active":
            return {"ok": True, "log": [key + " is already running"]}, 200
        port = int(svc.get("port") or 0)
        for k2, s2 in conf.get("services", {}).items():
            if k2 != key and int(s2.get("port") or 0) == port and is_active(s2, k2) == "active":
                rc2, _o, _e = userctl("stop", unit_of(s2, k2))
                wait_down(s2, k2, 90)
                log.append("stop %s: freed :%d" % (k2, port))
        r = start_service(key, svc, peer, ctx)
        log += r["log"]
        ok = r["ok"] and wait_up(svc, key, int(svc["port"]), 900)
        if ok:
            log.append("ready on :%s" % svc["port"])
        else:
            log.append("started but not answering yet (large models take minutes)")
            log.append(why_dead(key))
        return {"ok": ok, "log": log}, 200
    finally:
        LOCK.release()


def apply_set(setkey):
    conf = load_conf()
    ps = conf.get("profile_sets", {}).get(setkey)
    if not ps:
        return {"ok": False, "log": ["unknown set"]}, 404
    if not LOCK.acquire(blocking=False):
        return {"ok": False, "log": ["another change is already running"]}, 409
    try:
        log = []
        svcs = conf.get("services", {})
        for k in ps.get("off", []):
            if k in svcs and is_active(svcs[k], k) == "active":
                rc, out, err = userctl("stop", unit_of(svcs[k], k))
                wait_down(svcs[k], k, 30)
                log.append("stop %s: rc=%s" % (k, rc))
        on = ps.get("on", [])
        targets = [int(svcs[k].get("port") or 0) for k in on if k in svcs]
        for k2, s2 in svcs.items():
            if k2 not in on and int(s2.get("port") or 0) in targets and is_active(s2, k2) == "active":
                rc2, _o, _e = userctl("stop", unit_of(s2, k2))
                wait_down(s2, k2, 90)
                log.append("stop %s: freed :%d" % (k2, int(s2.get("port") or 0)))
        for k in ps.get("on", []):
            if k in svcs and is_active(svcs[k], k) != "active":
                r = start_service(k, svcs[k])
                log += r["log"]
                port = int(svcs[k].get("port") or 0)
                ok = r["ok"] and wait_up(svcs[k], k, port, 900)
                log.append(("ready on :%d" % port) if ok else "%s not answering yet" % k)
                if not ok:
                    log.append(why_dead(k))
        return {"ok": True, "log": log}, 200
    finally:
        LOCK.release()


def create(body):
    model = body.get("model")
    if not model or not os.path.exists(model):
        return {"ok": False, "log": ["pick a model"]}, 400
    key = re.sub(r"[^a-z0-9]+", "-", (body.get("label") or os.path.basename(model)).lower()).strip("-")[:28]
    port = int(body.get("port") or 8090)
    conf = load_conf()
    base = next((m for m in models() if m["path"] == model), None)
    svc = {"label": body.get("label") or os.path.basename(model),
           "engine": base["engine"] if base else "llama",
           "port": port, "ctx": int(body.get("ctx") or 8192),
           "desc": body.get("desc") or ""}
    if svc["engine"] == "strata":
        svc["template"] = base["template"]
        svc["port"] = port = int(conf.get("shared_port") or 8080)
    else:
        svc["model"] = model
    extra = {}
    if os.path.exists(EXTRA):
        try:
            extra = json.load(open(EXTRA)).get("services", {})
        except Exception:
            extra = {}
    extra[key] = svc
    save_extra(extra)
    return {"ok": True, "key": key, "log": ["added %s on :%d (%s)" % (key, port, svc["engine"])]}, 200


HTML = r"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Ayn control</title>
<style>
:root{--bg:#0d1117;--card:#161b22;--line:#26303d;--fg:#e6edf3;--dim:#8b98a5;--ok:#3fb950;--bad:#f85149;--warn:#d29922;--acc:#4493f8}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;padding:16px}
h1{font-size:19px;margin:0 0 2px;font-weight:600}
h2{font-size:14px;text-transform:uppercase;letter-spacing:.08em;color:var(--dim);margin:26px 0 10px}
.sub{color:var(--dim);font-size:13px;margin-bottom:16px}
.wrap{max-width:1120px;margin:0 auto}
.grid{display:grid;gap:10px;grid-template-columns:repeat(auto-fit,minmax(150px,1fr))}
.card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:12px 14px}
.card .k{font-size:11px;text-transform:uppercase;letter-spacing:.07em;color:var(--dim)}
.card .v{font-size:22px;font-weight:600;margin-top:3px;font-variant-numeric:tabular-nums}
.card .s{font-size:12px;color:var(--dim);margin-top:2px}
.bar{height:5px;background:#21262d;border-radius:3px;margin-top:8px;overflow:hidden}
.bar i{display:block;height:100%;background:var(--acc);border-radius:3px;transition:width .4s}
.bar.warn i{background:var(--warn)}.bar.bad i{background:var(--bad)}
.profiles{display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(240px,1fr))}
.p{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:16px;position:relative}
.p.active{border-color:var(--ok);box-shadow:0 0 0 1px var(--ok) inset}
.p .t{font-size:16px;font-weight:600}
.p .d{font-size:12.5px;color:var(--dim);margin-top:5px;min-height:34px}
.p .tag{position:absolute;top:12px;right:12px;font-size:10.5px;color:var(--ok);border:1px solid var(--ok);border-radius:20px;padding:1px 8px;letter-spacing:.06em}
.p button{margin-top:12px;width:100%;background:#1f6feb;color:#fff;border:0;border-radius:8px;padding:9px;font-size:14px;font-weight:600;cursor:pointer}
.p button:hover{background:#388bfd}.p.active button{background:#238636}
.p button:disabled{opacity:.55;cursor:progress}
table{width:100%;border-collapse:collapse;background:var(--card);border:1px solid var(--line);border-radius:10px;overflow:hidden}
th,td{text-align:left;padding:9px 12px;font-size:13.5px;border-bottom:1px solid var(--line);vertical-align:middle}
th{color:var(--dim);font-weight:500;font-size:11.5px;text-transform:uppercase;letter-spacing:.07em}
tr:last-child td{border-bottom:0}
.pill{font-size:11.5px;padding:2px 9px;border-radius:20px;border:1px solid}
.on{color:var(--ok);border-color:#1b4721;background:#0f2417}
.off{color:var(--dim);border-color:var(--line);background:#12171e}
.btn{background:#21262d;border:1px solid var(--line);color:var(--fg);border-radius:7px;padding:5px 11px;font-size:12.5px;cursor:pointer}
.btn:hover{border-color:var(--acc)}.btn:disabled{opacity:.5;cursor:progress}
.mono{font-variant-numeric:tabular-nums}
.links{display:flex;flex-wrap:wrap;gap:10px}
.links a{background:var(--card);border:1px solid var(--line);border-radius:9px;padding:11px 15px;color:var(--fg);text-decoration:none;flex:1 1 200px;transition:.15s}
.links a:hover{border-color:var(--acc)}.links a b{display:block;font-size:14px}.links a span{font-size:12px;color:var(--dim)}
#log{background:#0b0f14;border:1px solid var(--line);border-radius:10px;padding:12px;font:12.5px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;color:#9fb0c0;max-height:220px;overflow:auto;white-space:pre-wrap;display:none;margin-top:14px}
.warnbox{background:#2b2103;border:1px solid #5c4400;color:#e3b341;border-radius:9px;padding:10px 14px;font-size:13px;margin-bottom:14px}
.gpu{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:12px 14px}
.gpu .n{font-weight:600;font-size:14px}
.gpu .m{font-size:12px;color:var(--dim);margin-top:2px}
.gpu .p{font-size:12px;color:#9fb0c0;margin-top:6px}
form{display:grid;gap:10px;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px}
label{font-size:11.5px;text-transform:uppercase;letter-spacing:.06em;color:var(--dim);display:block;margin-bottom:4px}
input,select{width:100%;background:#0b0f14;border:1px solid var(--line);color:var(--fg);border-radius:7px;padding:7px 9px;font-size:13.5px}
form button{grid-column:1/-1;background:#238636;border:0;color:#fff;border-radius:8px;padding:9px;font-weight:600;cursor:pointer}
</style></head><body><div class="wrap">
<h1>Ayn control</h1>
<div class="sub" id="hostline">loading…</div>
<div id="warn"></div>
<h2>Machine</h2>
<div class="grid" id="stats"></div>
<h2>Cards</h2>
<div class="grid" id="gpus"></div>
<h2>Workload sets</h2>
<div class="profiles" id="sets"></div>
<h2>Servers <button class="btn" data-svc="__unload" data-act="unload" style="font-size:12px;padding:3px 10px">Unload :8080</button></h2>
<table><thead><tr><th>Server</th><th>Engine</th><th>Port</th><th>Context</th><th>Speed</th><th>State</th><th></th></tr></thead><tbody id="svcs"></tbody></table>
<h2>Model library</h2>
<table><thead><tr><th>Model</th><th>Size</th><th>Quant</th><th>Serve with</th></tr></thead><tbody id="models"></tbody></table>
<h2>Add a server</h2>
<form id="addf">
  <div><label>Label</label><input name="label" placeholder="gyro-s-2nd"></div>
  <div><label>Model</label><select name="model" id="modsel"></select></div>
  <div><label>Context</label><input name="ctx" type="number" value="32768"></div>
  <div><label>Port</label><input name="port" type="number" value="8090"></div>
  <button type="submit">Create + start</button>
</form>
<h2>Elsewhere</h2>
<div class="links" id="links"></div>
<div id="log"></div>
<script>
let busy=false,ctx=null;
function bar(p){const c=p>=90?'bad':p>=75?'warn':'';return `<div class="bar ${c}"><i style="width:${Math.min(p,100)}%"></i></div>`}
function card(k,v,s,p){return `<div class="card"><div class="k">${k}</div><div class="v">${v}</div>${s?`<div class="s">${s}</div>`:''}${p!=null?bar(p):''}</div>`}
async function api(path,body){
  const r=await fetch(path,{method:body?'POST':'GET',headers:body?{'Content-Type':'application/json'}:{},body:body?JSON.stringify(body):null});
  let j={};try{j=await r.json()}catch(e){}
  return j;
}
function showLog(lines){const el=document.getElementById('log');if(!lines||!lines.length){el.style.display='none';return}
  el.style.display='block';el.textContent=lines.join('\n');el.scrollTop=0}
function esc(s){return (s||'').replace(/[<>&]/g,c=>({'<':'&lt;','>':'&gt;','&':'&amp;'}[c]))}
async function refresh(){
  const s=await api('/api/state');if(!s.stats){return}
  ctx=s;
  const st=s.stats,m=st.mem;
  document.getElementById('hostline').textContent=`${s.host} · up ${st.uptime} · load ${st.la.join(' / ')} · ${s.discrete_cards} discrete card(s)`;
  document.getElementById('stats').innerHTML=
    card('CPU',st.cpu_pct+'%',`load ${st.la[0]}`,st.cpu_pct)+
    card('RAM',m.used_gb+' / '+m.total_gb+' GB',`${m.avail_gb} GB available`,m.pct)+
    st.disks.map(d=>card('Disk '+d.label,d.free_gb+' GB free',`${d.used_pct}% used of ${d.total_gb} GB`,d.used_pct)).join('');
  const gpus=s.gpus||[];
  document.getElementById('gpus').innerHTML=gpus.map(g=>`
    <div class="gpu"><div class="n">${esc(g.name)}</div>
    <div class="m">${g.pci} · ${g.driver} · ${g.total_gb?g.total_gb+' GB VRAM':'VRAM size unknown'}</div>
    <div class="m">${g.used_gb} GB in use${g.free_gb!=null?' · '+g.free_gb+' GB free':''}${g.pct!=null?' ('+g.pct+'%)':''}</div>
    ${g.pct!=null?bar(g.pct):''}
    <div class="p">${(g.procs||[]).map(p=>esc(p.name)+' '+p.gb+' GB').join(' · ')||'no DRM clients'}</div></div>`).join('')||card('Cards','none','no DRM devices');
  document.getElementById('warn').innerHTML = gpus.some(g=>g.pct>85)
    ? `<div class="warnbox">A card is ${Math.max(...gpus.map(g=>g.pct||0))}% full — Strata needs ~1 GB headroom to start. Close the game or switch server.</div>` : '';
  document.getElementById('sets').innerHTML=Object.entries(s.profile_sets).map(([k,p])=>`
    <div class="p ${s.active_set===k?'active':''}">${s.active_set===k?'<div class="tag">ACTIVE</div>':''}
    <div class="t">${esc(p.label)}</div><div class="d">${esc(p.desc||'')}</div>
    <button data-set="${k}" ${busy?'disabled':''}>${s.active_set===k?'Re-apply':'Switch to this'}</button></div>`).join('');
  document.getElementById('svcs').innerHTML=Object.entries(s.services).map(([k,x])=>{
    const sp=x.stats||{};const speed=sp.decode_tps?`${sp.decode_tps} tok/s${sp.cache_hit!=null?' · '+sp.cache_hit+'% hit':''}`:'–';
    return `<tr><td><b>${esc(x.label)}</b><div style="font-size:12px;color:var(--dim)">${esc(x.desc||'')}</div></td>
    <td>${x.engine}</td><td class="mono">:${x.port}</td>
    <td class="mono">${x.live?x.live.ctx:(x.ctx||'–')}</td>
    <td class="mono">${speed}</td>
    <td><span class="pill ${x.on?'on':'off'}">${x.state}</span></td>
    <td style="text-align:right;white-space:nowrap"><button class="btn" data-svc="${k}" data-act="${x.on?'stop':'start'}" ${busy?'disabled':''}>${x.on?'Stop':'Start'}</button>${(!x.on && x.engine==='strata' && s.discrete_cards>=2)?` <button class="btn" data-svc="${k}" data-act="start" data-peer="1" ${busy?'disabled':''}>+ 2nd card</button>`:''}</td></tr>`}).join('');
  document.getElementById('models').innerHTML=(s.models||[]).map(m=>`
    <tr><td>${esc(m.name)}</td><td class="mono">${m.size_gb} GB</td><td>${m.quant}</td><td>${m.engine}${m.strata?' <span style="color:var(--dim)">(pack)</span>':''}</td></tr>`).join('');
  const sel=document.getElementById('modsel');
  const cur=sel.value;
  sel.innerHTML=(s.models||[]).map(m=>`<option value="${m.path}">${esc(m.name)} · ${m.size_gb} GB · ${m.engine}</option>`).join('');
  if(cur)sel.value=cur;
  document.getElementById('links').innerHTML=(s.links||[]).map(l=>{
    const url=l.url.replace('{host}',location.hostname);
    return `<a href="${url}" target="_blank" rel="noopener"><b>${esc(l.label)} ↗</b><span>${esc(l.hint||'')}</span></a>`}).join('');
}
document.addEventListener('click',async e=>{
  const b=e.target.closest('button');if(!b||busy)return;
  busy=true;document.querySelectorAll('button').forEach(x=>x.disabled=true);
  try{
    if(b.dataset.set){showLog(['switching to '+b.dataset.set+' …']);const r=await api('/api/set',{set:b.dataset.set});showLog(r.log)}
    else if(b.dataset.svc){const peer=b.dataset.peer==='1';showLog([b.dataset.act+' '+b.dataset.svc+(peer?' (2nd card as expert tier)':'')+' …']);const r=await api('/api/server',{key:b.dataset.svc,action:b.dataset.act,peer:peer});showLog(r.log)}
  }finally{busy=false;await refresh()}
});
document.getElementById('addf').addEventListener('submit',async e=>{
  e.preventDefault();
  const f=new FormData(e.target);
  busy=true;showLog(['creating server …']);
  try{const r=await api('/api/create',Object.fromEntries(f.entries()));showLog(r.log)}finally{busy=false;await refresh()}
});
refresh();setInterval(()=>{if(!busy)refresh()},4000);
</script></div></body></html>"""


class H(BaseHTTPRequestHandler):
    server_version = "ayn-control"

    def log_message(self, *a):
        pass

    def _auth(self):
        try:
            gate = load_conf().get("auth", {}).get("enabled", True)
        except Exception:
            gate = True
        if not gate:
            return True
        h = self.headers.get("Authorization", "")
        if h.startswith("Basic "):
            try:
                if base64.b64decode(h[6:]).decode() == creds():
                    return True
            except Exception:
                pass
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="Ayn control"')
        self.send_header("Content-Length", "0")
        self.end_headers()
        return False

    def _json(self, obj, code=200):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if not self._auth():
            return
        if self.path in ("/", "/index.html"):
            b = HTML.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
        elif self.path.startswith("/api/state"):
            self._json(state())
        elif self.path.startswith("/api/models"):
            self._json({"models": models()})
        else:
            self.send_error(404)

    def do_POST(self):
        if not self._auth():
            return
        try:
            n = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return self._json({"ok": False, "log": ["bad request"]}, 400)
        if self.path == "/api/server":
            res, code = act(body.get("key", ""), body.get("action", "start"),
                            bool(body.get("peer")), body.get("ctx"))
        elif self.path == "/api/set":
            res, code = apply_set(body.get("set", ""))
        elif self.path == "/api/create":
            res, code = create(body)
        else:
            return self.send_error(404)
        self._json(res, code)


def main():
    os.makedirs(PANELDIR, exist_ok=True)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(os.path.join(TLS, "server.crt"), os.path.join(TLS, "server.key"))
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), H)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    print("ayn-control on https://0.0.0.0:%d" % PORT, flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
