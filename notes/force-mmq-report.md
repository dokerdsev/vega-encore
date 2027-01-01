# Forced MMQ (GGML_CUDA_FORCE_MMQ) on gfx900 / RX Vega 56 — build & verification

**Status: SUCCESS.** Rebuild exit code 0, 362/362 steps, llama-cli/bench/server relinked 2027-01-01 00:41.
Build: 00:05:04 → 00:41:25 (~36 min), `-j 3`, one build at a time. Source clean at e7dc1b7.
No rocBLAS/Tensile error, crash or MMQ warning in any run; stderr clean.

## Final flags (CMakeCache.txt)
```
CMAKE_CXX_FLAGS = --offload-arch=gfx900 --hip-path=N:/vega-hip/rocm-7.2.1/_rocm_sdk_core
                  -IN:/vega-hip/rocm-7.2.1/_rocm_sdk_core/include -mcode-object-version=4
                  --no-offload-compress -DGGML_CUDA_FORCE_MMQ
GGML_CUDA_FORCE_MMQ:BOOL=ON
```
Original flags kept verbatim; `-DGGML_CUDA_FORCE_MMQ` appended. The cache option was also set ON so the
cache self-documents (it only adds the same define). **Proof it is engaged:** 464 ninja FLAGS lines carry
`-DGGML_CUDA_FORCE_MMQ`, and the literal `FORCE_MMQ` exists in the new `ggml-hip.dll` — that string is
emitted only inside `#ifdef GGML_CUDA_FORCE_MMQ` (ggml-cuda.cu:4229).

## Why this fixes the ubatch-512 crash
`mm.cu:500` tries MMVQ first for `ne11 <= MMVQ_MAX_BATCH_SIZE` (=8). `mm.cu:509` calls `should_use_mmq()`;
without the define gfx900 reaches `mmq.cu:528` (`return n_experts > 0`) and falls through to hipBLAS/rocBLAS
→ "Could not initialize Tensile host". With it, `mmq.cu:469` returns true first, so batches >8 use ggml's MMQ
kernels (gfx900 has no native dp4a; emulated via `v_mul_i32_i24`, common-math.cuh:38).

## Benches — Qwen2.5-0.5B, `-ngl 99 -t 2`, t/s
| test | pre-forced, `-ub 8` (MMVQ) | forced MMQ, default ubatch 512 |
|---|---|---|
| pp64  | 1097.34 ± 36.66 | **1850.08** ± 19.54 (rerun 1835.97) |
| pp256 | — (pre-rebuild default ub died in rocBLAS) | 2773.01 ± 9.57 |
| pp512 | — (pre-rebuild default ub died in rocBLAS) | 3084.02 ± 15.73 |
| tg8   | 211.39 ± 4.81 | 179.05 ± 3.14 (rerun 183.82) |
| tg64  | — | 190.84 ± 1.15 |
| pp8 (MMVQ both sides) | 1096.29 ± 9.89 | 959.78 ± 29.64 (r=5) |

IQ1_S 0.5B: pre `-ub 8` pp8 1006.78 / tg8 214.96 → forced default-ubatch **pp64 1894.44 / tg64 194.54**
(same-session `-ub 8`: pp64 998.65 / tg64 197.60).

Same-session MMQ-vs-MMVQ at pp64 (immune to clock drift): Q8_0 **+71.9 %** (1850.08 vs 1076.52),
IQ1_S **+89.7 %** (1894.44 vs 998.65). Forced MMQ is clearly faster for prefill and is the only thing
that makes default ubatch work at all on this card.

## Correctness
`llama-cli -m Q8_0 -p "Hello, my name is" -n 16 --temp 0 -ngl 99 -st` (default ubatch → MMQ prefill):
HIP `Hello! How can I assist you today?` == CPU baseline == results/hip-q8-cpu-ref.txt (exact match,
verified in force-mmq-cli-q8.txt / -cpu.txt). Chat banner: Prompt 589–607 t/s, Generation 173–176 t/s.

## Caveats
- Decode is unchanged: `ne11 <= 8` still uses MMVQ even when forced, so `tg` deltas are not a FORCE_MMQ
  effect. Today's MMVQ-path numbers are ~10–12 % below the 23:52 baseline on *both* pp8 and tg8
  (990.8 vs 1096.3; 184.4–188.8 vs 209.4) → device clock/thermal state, so ignore absolute tg deltas here.
- gfx900 lacks native dp4a; MMQ uses the emulated 4×`v_mul_i32_i24` path. Correctness verified on Q8_0 only.
- llama-server built and linked but not exercised.
- Full 72 MB build log kept at `N:\vega-hip\results\force-mmq-build.log`; workspace holds head+tail copies.

## Artifacts
Raw logs: `N:\vega-hip\results\force-mmq-*.txt|.log` == copies in `results/` (build-tail,
configure/2, bench q8-pp64/-rerun/pp256/pp512/pp8-r5/ub8/verbose, iq1s-pp64/ub8, cli-q8/-cpu/-nodisp, version).
Binaries: `N:\vega-hip\build\hip\bin` (ggml-hip.dll 00:36, llama-*.exe 00:41; `amdhip64_7.dll` shim intact).
