# Patches

## 0001-hip-gfx900-diagnostics.patch

The only patch that makes sense on the current stack: **diagnostics for the case
"the HIP runtime does not expose the device"**. Today llama.cpp in this situation silently
falls back to CPU (which is exactly what is observed with the official ROCm build on gfx900),
and the user does not understand why `-ngl 99` gives no speedup.

The patch touches one place — `ggml_cuda_init()` in `ggml/src/ggml-cuda/ggml-cuda.cu`
(+19 lines relative to `v1.2.0`, only under `#if defined(GGML_USE_HIP)`) — and covers
**both** failure modes of the HIP runtime observed on gfx900/Windows:

| Failure mode | What the patch does | Example on the test bench |
|---|---|---|
| `hipGetDeviceCount()` returned an error (for example, 7.1.1: code 100 "no ROCm-capable device") | a conditional hint is appended to the existing initialization `ERROR` record: "…; if this is a gfx900 (RX Vega 56/64): gfx900 on Windows needs the amdhip64_7.dll shim over the driver HIP 5.7 runtime, see shim/README.md" | `llama-cli --list-devices` prints the hint and `(none)` (exit 0) |
| `hipGetDeviceCount()` returned success, but there are 0 devices | a `WARN` is added: "HIP runtime reported 0 devices… gfx900 needs the amdhip64_7.dll shim over the driver HIP 5.7 runtime, see shim/README.md" | printed with any runtime that reports 0 without an error |

The wording is conditional ("if this is a gfx900"), because any device-count error
(no driver, unsupported GPU, …) reaches the error branch — the hint must not
lead you down a false trail.

Why the hint is folded into the same `ERROR` record rather than a separate `WARN` (established
experimentally, 6 runs): the `--list-devices` handler (`common/arg.cpp:2735-2737`)
enumerates the devices and immediately `exit(0)`, while the llama-common logger is asynchronous
(`common/log.cpp`; the sources say outright that records may be lost before
exit) — a second record queued separately does not have time to flush.
That is why the hint is part of a single `ERROR` record, and it is guaranteed to be visible.
The bit about truncating records at 256 characters was written **erroneously** in the first
version of the comment (the logger grows the buffer); an independent review caught this and the
wording was corrected. Details — `README.md` (Build from source) and `notes/release-review.md`.

### Verification

The patch was applied to the `v1.2.0` tag and built into a real HIP build for gfx900:
`N:\vega-hip\build\hip\bin\ggml-hip.dll` (127.58 MB, device code gfx900).

```powershell
# 1) applicability to a clean v1.2.0 (commit 7b923e6)
git -C <path-to-llama.cpp> worktree add --detach <tmp> 7b923e6
git -C <tmp> apply --check patches\0001-hip-gfx900-diagnostics.patch
#   → exit 0, 1 file changed, 19 insertions(+)
git -C <path-to-llama.cpp> worktree remove --force <tmp>

# 2) behaviour of the built binary (PATH = the required HIP runtime + its libraries_custom\bin)
#    7.2.1: crash 0xC0000005 (fails before printing) — expected, a runtime regression
#    7.1.1: exit 0, "(none)" + the hint about gfx900/the shim from the patch
llama-cli.exe --list-devices
```

Raw logs: `results/hip-runtime-721-listdevices.txt`,
`results/hip-runtime-711-listdevices.txt`; the full build —
`results/hip-build.txt`, `README.md` (Build from source).

### A note about the build, not the code

Part of the "patches for gfx900" is not needed by llama.cpp itself but is needed by the **build
configuration** (it is not fixed in the upstream code, which is why it lives in
`scripts/build-hip-artifacts.ps1` rather than in the patch file):

1. On WIN32 `GGML_HIP` forcibly sets `CXX_IS_HIPCC=TRUE` and **does not pass**
   `GPU_TARGETS` to `CMAKE_HIP_ARCHITECTURES` → without an explicit `--offload-arch=gfx900`
   `hipcc` silently builds device code for **gfx906**;
2. `hipcc.exe` on Windows breaks escaped quotes in `-D` macros
   (`GGML_CUDA_FA_QUANTS="…"`) → the fix: `CMAKE_CXX_COMPILER=clang++.exe --hip-path=<core>`
   (and it is many times faster as well);
3. CMake 4.4 forbids mixing MSVC (C) and Clang (C++/HIP);
4. in the wheel layout of ROCm `HIP_PLATFORM` is not detected (`hip-config.cmake` waits for
   `hipconfig --platform`, but the variable is not set in the unpacked tree) → fixed by
   `$env:HIP_PLATFORM='amd'`;
5. the three wheel prefixes (`_rocm_sdk_core`/`_devel`/`_libraries_custom`) do not match the
   expectations of `hip-targets.cmake`/`hipblas-targets.cmake` → hardlinks (without
   administrator rights).

A detailed analysis with errors and logs — `README.md` (Build from source) and `results/`.

## Why there are no more patches

The specification assumes rewriting the kernels for gfx900 (half2 unpacking, LDS tiles, wave64,
MMQ/MMVQ for Q5_K_M and IQ1_*). In llama.cpp v1.2.0 this is **already done upstream**:

* `GGML_CUDA_CC_VEGA` and physical wave64 — `common.cuh:64,236`;
* the decision "gfx900: dense matrices — dequant + hipBLAS, MMQ only for MoE" —
  `mmq.cu:525-530`;
* GCN configurations of MMQ — `mmq-config-gcn.cuh`, `mmq-config.cuh:146`;
* GCN parameters of MMVQ — `mmvq.cu:105,126,157,538`;
* dequantize IQ1_S/IQ1_M — `convert.cu:228-238,390-405,567-570`;
* the GCN branch of FlashAttention — `fattn.cu:304`.

A detailed map — `docs/development-story.md`.

Duplicating these paths with patches would mean maintaining a fork for functionality
that already exists. The real blocker sits below the llama.cpp level — in the HIP runtime
(see `docs/development-story.md`), and it cannot be solved with llama.cpp patches.

## What to patch if a gfx900 runtime appears

**v1.0.0 update:** a gfx900 runtime on Windows is already available — via the driver
HIP 5.7 + the `amdhip64_7.dll` shim (`docs/development-story.md`), and prefill without rocBLAS
is covered by rebuilding with `-DGGML_CUDA_FORCE_MMQ`. Item 1 below (a build without
rocblas/hipblas) is practically superseded by FORCE_MMQ; what remains is the WDDM budget and the ubatch threshold.

1. `GGML_HIP_NO_ROCBLAS` — a build without `rocblas`/`hipblas` for the case when the
   HIP SDK has no gfx900 Tensile kernels. Verified on v1.2.0: there is no such option upstream
   (0 matches for `GGML_HIP_NO_ROCBLAS`), while `ggml/src/ggml-hip/CMakeLists.txt:46-48`
   hard-requires `find_package(hip/hipblas/rocblas REQUIRED)` and links
   `roc::rocblas roc::hipblas` (line 140). The absence of gfx900 kernels in the distribution
   is confirmed by measurement: see `notes/tensile-gfx900-report.md`.
2. Checking the WDDM budget (`D3DKMTQueryVideoMemoryInfo`) before de-quantizing to FP16.
3. A configurable `ubatch` threshold for choosing MMQ/hipBLAS instead of a hard-coded heuristic.
