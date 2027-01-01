# Vega Encore

**Experimental HIP backend for llama.cpp on AMD RX Vega 56 (gfx900) under Windows.**

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Release](https://img.shields.io/badge/release-v1.0.0-informational.svg)](https://github.com/dokerdsev/vega-encore/releases/tag/v1.0.0)
[![Platform](https://img.shields.io/badge/platform-Windows%20x64-lightgrey.svg)](#requirements)
[![GPU](https://img.shields.io/badge/GPU-RX%20Vega%2056%20%7C%20gfx900-red.svg)](#requirements)

> This release was validated on a single GPU (Radeon RX Vega 56), a single driver
> version, and a small set of quantized models. It has not been tested on other
> hardware. Prefill is slower than the Vulkan backend; generation speed depends on
> the model. See [RELEASE.md](RELEASE.md) for details and known limitations.

---

## Overview

AMD does not support Vega-class GPUs (gfx900) in the Windows HIP SDK, so
llama.cpp's HIP backend normally reports zero devices on an RX Vega 56. Vega Encore
makes the HIP backend usable on that GPU through three small, well-understood
pieces:

1. **Driver HIP 5.7 runtime.** The Adrenalin driver installs `amdhip64.dll` in
   `C:\Windows\System32`. Unlike the portable ROCm 7.x wheels, this runtime does
   enumerate and execute kernels on gfx900.
2. **ABI shim (`amdhip64_7.dll`).** Binaries built against HIP SDK 7.x import
   symbols the 5.7 runtime does not export. The shim forwards all 554 exports to
   the driver runtime and implements the missing entry points
   (`hipGetDevicePropertiesR0600`, `hipExtGetLastError`), translating the old
   `hipDeviceProp_t` into the new layout.
3. **Compatible build flags.** `ggml-hip` is built with
   `-mcode-object-version=4` (the 5.7 runtime rejects v5/v6 for gfx900) and
   `-DGGML_CUDA_FORCE_MMQ` (dense matmuls use ggml's own MMQ kernels instead of
   rocBLAS, whose gfx900 `T,N` path is broken in this stack).

The result is a working HIP path for llama.cpp on RX Vega 56 — verified end to end
with generation output identical to the CPU build on the small Q8_0 and IQ1_S models.

## Acceptance results

Measured on Windows 11, Radeon RX Vega 56, Adrenalin 31.0.21927.6001, 2 threads,
default ubatch 512, `-r 3` (higher is better):

| Model | Test | HIP (default MMQ) | Vulkan | CPU | HIP / Vulkan |
|---|---|---:|---:|---:|---:|
| Qwen2.5-0.5B Q8_0 | pp512 | 3110.27 | 3903.69 | 132.66 | 0.80× |
| Qwen2.5-0.5B Q8_0 | tg128 | 201.82 | 233.87 | 31.28 | 0.86× |
| Qwen2.5-0.5B IQ1_S | pp512 | 3305.26 | 4083.38 | 165.60 | 0.81× |
| Qwen2.5-0.5B IQ1_S | tg128 | 220.04 | 181.77 | 9.00 | 1.21× |
| Qwen2.5-1.5B Q5_K_M | pp512 | 1069.56 | 1390.17 | — | 0.77× |
| Qwen2.5-1.5B Q5_K_M | tg128 | 120.05 | 116.40 | — | 1.03× |

Raw logs: `results/hip-mmq-*.txt` and `results/vulkan-*.txt`.

**Verdict.** Functional goals are met: HIP works on gfx900, generation output is
byte-identical to the CPU build (verified for the small Q8_0 and IQ1_S models), and
memory stays far below the 7.1 GB budget. With the default forced-MMQ build the
prefill target (+15–30 % over Vulkan) is **not** met (HIP is about 20 % slower);
the optional tuned rocBLAS path (below) **meets it** on 0.5B models (+25–26 %).
Decode is at parity or faster for IQ1_S and Qwen2.5-1.5B. The reason for the
default gap is architectural: gfx900 has no dp4a or matrix cores, so the MMQ path
emulates dot products. Condensed engineering story:
[docs/development-story.md](docs/development-story.md); raw logs: `results/`.


## Tuned rocBLAS path (optional)

The default build in this repository uses forced MMQ. There is also a working
**rocBLAS path** for gfx900 once rocBLAS is given a monolithic Tensile library:
the lazy Tensile format is not loaded correctly by rocBLAS 7.2.1, so only `T,T`
dispatches; a monolithic catalog fixes `T,N` (the layout llama.cpp needs for f16
matmul). Reproduction: `scripts/build-tensile-monolithic.ps1`, root cause and
measurements: [docs/rocblas-gfx900-fix.md](docs/rocblas-gfx900-fix.md).

| Model | HIP rocBLAS (tuned) | HIP MMQ (default) | Vulkan | vs Vulkan |
|---|---:|---:|---:|---:|
| Qwen2.5-0.5B Q8_0 | 4916.37 / 209.97 | 3110.27 / 201.82 | 3903.69 / 233.87 | +26 % / −10 % |
| Qwen2.5-0.5B IQ1_S | 5098.19 / 219.05 | 3305.26 / 220.04 | 4083.38 / 181.77 | +25 % / +20 % |
| Qwen2.5-1.5B Q5_K_M | 1558.86 / 120.52 | 1069.56 / 120.05 | 1390.17 / 116.40 | +12 % / +4 % |

Raw logs: `results/hip-tuned-*.txt`, `results/hip-mmq-*.txt`, `results/vulkan-*.txt`.

`pp512 / tg128` in tokens per second (`-ngl 99 -t 2`, default ubatch). With the tuned
rocBLAS path prefill beats Vulkan and `-fa off` with `ubatch > 8` no longer crashes.

Caveat: the non-MMQ build computes matmul in f16, so answers are not byte-identical
to the CPU build. The default forced-MMQ build remains the reference configuration.

## Features

- Works on gfx900 with the driver-shipped HIP 5.7 runtime — no admin rights required.
- Verified quantized models: Q8_0, Q5_K_M, IQ1_S (MMQ/MMVQ kernels).
- Default ubatch (512) works with `GGML_CUDA_FORCE_MMQ`.
- FlashAttention available (`-fa on` / `-fa auto`).
- Memory footprint: about 0.57 GB of GPU buffers for a 0.5B Q8_0 model with a
  2048-token context; about 0.99 GB with a 32K context.
- Reproducible: PowerShell build scripts, a deterministic shim generator, and
  offline-bundled HIP headers.
- Honest documentation: acceptance numbers, limitations, and failure modes are
  written down and reproducible.

## Requirements

- Windows 10 or 11, x64.
- AMD Radeon RX Vega 56 (gfx900) — validated. RX Vega 64 is the same
  chip family and is expected to work, but **it was not tested**.
- AMD Adrenalin driver that ships the HIP 5.7 runtime
  (`C:\Windows\System32\amdhip64.dll`; validated with 31.0.21927.6001).
- No administrator rights are needed for the runtime path.

To build from source you additionally need:

- **MSVC + Windows SDK.** `scripts/fetch-deps.ps1` does not install a compiler.
  Either install **Visual Studio Build Tools 2022** (workload *Desktop development
  with C++*) with **Windows SDK 10.0.26100** — `scripts/env.ps1` locates them
  automatically — or use a portable MSVC layout under `N:\toolchain\msvc` with the
  SDK under `N:\toolchain\winsdk\c` (paths are defined in `scripts/env.ps1`).
- **CMake 3.24+ and Ninja** (not downloaded by the scripts).
- **Python 3.10+** for `scripts/hip_probe.py` and `shim/gen_shim.py` (not required
  for the build itself).

## Quick start (with an existing build)

These commands verify an already-built HIP installation. If you do not have one,
follow [Build from source](#build-from-source) first.

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
$env:VEGA_ROOT = 'N:\vega-hip'          # directory containing build\, rocm-7.2.1\, models\
. .\scripts\hip-env.ps1                 # PATH, ROCBLAS_TENSILE_LIBPATH, sanity checks

# 1) The GPU is visible to the HIP runtime
& "$env:VEGA_ROOT\build\hip\bin\llama-cli.exe" --list-devices
#   ROCm0: Radeon RX Vega (8176 MiB, 8048 MiB free)

# 2) A minimal HIP kernel (a + b) runs and matches the CPU
powershell -ExecutionPolicy Bypass -File .\scripts\hip-kernel-bringup.ps1
#   exit 0, RESULT: OK (0/1024 mismatches)

# 3) llama.cpp runs on the GPU and matches the CPU reference answer
powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1
#   exit 0, "OK: GPU answer matches the CPU reference"
```

Both scripts exit non-zero on failure and write their logs to `results/`.

## Build from source

1. **Get llama.cpp v1.2.0.** Clone into `$env:VEGA_ROOT\src\llama.cpp` (the path
   expected by `scripts/build-gfx900-mmq.ps1`) and check out the release commit:

   ```powershell
   git clone https://github.com/ggml-org/llama.cpp "$env:VEGA_ROOT\src\llama.cpp"
   git -C "$env:VEGA_ROOT\src\llama.cpp" checkout 7b923e6   # v1.2.0
   ```

   There is no `vega-gfx900` branch upstream: the commits `7de3b7f` and `e7dc1b7`
   (later `c66785f`) mentioned in the logs are local commits that equal upstream
   `7b923e6` plus the diagnostics patch.

2. **Apply the diagnostics patch** (use an absolute path — `git -C` resolves
   relative paths against the llama.cpp directory):

   ```powershell
   git -C "$env:VEGA_ROOT\src\llama.cpp" apply "$PWD\patches\0001-hip-gfx900-diagnostics.patch"
   # verify against a clean v1.2.0: git apply --check -> 1 file changed, 19 insertions(+)
   ```

3. **Fetch dependencies and the HIP SDK:**

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\fetch-deps.ps1
   ```

   This downloads the ROCm 7.2.1 wheels, the official llama.cpp builds, and the
   test models (Qwen2.5-1.5B Q5_K_M and Qwen2.5-0.5B Q8_0 for the smoke test).
   It does **not** install MSVC, the Windows SDK, CMake, or Ninja.
   Optionally fetch another runtime with `scripts/fetch-rocm.ps1 -Version 7.1.1`.

4. **Build the shim:**

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\shim\build-shim.ps1
   ```

   The generator (`python shim\gen_shim.py`) regenerates the shim source offline
   from the bundled HIP headers; the generated source is committed as well.

5. **Build llama.cpp with the gfx900 configuration:**

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\build-gfx900-mmq.ps1
   ```

   This configures CMake with `-mcode-object-version=4 --no-offload-compress
  (`--no-offload-compress` is kept for compatibility; the current clang++ reports it
  as unused, so it has no effect on this toolchain)
   -DGGML_CUDA_FORCE_MMQ`, builds `llama-cli`, `llama-bench`, and `llama-server`,
   and copies the shim next to them.

6. **Verify:** run `scripts/hip-kernel-bringup.ps1` and
   `scripts/hip-llamacpp-smoke.ps1` as shown in the quick start.

## Usage

```powershell
. .\scripts\hip-env.ps1

# Interactive generation
& "$env:VEGA_ROOT\build\hip\bin\llama-cli.exe" -m "$env:VEGA_ROOT\models\Qwen2.5-0.5B-Instruct-Q8_0.gguf" `
    -ngl 99 -t 2 -p "Hello, my name is" -n 32

# Benchmarks (prefill / token generation)
& "$env:VEGA_ROOT\build\hip\bin\llama-bench.exe" -m <model.gguf> -p 512 -n 128 -r 3 -ngl 99 -t 2

# OpenAI-compatible server
& "$env:VEGA_ROOT\build\hip\bin\llama-server.exe" -m <model.gguf> -ngl 99 -t 2 --port 8080
```

`llama-server` exposes an OpenAI-compatible API at `http://127.0.0.1:8080/v1`, so any
compatible client can use the GPU. Third-party applications that ship their own
llama.cpp runtime (for example LM Studio) will not pick up this fix — use their
Vulkan backend or point them at `llama-server`. See
[docs/development-story.md](docs/development-story.md) for the project background.

## Limitations

- **Prefill is slower than Vulkan in the default forced-MMQ build** (0.76–0.83×).
  The optional tuned rocBLAS path removes this gap (see above); the hardware itself
  still lacks dp4a and matrix cores.
- **rocBLAS `T,N` path is broken in the default setup.** rocBLAS 7.2.1 does not
  load the lazy Tensile catalog for gfx900, so only `T,T` dispatches while llama.cpp
  needs `T,N`. The optional tuned rocBLAS path (see above) fixes this with a
  monolithic catalog; the forced-MMQ build remains the reference configuration.
- **F16 with ubatch > 8.** `GGML_CUDA_FORCE_MMQ` only routes quantized types
  through MMQ; F16 matmul still reaches rocBLAS. With the default lazy Tensile
  catalog ubatch 512 crashes (`0xC0000409`); with the tuned monolithic catalog it
  works (`results/f16-ub512-tuned.txt`). At `-ub 8` both catalogs work
  (`results/f16-ub8-lazy.txt`). BF16 and IQ1_M were not tested (no models of these
  types were available).
- **FlashAttention:** `-fa on` / `-fa auto` work; `-fa off` with ubatch > 8 crashes
  in rocBLAS. Keep the default (`auto`) or use `-ub 8`.
- **Perplexity on HIP was not measured.** The −0.31 % and −1.34 % figures in the
  engineering notes come from the Vulkan path.
- **Quant coverage** is limited to the tested types (Q8_0, Q5_K_M, IQ1_S).
  Byte-identical comparison with the CPU build was performed for Q8_0 and IQ1_S
  only. `test-backend-ops` was not run.
- **Driver dependency:** the setup relies on the HIP 5.7 runtime shipped with the
  Adrenalin driver. A driver update may replace it.
- **Single-machine validation:** tested on one card and one driver version; not
  validated on another computer.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `--list-devices` prints `(none)`, exit 0 | Running portable ROCm 7.x wheels, which do not support gfx900 | Use the driver HIP 5.7 runtime and the shim (see above) |
| `shared object initialization failed` | Code object version v5/v6, rejected by the 5.7 runtime | Rebuild with `-mcode-object-version=4` |
| `hipGetDevicePropertiesR0600` not found / `0xC0000139` | `amdhip64_7.dll` shim missing next to the binaries | Build the shim and copy it into `build\hip\bin` |
| `TensileLibrary.dat` not found | rocBLAS path is used (ubatch > 8) without gfx900 kernels | Use `-ub 8` or rebuild with `-DGGML_CUDA_FORCE_MMQ` |
| `CUBLAS_STATUS_INTERNAL_ERROR` on prefill | rocBLAS `T,N` (`Bljk`) dispatch fails | Same as above |
| GPU not detected after a driver update | Driver replaced the HIP 5.7 runtime | Re-check `amdhip64.dll` version and the shim |

## Repository layout

```
docs/            Development story (English)
patches/         llama.cpp v1.2.0 diagnostics patch and its README
shim/            amdhip64_7.dll: generator, bundled HIP headers, build script, README
scripts/         PowerShell tooling: environment, dependency fetch, builds, benchmarks,
                 bring-up and smoke tests
tests/           Minimal HIP kernel and CPU reference answers for the smoke test
notes/           Agent reports: FORCE_MMQ, Tensile gfx900, rocBLAS end-to-end, QA and review
results/         Raw measurement logs (text)
```

## Documentation

- [RELEASE.md](RELEASE.md) — release notes and verified results.
- [docs/development-story.md](docs/development-story.md) — how the project was
  developed, without the engineering minutiae.
- [docs/rocblas-gfx900-fix.md](docs/rocblas-gfx900-fix.md) — rocBLAS gfx900 root
  cause, Tensile fix, and measurements.

## License

MIT — see [LICENSE](LICENSE). All first-party source files carry SPDX headers (bundled AMD HIP headers and the
patch file are exempt). Third-party
components are MIT as well: AMD HIP headers (bundled as generator inputs), llama.cpp
(patch target), and ROCm/rocBLAS/Tensile. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). No third-party binaries are
distributed.

## Links

- Repository: <https://github.com/dokerdsev/vega-encore>
- Release v1.0.0: <https://github.com/dokerdsev/vega-encore/releases/tag/v1.0.0>
- Issue tracker: <https://github.com/dokerdsev/vega-encore/issues>
