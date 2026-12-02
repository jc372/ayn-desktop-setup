# Strata models on ayn

Machine: Core Ultra 5 250K Plus (18c), 62 GB RAM, Arc B580 12 GB + Arrow Lake iGPU, CachyOS.
Engine: Strata 0.2.23 / control 0.1.70, SYCL backend.

## Installed

| model | quant | size | ctx used | decode | notes |
|---|---|---|---|---|---|
| Coder IQ1_M (`coder-iq1_m`) | 3.5-bit, 256 of 512 experts | 58.4 GB | 131072 | 43-53 tok/s | default on :8080, `strata-coder.service`, 22.4 GiB resident, 0 file reads |
| Gyro-S TQ1_0 | TQK6/TQK7 | 58.5 GB | 131072 | 41-46 tok/s | resident, panel: `gyros` |
| Gyro-M TQ2_0 | 2.1-bit experts, 4.2 bpw total | 92.0 GB | 131072 | 22-35 tok/s | streams from SSD, panel: `gyrom` (:8081) |
| IQ3_S (`qwen`) | 3.5-bit, all 512 experts | 83.6 GB | 65536 | 38-49 tok/s | panel: `iq3s` (:8083), 45 GiB resident, leaves ~10 GB RAM |

Everything above needs `--mmap-experts --resident-cpu-experts`; the same profiles on `--stream-experts` run
25-40% slower. The pack is what the engine serves natively; expert weights stay in the GGUF.

## Adding a quant the launcher will not set up (Intel Arc)

`strata launch --model IQ3_S --backend intel` refuses on an Arc card ("this installer cannot prepare it for this
graphics card"). Do it in two steps instead:

```bash
rev=ed59f92082b1e93c0e96d60a8b11aab089b52f09      # pinned in control/setup.py HF_REVISIONS
repo=ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF
d=/mnt/data/strata/models/IQ3_S; mkdir -p "$d"
for f in Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00001-of-00002.gguf \
         Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00002-of-00002.gguf; do
  curl -L --fail --retry 8 -C - -o "$d/$f" "https://huggingface.co/$repo/resolve/$rev/IQ3_S/$f?download=true"
done
strata install --prepare-pack /mnt/data/strata/packs/iq3_s --gguf-dir "$d" --family qwen --model IQ3_S
```

83.6 GB of download at ~98 MB/s (about 15 minutes here); the pack build takes seconds and writes 1.5 GB.
Then copy `files/ayn-control/profiles/iq3s-64k.json` into `~/.local/state/strata/launch/` — it needs
`engine_ready_s` set above 0 or serve exits with `config "engine_ready_s" must be a number of seconds above 0`.

## Measured (2026-12-01, single B580, idle card)

| | Coder IQ1_M 131k | IQ3_S 64k | Gyro-M 131k |
|---|---|---|---|
| short decode | 43.4 tok/s | 38.5 | ~22-26 |
| 3.4k prefill | 867 tok/s | 401 | 660 |
| 3.4k decode | 48.9 | 40.8 | 30.0 |
| 25k prefill | 1323 tok/s | 901 | 823 |
| 25k decode | 53.0 | 48.7 | 35.5 |
| RAM in use | 28 GB | 51 GB | 33 GB |

Quality smoke (tool call + two generated functions executed against unit tests, temperature 0):
all three models pass 3/3; Coder used fewer reasoning tokens (1395 vs 1658) and answered the longer task in 29.6 s
vs 35.0 s. So IQ3_S buys breadth of knowledge, not better coding per second — and it costs 23 GB more RAM.

## Default model

Gyro-S (TQ1_0, 58.5 GB, 131k resident) is the boot default: `strata-gyros.service`, enabled in the user
manager, serving :8080. The Coder IQ1_M unit (`strata-coder.service`) stays installed but disabled — one
click on the panel's `coder` card takes the port back. Both cannot hold :8080 or fit in RAM at the same time.
