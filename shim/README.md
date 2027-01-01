# shim — the `amdhip64_7.dll` shim over the driver HIP 5.7 runtime

## Why

llama.cpp (`ggml-hip.dll`) and rocBLAS 7.2.1 are built against the **HIP SDK 7.x**, and their
import tables require symbols from `amdhip64_7.dll` that the driver HIP 5.7
(`C:\Windows\System32\amdhip64.dll`) does not provide. In practice two were missing:

| Symbol | Who requires it | Why it is absent in 5.7 |
|---|---|---|
| `hipGetDevicePropertiesR0600` | `ggml-hip.dll`, `rocblas.dll` | in HIP 6.0 the `hipDeviceProp_t` structure changed and the function gained a version suffix; 5.7 does not have it |
| `hipExtGetLastError` | `rocblas.dll` | removed in newer HIP, not exported in 5.7 |

The shim is named `amdhip64_7.dll` (exactly the name 7.x libraries expect) and:

* **forwards all 554 exports** of the system `amdhip64.dll` (`.def` forwarding
  `name=amdhip64.name`), i.e. it behaves like a normal 7.x runtime for everything else;
* **implements `hipGetDevicePropertiesR0600` itself**: it calls the 5.7 function
  `hipGetDeviceProperties` into the old structure and maps the fields into the new one
  (`hipDeviceProp_t_57` → `hipDeviceProp_tR0600`);
* **implements `hipExtGetLastError` itself** as a call to `hipGetLastError`.

## How the structure mapping works

`gen_shim.py` (in this directory) parses two headers — `hip_runtime_api.h` from
**ROCm 5.7** and from **ROCm 7.2.1** — and generates `amdhip64_7_shim.c`. Both headers
sit side by side in `shim/headers/` (MIT, Copyright (c) 2015-2023 Advanced Micro Devices,
Inc.; see `THIRD_PARTY_NOTICES.md`), so code generation is reproducible offline:

* structures are copied from the headers **verbatim** (with type renaming), so
  sizes/alignment are guaranteed to match the real ones;
* fields are matched **by name**: 55 fields in 5.7, 106 in 7.x; in both structures
  54 fields match (`gcnArch` is deprecated and skipped), the remaining 52 fields of 7.x
  stay zero;
* arrays (`name[256]`, `gcnArchName[256]`, `maxThreadsDim[3]`, …) and nested
  structures are copied with `memcpy`, scalars by assignment.

## Generating the source

```powershell
python .\shim\gen_shim.py
# if needed: python .\shim\gen_shim.py --header7x <path> --out amdhip64_7_shim.c
```

The script prints how many fields were matched (55 fields of 5.7 → 106 fields of 7.x, 52 new
fields stay zero) and rewrites `amdhip64_7_shim.c`. The generated file is committed, so
the generator is not required to build the shim.

## Building

```powershell
powershell -ExecutionPolicy Bypass -File .\shim\build-shim.ps1
```

**Before running:** by default `build-shim.ps1` uses the working directory
`N:\vega-hip\bringup` and the SDK `N:\vega-hip\rocm-7.2.1\...` — these are the author's
conveniences, not requirements. Pass `-WorkDir <your directory>` and `-HipSdkCore <your ROCm>`
if those paths are absent (see the script's parameters). The script generates the
import lib for the system DLL itself.

The script: (1) generates the import lib from `C:\Windows\System32\amdhip64.dll`
(`dumpbin /exports` → `lib /def`), (2) builds `shim\out\amdhip64_7.dll` with MSVC
(`/LD /TP`, because of the `.def` forwarding + `extern "C"`), (3) verifies via ctypes
that `hipGetDevicePropertiesR0600` returns `Radeon RX Vega` / `gfx900:xnack-`.

Result (2026-12-31): `shim\out\amdhip64_7.dll` 46 592 bytes, check `rc=0`,
`name=Radeon RX Vega`, `gcnArchName=gfx900:xnack-`.

## Verified effect

With the shim next to `ggml-hip.dll` (and the 7.2.1 DLLs `hipblas/rocblas/rocsolver/libhipblaslt`
in `PATH`):

```
llama-cli.exe --list-devices
  Available devices:
    ROCm0: Radeon RX Vega (8176 MiB, 8048 MiB free)
```

Before the shim, loading failed (`0xC0000135`/err=127); after it, the device is visible.
Running kernels requires rebuilding `ggml-hip.dll` with `-mcode-object-version=4`
(the 5.7 runtime does not accept code object v5): see `docs/development-story.md`.

## Diagnostics that led to the shim (for the record)

`dumpbin /dependents` + `LoadLibrary` of the DLL chain showed: all files were in place,
but `hipblas.dll`, `rocblas.dll`, `rocsolver.dll` failed with `err=127`
(`ERROR_PROC_NOT_FOUND`) — the exports `hipGetDevicePropertiesR0600` and
`hipExtGetLastError` were missing; `ggml-hip.dll` failed right after. Once both were added,
the whole chain loads with `err=0`.

## Outcome (01.01.2027)

After rebuilding `ggml-hip` with `-mcode-object-version=4 --no-offload-compress` and `-DGGML_CUDA_FORCE_MMQ`, the shim allows running llama.cpp on gfx900 without a ubatch limit:

```
llama-bench -m Qwen2.5-0.5B-Instruct-Q8_0.gguf -p 512 -n 64 -ngl 99 -t 2
  Device 0: Radeon RX Vega, gfx900:xnack- (0x900), VMM: no, Wave Size: 64, VRAM: 8176 MiB
  pp512 3084.02 t/s | tg64 190.84 t/s        (ROCm backend)
```

greedy answers of Q8_0/IQ1_S matched the CPU character for character. Without FORCE_MMQ, batches > 8 go to rocBLAS, and rocBLAS 7.2.1 has no Tensile kernels for gfx900 (`TensileLibrary.dat`) — the Tensile path remains an alternative. Details — `docs/development-story.md`, entries 9–11.
