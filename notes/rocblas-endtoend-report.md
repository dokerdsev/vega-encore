# Phase 3 вЂ” end-to-end rocBLAS validation (gfx900, Windows)

**Status: BLOCKED at rocBLAS TN/NN (Bljk) GEMM dispatch. FORCE_MMQ remains the practical path.**

## Build (OK)
Separate non-FORCE_MMQ build `N:\vega-hip\build\hip-rocblas` (sibling `build\hip` untouched).
Configured from `N:\vega-hip\src\llama.cpp` via env.ps1 + cmd.exe with the same options as the working
build minus `GGML_CUDA_FORCE_MMQ` (cache: FORCE_MMQ=OFF; build.ninja has `--offload-arch=gfx900`).
`cmake --build -j 3 --target llama-cli llama-bench` в†’ **exit 0 in 45.6 min**. `amdhip64_7.dll` shim
copied from `shim\out` into `bin`. Logs: `results/rocblas-configure.log`, `results/rocblas-build-tail.txt`.

## rocBLAS is actually used вЂ” and fails
`llama-bench -m Qwen2.5-0.5B-Instruct-Q8_0.gguf -p 64 -n 8 -ngl 99 -t 2 -r 3` with
`ROCBLAS_TENSILE_LIBPATH=...\full-out\library`, `ROCBLAS_USE_HIPBLASLT=0`, `ROCBLAS_LAYER=1`:
`rocblas_gemm_ex,T,N,896,64,896,...,f16_r` в†’ `ROCm error: CUBLAS_STATUS_INTERNAL_ERROR ...`
`hipblasGemmEx(...HIPBLAS_OP_T, HIPBLAS_OP_N...)` at `ggml-cuda/mm.cu:246`. Crash on the FIRST
prefill GEMM (exit -1073740791) в†’ no t/s, correctness test cannot run.
Log: `results/rocblas-trace-q8-pp64.txt`.

## Root cause narrowed (ctypes rocblas_sgemm, no llama.cpp involved)
| transa,transb | Tensile layout | status |
|---|---|---|
| T,T | Alik_Bjlk | 0 success |
| N,T | Ailk_Bjlk | 0 success |
| N,N | Ailk_Bljk | 6 internal_error (`hipErrorInvalidDeviceFunction:98`) |
| T,N | Alik_Bljk | 6 internal_error |

All `Bljk` (B non-transposed) libraries fail to dispatch; `Bjlk` work. llama.cpp's f16 GEMM is
T,N = Alik_Bljk вЂ” exactly the broken class. Not type/HPA (SS f32 fails too), not hipblasв†’rocblas
routing (rocBLAS is called directly).

## Fallback-library fix attempt (failed)
The wheel also ships arch-agnostic `TensileLibrary_Type_*_fallback.dat`. Source found:
rocBLAS `library/src/blas3/Tensile/Logic/hip_full/*.yaml` (arch name literally `fallback`).
One combined lazy TensileCreateLibrary run (asm_full + hip_full, 136 YAMLs, 10.4 min, jobs=5) with a
1-line robustness patch to Tensile `SolutionLibrary.merge` produced **116 fallback files**
(`_fallback.dat` + `_fallback_gfx900.hsaco`) in `N:\vega-hip\tensile-gfx900\full2-out\library` вЂ”
but NN/TN sgemm is still status 6 and llama-bench still crashes identically.
Log: `results/rocblas-bench-q8-fallback.txt`.

## Comparison vs FORCE_MMQ (sibling build\hip)
Q8_0: pp64 **1850.08** / pp256 **2773.01** / pp512 **3084.02** t/s; IQ1_S pp64 **1894.44** t/s.
rocBLAS build: crashes during prefill в†’ no numbers. FORCE_MMQ build also reproduces the CPU answer
"Hello! How can I assist you today?" (`results/hip-q8-cpu-ref.txt`).

## Caveats / next ideas (not attempted)
- TT works в†’ a ggml-level operand swap could route T,N through T,T (needs src patch, out of scope).
- Inspect TensileLite selection for Bljk (possible `useBeta`/operation-identifier variant our lazy .dat
  lacks), or run rocBLAS's own client on a TN GEMM to capture the host-side "no solution/fallback" text.
- bf16 (`BB`) kernels exist only in the fallback/source set, not asm.

