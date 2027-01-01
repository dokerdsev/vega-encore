# Vega Encore v1.0.0 — 2027-01-01

**First official release.** Everything in this repository is **MIT** licensed: see
`LICENSE` and the SPDX headers in every source file. Bundled HIP headers and the
llama.cpp patch target are MIT as well; see `THIRD_PARTY_NOTICES.md`.

**Not included in this archive:** the rocBLAS/Tensile fix documented in
`docs/rocblas-gfx900-fix.md` landed on `main` after v1.0.0. This archive
corresponds to commit `76f5c14` and uses the forced-MMQ configuration only.

**Experimental HIP path for llama.cpp on AMD RX Vega 56 under Windows.** Validated
on one GPU and one driver version, with a small set of quantized models. Prefill is
slower than Vulkan; generation speed depends on the model.

## What this is

AMD does not support gfx900 in the Windows HIP SDK, yet the Adrenalin driver ships a
HIP 5.7 runtime that works on this GPU. Vega Encore bridges the two worlds:

- a shim (`amdhip64_7.dll`) that exposes the driver runtime under the HIP SDK 7.x
  ABI, including the versioned `hipGetDevicePropertiesR0600` entry point;
- a `ggml-hip` build with `-mcode-object-version=4` (the 5.7 runtime rejects v5/v6
  on gfx900) and `-DGGML_CUDA_FORCE_MMQ` (avoids the broken rocBLAS `T,N` path);
- reproducible PowerShell tooling, a deterministic shim generator, and evidence
  logs for every claim in this document.

## What is included

| Path | Contents |
|---|---|
| `README.md` | Overview, quick start, build instructions, limitations |
| `docs/development-story.md` | How the project was developed (English) |
| `shim/` | Shim source, generator, bundled HIP headers, build script, README |
| `patches/` | Diagnostics patch for llama.cpp v1.2.0 and its README |
| `scripts/` | PowerShell tooling: environment, dependencies, builds, benchmarks, bring-up, smoke tests |
| `tests/` | Minimal HIP kernel and CPU reference answers for the smoke test |
| `notes/` | Reports: FORCE_MMQ, Tensile gfx900, rocBLAS end-to-end, QA, review |
| `results/` | Raw measurement logs (text) |

Binaries and models are **not** included (size and licensing). The working build is
produced by `scripts/build-gfx900-mmq.ps1`; the development story is in
`docs/development-story.md`.

## Verified functionality

- The GPU is visible to the HIP runtime: `hipGetDeviceCount=1`, `Radeon RX Vega`,
  `gfx900:xnack-`, 7.98 GiB.
- The minimal kernel (`a + b`) executes on the GPU and matches the CPU:
  `RESULT: OK (0/1024 mismatches)`.
- llama.cpp runs on the GPU with Qwen2.5-0.5B Q8_0, Qwen2.5-0.5B IQ1_S, and
  Qwen2.5-1.5B Q5_K_M. Greedy answers for Q8_0 and IQ1_S are byte-identical to the
  CPU build; the smoke test enforces this automatically.
- FlashAttention: `-fa on` / `-fa auto` work (exit 0, correct answer). See
  limitations for `-fa off`.
- Memory: 0.5B Q8_0 with a 2048-token context uses about 562 MiB of GPU buffers;
  with a 32K context about 992 MiB, far below the 7.1 GB budget.

## Performance (2 threads, default ubatch 512, `-r 3`)

| Model | Test | HIP | Vulkan | CPU | HIP / Vulkan |
|---|---|---:|---:|---:|---:|
| Qwen2.5-0.5B Q8_0 | pp512 | 3110.39 | 3881.00 | 132.66 | 0.80× |
| Qwen2.5-0.5B Q8_0 | tg128 | 176.96 | 232.41 | 31.28 | 0.76× |
| Qwen2.5-0.5B IQ1_S | pp512 | 3360.15 | 4038.23 | 165.60 | 0.83× |
| Qwen2.5-0.5B IQ1_S | tg128 | 203.03 | 181.24 | 9.00 | 1.12× |
| Qwen2.5-1.5B Q5_K_M | pp512 | 1071.72 | 1386.21 | — | 0.77× |
| Qwen2.5-1.5B Q5_K_M | tg128 | 108.93 | 89.71 | — | 1.21× |

**Verdict.** Functional criteria are met; the original target of +15–30 % on pp512
versus Vulkan is **not** met (HIP is 17–23 % slower on prefill). Decode is at parity
or faster for IQ1_S and Qwen2.5-1.5B and slower for Q8_0. The reason is hardware:
gfx900 has no dp4a or matrix cores, so the MMQ path emulates dot products.

## Known limitations

- **rocBLAS path:** Tensile kernels for gfx900 can be generated and are accepted by
  rocBLAS, but rocBLAS 7.2.1 does not load the lazy catalog, so the `T,N` dispatch
  that llama.cpp requires fails. A monolithic Tensile catalog fixes it on `main`
  (see `docs/rocblas-gfx900-fix.md`); this archive still uses forced MMQ.
- **F16 with ubatch > 8:** F16 matmul reaches rocBLAS even in the forced-MMQ
  build. This archive uses the lazy Tensile catalog, where ubatch 512 crashes; use
  `-ub 8`, or switch to the monolithic catalog documented on `main`
  (`docs/rocblas-gfx900-fix.md`). BF16 and IQ1_M were not tested.
- **FlashAttention:** `-fa on` / `-fa auto` work; `-fa off` with ubatch > 8 crashes in
  rocBLAS. Keep the default or use `-ub 8`.
- **Perplexity on HIP was not measured.** The −0.31 % (8 chunks) and −1.34 % (IQ1_S,
  1 chunk) figures come from the Vulkan path.
- **Quant coverage:** Q8_0, Q5_K_M, and IQ1_S were exercised; byte-identical CPU
  comparison was performed for Q8_0 and IQ1_S only. `test-backend-ops` was not run.
- **Driver dependency:** the setup relies on the HIP 5.7 runtime in
  `C:\Windows\System32`. A driver update may change it.
- **Single-machine validation:** tested on one GPU and one driver version; not
  validated on another computer.
- **Third-party applications** that ship their own llama.cpp runtime (for example
  LM Studio) will not pick up this fix. Use their Vulkan backend or the included
  `llama-server`.

**Local commit note.** Logs may mention `e7dc1b7` (and later `c66785f`): this is a
local commit on the `vega-gfx900` branch, equal to upstream `7b923e6` (v1.2.0) plus
the diagnostics patch. It does not exist upstream.

## How to verify

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
$env:VEGA_ROOT = 'N:\vega-hip'     # directory containing build\, rocm-7.2.1\, models\
. .\scripts\hip-env.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\hip-kernel-bringup.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1
```

Both commands must exit 0. The smoke test compares the generated GPU text with the
CPU reference in `tests/expected/qwen2-0.5b-q8_0-hello.txt` and exits 1 on a
mismatch. Raw evidence is in `results/` and `notes/`.

## Pre-release QA

The package was reviewed by a QA subagent acting as an external user. Note: the run
was performed **on the same machine** (same gfx900 and driver), not by an
independent team and not on a different computer. Report:
`notes/release-qa-report.md`; follow-up review of the fixes:
`notes/release-review.md`.

## License

MIT — see `LICENSE`. All source files carry SPDX headers. Third-party components are
MIT as well (AMD HIP headers, llama.cpp, ROCm/rocBLAS/Tensile); see
`THIRD_PARTY_NOTICES.md`. No third-party binaries are distributed.
