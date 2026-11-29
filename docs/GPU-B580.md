# GPU: Arrow Lake iGPU + Arc B580 (installed 2026-11-29)

Replaces the GTX 1070 (Pascal) that was in the box until 2026-11-29. The Pascal card
did nothing but compute: NVENC was unusable (API 13.0 vs ffmpeg's 13.1) and the display
always hung off the iGPU. The B580 changes that on both counts — it has an AV1/HEVC/H.264
media engine that works, 12 GB of VRAM, and a 16 GB resizable BAR (verified: `lspci -vv`
shows `BAR 2: current size: 16GB`).

## Inventory

| PCI | Device | Driver | Nodes | Role |
|---|---|---|---|---|
| 03:00.0 | Arc B580 (BMG G21) | `xe` | card0 / renderD129 | compute, games, encode when the panel is on it |
| 00:02.0 | Arrow Lake iGPU | `i915` | card2 / renderD128 | display output (DP-3), Sunshine capture+encode today |

`card1` is the vkms faux device from the retired virtual-monitor experiment; its
`/etc/modules-load.d/vkms.conf` and the `vkms-output.service` user unit are gone, so it
disappears on the next boot.

## What the B580 reconfigure changed

- Removed the whole dead NVIDIA stack: `nvidia-580xx-{dkms,utils,settings}`,
  `lib32-nvidia-580xx-utils`, `opencl-nvidia-580xx`, `lib32-opencl-nvidia-580xx`,
  `libva-nvidia-driver`, `nvidia-prime`, `python-nvidia-ml-py`. That also drops the
  nvidia Vulkan ICD and EGL vendor files, so `vulkaninfo`/`glxinfo` enumerate Intel only.
- Added `intel-compute-runtime`, `level-zero-loader`, `level-zero-headers`,
  `intel-gpu-tools`. `clinfo -l` now reports the B580 (`Intel(R) Arc(TM) B580 Graphics`)
  and the iGPU as two OpenCL platforms.
- `llama.cpp` + `ggml-vulkan` from the repos; see the benchmark table below.
- Offload: `DRI_PRIME=pci-0000_03_00_0` (or `DRI_PRIME=1`) puts an app's GL/Vulkan work
  on the B580 while the iGPU still scans out. Verified through Xwayland:
  `glxinfo -B` → `Mesa Intel(R) Arc(tm) B580 Graphics (BMG G21)`.
- Sunshine: `adapter_name = /dev/dri/renderD128` (the iGPU) — the kwin capture hands over
  dmabufs from the GPU that owns the output, so capture and encode stay on one GPU.
  `output_name = DP-3`.

## The panel is the bottleneck, not the GPU

The MSI MPG 491C OLED (5120x1440 QD-OLED) is on the **iGPU's** DP-3 and only advertises
26 modes topped by `1920x1080@60` (`Vrr: incapable`), i.e. the desktop runs 1080p60 today.
The B580's three DP ports are all disconnected. Moving the cable to the B580 is the single
biggest win available: native 5120x1440, the compositor and the capture on the B580, and a
GPU-local encode path.

After moving it, change two lines:

```
# ~/.config/sunshine/sunshine.conf
adapter_name = /dev/dri/renderD129   # B580; connector names become DP-1..DP-4
output_name  = DP-1                 # whichever connector the panel lands on
```

and the prep hook default in `sunshine-vmon-start` (`STREAM_CONNECTOR=DP-3`).

## llama.cpp numbers (2026-11-29)

`llama-bench`, `-p 512 -n 128 -r 3`, same GGUF files on both machines. ayn = repo
`llama-cpp` + `ggml-vulkan`; Legion = `/opt/llamacpp` CUDA build.

| Model | Host / backend | pp512 t/s | tg128 t/s |
|---|---|---:|---:|
| Qwen3-8B Q4_K_M | ayn, B580 (Vulkan) | 2538 | 67.8 |
| Qwen3-8B Q4_K_M | ayn, CPU 18t | 97.5 | 13.2 |
| Qwen3-8B Q4_K_M | Legion, RTX 3070 Ti (CUDA) | 2984 | 78.3 |
| Qwen3-8B Q4_K_M | Legion, CPU 8t | 66 | 9.5 |
| Qwen3.6-35B-A3B Q4_K_XL | ayn, B580 + experts on CPU (`-ncmoe 20`) | 281 | 39.8 |
| Qwen3.6-35B-A3B Q4_K_XL | ayn, B580 + experts on CPU (`-ncmoe 99`) | 151 | 22.0 |
| Qwen3.6-35B-A3B Q4_K_XL | ayn, CPU 18t | 134 | 16.9 |
| Qwen3.6-35B-A3B Q4_K_XL | Legion, RTX 3070 Ti + experts on CPU (`-ncmoe 99`) | 390 | 39.6 |

Reading: the B580 lands at ~85% of the laptop 3070 Ti's prefill and ~87% of its decode on a
dense 8B, on ~20 W more headroom and 4 GB more VRAM. On the 35B MoE the two are level on
decode (~40 t/s) once the B580 keeps 20-ish expert layers resident (`-ncmoe 20` is the
sweet spot; `-ncmoe 12` OOMs on 12 GB). CPU-only on the Ultra 5 250K+ is ~1.4x the Legion's
6800H on prefill and ~1.4x on decode for the 8B — but both are an order of magnitude off
the GPUs.

Legion CPU caveat: `-t 16` (8C/16T) collapses to 0.7 t/s from contention; 8-12 threads is
the usable range there. Any Legion CPU number measured while another llama-bench is
running is garbage (seen: 1.0 t/s at t=8 with one stray process).

## Strata

Strata's engine feed ships `cpu`, `cuda`, `hip` and `sycl` builds (`strata components
backends`); the Legion install only has the `cuda-cuda13` engine (0.1.59, pinned — 0.1.66
fails warm-up). So Strata runs on the B580 only after installing the SYCL engine plus the
58 GB Gyro-S pack on ayn; nothing is installed there yet.
