# GPU: Arrow Lake iGPU + Arc B580 (installed 2026-11-29)

Replaces the GTX 1070 (Pascal). The Pascal card did nothing but compute: NVENC was
unusable (API 13.0 vs ffmpeg's 13.1) and the display always hung off the iGPU. The B580
has a working AV1/HEVC/H.264 media engine, 12 GB VRAM and a 16 GB resizable BAR
(`lspci -vv` → `BAR 2: current size: 16GB`).

## Inventory

| PCI | Device | Driver | Nodes | Role |
|---|---|---|---|---|
| 03:00.0 | Arc B580 (BMG G21) | `xe` | card0 / renderD129 | compute, games, encode |
| 00:02.0 | Arrow Lake iGPU | `i915` | card2 / renderD128 | display output (DP-3), Sunshine capture+encode today |

`card1` was the vkms faux device from the retired virtual-monitor experiment; its
`/etc/modules-load.d/vkms.conf`, the `vkms-output.service` user unit and Sunshine's
`after-vkms.conf` drop-in are gone, so it disappears on the next boot.

## What the B580 reconfigure changed

- Removed the whole dead NVIDIA stack: `nvidia-580xx-{dkms,utils,settings}`,
  `lib32-nvidia-580xx-utils`, `opencl-nvidia-580xx`, `lib32-opencl-nvidia-580xx`,
  `libva-nvidia-driver`, `nvidia-prime`, `python-nvidia-ml-py`. The nvidia Vulkan ICD and
  EGL vendor files went with them. `linux-firmware-nvidia` stays: it is a hard dependency
  of the `linux-firmware` group package and carries no driver code.
- Added `intel-compute-runtime`, `level-zero-loader/-headers`, `intel-gpu-tools`.
  `clinfo -l` lists the B580 and the iGPU as two OpenCL platforms.
- Offload: `DRI_PRIME=pci-0000_03_00_0` (or `DRI_PRIME=1`). Verified through Xwayland:
  `glxinfo -B` → `Mesa Intel(R) Arc(tm) B580 Graphics (BMG G21)`.
- Sunshine: `adapter_name = /dev/dri/renderD128` (the iGPU) — the kwin capture hands over
  dmabufs from the GPU that owns the output, so capture and encode stay on one GPU.
  `output_name = DP-3`.

## Tuning applied

- `power-profiles-daemon` masked (desktop, no battery; it could not switch profile anyway
  — EPP writes fail with EBUSY on this board) and `cpu-performance.service` pins every CPU
  to the `performance` governor. That alone is worth +20% prefill and +15% decode on
  CPU-only llama.cpp (97.5/13.2 → 119.8/15.0 t/s on the 8B).
- `intel-oneapi-toolkit` + `intel-oneapi-mkl` runtime, `/etc/ld.so.conf.d/oneapi-sycl.conf`
  for the libs, and `/etc/profile.d/oneapi.sh` (sources `setvars.sh`). The env is
  **required**: without it ggml-sycl reports "No device of requested type available" even
  though every library resolves.
- llama.cpp, two ways:
  - repo `llama-cpp` + `ggml-sycl` (GNU build, BLAS+SYCL) — the default and the fastest.
  - `/opt/llamacpp-ayn` — source build (bb5aacd, Release, asserts off) with Vulkan + SYCL +
    MKL BLAS. Arch's ggml backend packages conflict with each other, so Vulkan cannot be
    installed alongside SYCL from the repos; this build is the Vulkan option.
- GPU clocks are left at xe defaults (min 1200 / max 2850 MHz). No kernel parameters were
  needed: `xe` probes the B580 out of the box, ReBAR is enabled in firmware.

## The panel is the bottleneck, not the GPU

The MSI MPG 491C OLED (5120x1440 QD-OLED) is on the **iGPU's** DP-3 and only advertises
26 modes topped by `1920x1080@60` (`Vrr: incapable`), so the desktop runs 1080p60 today.
All three B580 DP ports are disconnected. Moving the cable to the B580 is the biggest win
available: native 5120x1440, compositor + capture on the B580, GPU-local encode path.

After moving it:

```
# ~/.config/sunshine/sunshine.conf
adapter_name = /dev/dri/renderD129   # B580; connector names become DP-1..DP-4
output_name  = DP-1                 # whichever connector the panel lands on
```

and the `STREAM_CONNECTOR` default in `sunshine-vmon-start`.

## llama.cpp numbers (2026-11-29)

`llama-bench -p 512 -n 128`, medians. ayn: repo `llama-cpp`+`ggml-sycl` (SYCL) and
`/opt/llamacpp-ayn` (Vulkan); Legion: `/opt/llamacpp` CUDA on the RTX 3070 Ti Laptop.

| Model | Host / backend | pp512 t/s | tg128 t/s |
|---|---|---:|---:|
| Qwen3-8B Q4_K_M | ayn, B580 SYCL (`-dev SYCL0 -fa on`) | 2754 | 73.2 |
| Qwen3-8B Q4_K_M | ayn, B580 Vulkan (`-dev Vulkan1`) | 2534 | 66.6 |
| Qwen3-8B Q4_K_M | ayn, CPU 18t (performance governor) | 120 | 15.0 |
| Qwen3-8B Q4_K_M | Legion, 3070 Ti CUDA | 2984 | 78.3 |
| Qwen3-8B Q4_K_M | Legion, CPU 8t | 66 | 9.5 |
| Qwen3.6-35B-A3B Q4_K_XL | ayn, B580 SYCL (`-ncmoe 40 -fa on`) | 399 | 41.3 |
| Qwen3.6-35B-A3B Q4_K_XL | ayn, B580 Vulkan (`-ncmoe 20`) | 251 | 37.8 |
| Qwen3.6-35B-A3B Q4_K_XL | ayn, CPU 18t | 170 | 23.4 |
| Qwen3.6-35B-A3B Q4_K_XL | Legion, 3070 Ti CUDA (`-ncmoe 99`) | 390 | 39.6 |

Reading:

- SYCL is the backend to use on this card: it beats Vulkan on both prefill and decode for
  the dense 8B and on the MoE once experts spill (`-ncmoe 40` fits; `-ncmoe 20` OOMs under
  SYCL, while Vulkan manages 20). `-fa on` is required with SYCL — without it decode is
  both slower and wildly unstable (57.4 ± 30.8 t/s measured).
- The B580 lands at 92% of the laptop 3070 Ti's prefill and 94% of its decode on a dense
  8B, and matches/beats it on the 35B MoE (399/41.3 vs 390/39.6).
- The repo package build beats the source SYCL build by 3x on prefill (2754 vs 861) because
  its BLAS path uses oneMKL GEMM; keep it as the default and reach for
  `/opt/llamacpp-ayn` only when Vulkan is what you want to compare.
- Vulkan in this build has flash attention ON by default in the table (`fa=1`); forcing it
  off/on makes no measurable difference on the 8B, but it *hurts* the 35B MoE
  (185/26 with `-fa on` vs 251/38 without).

Legion CPU caveat: `-t 16` (8C/16T) collapses to 0.7 t/s from SMT contention; 8–12 threads
is the usable range, and any Legion CPU number measured while another bench runs is
garbage.

## Strata (Intel engine, SYCL)

Strata's feed carries `cpu`, `cuda`, `hip` and `sycl` engines (`strata components
backends`). Engine 0.1.69 `linux-x86_64-sycl` was fetched with `strata update --backend
sycl`; the Gyro-S pack, models and mtp came from Legion over the LAN (`/mnt/data/strata`,
168 GB) so only the 1.2 GB DFlash2 drafter was downloaded. The engine builds the model's
pack itself for the Intel card on first start (a few minutes).

`strata bench run --url http://127.0.0.1:8080 --suite standard-v1`, 21/21 requests,
12/12 sanity checks:

| Case | ayn: B580, engine 0.1.69 SYCL | Legion: 3070 Ti, engine 0.1.59 CUDA |
|---|---|---|
| short (~80 tok) | decode 40.7 tok/s, TTFT 0.97 s | decode 31.7 tok/s, TTFT 1.24 s |
| prompt-4k | prefill 847, decode 40.8, TTFT 4.87 s | prefill 183.5, decode 29.7, TTFT 22.38 s |
| prompt-16k | prefill 885, decode 38.9, TTFT 18.55 s | prefill 284.1, decode 27.7, TTFT 57.79 s |
| whole suite | 4 min 23 s | 10 min 21 s |

The B580 is ~4.6x Legion's prefill and TTFT, ~1.35x its decode. Engines differ (0.1.69 vs
the 0.1.59 Legion is pinned to because 0.1.66 fails warm-up there), so treat prefill as
"the Intel engine is fast on this card", not a clean engine-vs-engine result.

Start it with:

```
source /etc/profile.d/oneapi.sh
strata launch --model-path /mnt/data/strata/Models/gyro-Gyro-S/Qwen3.8-Flash-Next-Gyro-S-TQ1_0.gguf \
  --backend intel --data-dir /mnt/data/strata --context 32768 --vision off --port 8080 --no-tui
strata launch --stop          # frees the 58 GB it maps
```

The model maps ~58 GB, so it must be stopped before running llama.cpp on the MoE — two
llama-bench 35B runs failed silently while it was up.
