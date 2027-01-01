# Changelog

All notable changes to Vega Encore are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `docs/rocblas-gfx900-fix.md`: root cause of the gfx900 `T,N` rocBLAS failure
  (lazy Tensile format not loaded by rocBLAS 7.2.1) and the monolithic-library fix,
  with measurements.
- `scripts/build-tensile-monolithic.ps1`: reproducible build of the monolithic
  gfx900 Tensile library.
- Optional tuned rocBLAS path: prefill +27–28 % over Vulkan on 0.5B models,
  `-fa off` with `ubatch > 8` no longer crashes.

### Changed

- README: the "prefill slower than Vulkan" limitation now applies to the default
  forced-MMQ build; the tuned rocBLAS alternative is documented.

## [1.0.0] — 2027-01-01

First official release: llama.cpp runs through HIP on the AMD RX Vega 56 (gfx900)
under Windows, using the driver-shipped HIP 5.7 runtime.

### Added

- `amdhip64_7.dll` shim (`shim/`): forwards the 554 exports of the system HIP 5.7
  runtime and implements `hipGetDevicePropertiesR0600` (translating
  `hipDeviceProp_t` 5.7 → R0600) and `hipExtGetLastError`.
- `shim/gen_shim.py`: deterministic, offline shim generator with bundled HIP 5.7.1
  and 7.2.1 headers (`shim/headers/`) and reproducible build script.
- PowerShell tooling: `hip-env.ps1` (runtime environment), `hip-kernel-bringup.ps1`
  (import library from the system DLL → gfx900 kernel build → execution check),
  `hip-llamacpp-smoke.ps1` (device, benchmark, and GPU-vs-CPU answer comparison).
- `scripts/build-gfx900-mmq.ps1`: reproducible build of the working configuration
  (code object v4, `--no-offload-compress`, `GGML_CUDA_FORCE_MMQ`, shim deployment).
- `docs/development-story.md`: concise narrative of how the project was
  developed, from the first failed attempts to a working build.

- `notes/`: FORCE_MMQ, Tensile gfx900, rocBLAS end-to-end, QA, and review reports.
- `patches/0001-hip-gfx900-diagnostics.patch`: 19-line diagnostics patch for
  llama.cpp v1.2.0.
- SPDX MIT headers in all source files; `THIRD_PARTY_NOTICES.md` with AMD HIP header
  and llama.cpp notices.

### Changed

- Roadmap: the project now documents that the driver HIP 5.7 runtime plus the shim
  is the supported path; the previous conclusion that HIP is impossible on gfx900
  applied only to the portable ROCm 7.x wheels.
- Build configuration requires `-mcode-object-version=4` and
  `-DGGML_CUDA_FORCE_MMQ` for gfx900 under the HIP 5.7 runtime.

### Fixed

- `0xC0000135` / missing-symbol failures when loading HIP SDK 7.x libraries against
  the 5.7 runtime (resolved by the shim).
- `shared object initialization failed` on kernel launch (code object v6 → v4).
- rocBLAS `TensileLibrary.dat not found` (gfx900 Tensile kernels were generated and
  are accepted by rocBLAS; the `T,N` dispatch gap remains, so MMQ is the working
  path).

### Known issues

- Prefill is 17–23 % slower than Vulkan on this hardware.
- rocBLAS `T,N` (`Bljk`) dispatch fails with the lazy Tensile catalog; fixed on
  `main` with a monolithic catalog (see `docs/rocblas-gfx900-fix.md`). Forced MMQ
  is the default in v1.0.0.
- F16 / BF16 / IQ1_M with ubatch > 8 are expected to fail (use `-ub 8`).
- `-fa off` with ubatch > 8 crashes in rocBLAS.
- Perplexity on HIP was not measured.
- Quant coverage is limited to Q8_0, Q5_K_M, and IQ1_S; `test-backend-ops` was not run.
- Validated on a single GPU and a single driver version.
