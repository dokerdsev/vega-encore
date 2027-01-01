# rocBLAS on gfx900: root cause of the TN failure and the fix

Status: **fixed** (commit on `main`). This is not part of the v1.0.0 release
archive; the release stays on the forced-MMQ configuration described in README.

## Symptom

llama.cpp built against rocBLAS (without `GGML_CUDA_FORCE_MMQ`) failed during
prefill with:

```
ROCm error: CUBLAS_STATUS_INTERNAL_ERROR
  in function ggml_cuda_mul_mat_cublas_impl (mm.cu)
  hipblasGemmEx(..., HIPBLAS_OP_T, HIPBLAS_OP_N, ...)
```

The rocBLAS trace shows the failing call is an **f16** `rocblas_gemm_ex` in the
`T,N` layout, for example `T,N 896x64x896` with `f16_r` operands.

## Root cause

The gfx900 Tensile library had been generated in the **lazy** format
(`TensileLibrary_lazy_gfx900.dat` plus per-type files) by Tensile 4.45.0.
rocBLAS 7.2.1's lazy loader does not consume that format correctly for gfx900:
only the `T,T` solutions are registered. All other transpose combinations return
`rocblas_status_not_implemented` (6), which hipBLAS maps to
`CUBLAS_STATUS_INTERNAL_ERROR`.

Direct evidence (rocBLAS called through the `amdhip64_7.dll` shim, 64x64x64 sgemm):

| Library | TT | TN | NT | NN |
|---|---|---|---|---|
| lazy (`full-out`) | 0 | 6 | 6 | 6 |
| legacy fallback (`fallback-out`) | 0 | 0 | 0 | 0 |
| legacy monolithic tuned (`tuned`, this fix) | 0 | 0 | 0 | 0 |

So the kernels existed in the lazy catalog, but the dispatcher could not use
them; the legacy monolithic `TensileLibrary_gfx900.dat` is read fine.

## Fix

Generate the Tensile library in the default **monolithic** packaging (do not pass
`--lazy-library-loading`). Same logic files, same kernels, different container:

```powershell
TensileCreateLibrary.exe <Logic/asm_full/vega10> <out> HIP `
  --architecture gfx900 --code-object-version V4 --no-enumerate --jobs 6
```

Result: `TensileLibrary.dat` (≈6 MB) plus per-solution kernels (2731 files).
Point rocBLAS at it at runtime:

```powershell
$env:ROCBLAS_TENSILE_LIBPATH = 'N:\vega-hip\tensile-gfx900\tuned\library'
```

The reproducible wrapper is `scripts/build-tensile-monolithic.ps1`.

Verified properties:

- sgemm `T,N` returns success and is numerically correct (64x64x64, all ones
  times 2s → 128.0 expected, 128.0 actual);
- sgemm throughput for 512x896x896: TT ≈ 6.3, TN ≈ 6.0, NT ≈ 6.35, NN ≈ 4.2 TFLOPS
  (the fallback catalog gives 2.5–3.7 TFLOPS);
- `-fa off` with `-ub 64` no longer crashes (`results/fa-off-ub64.txt`);
- F16 models work at `-ub 512` (`results/f16-ub512-tuned.txt`); with the lazy
  catalog the same run crashes, so the fix also removes the F16 ubatch limitation;
- llama.cpp prefill is no longer slower than Vulkan.

## Measured results

llama-bench, `-ngl 99 -t 2`, `-r 3`, pp512 / tg128, default ubatch:

| Model | HIP rocBLAS (tuned) | HIP MMQ (force) | Vulkan | vs Vulkan |
|---|---:|---:|---:|---:|
| Qwen2.5-0.5B Q8_0 | 4916.37 / 209.97 | 3110.27 / 201.82 | 3903.69 / 233.87 | +26 % / −10 % |
| Qwen2.5-0.5B IQ1_S | 5098.19 / 219.05 | 3305.26 / 220.04 | 4083.38 / 181.77 | +25 % / +20 % |
| Qwen2.5-1.5B Q5_K_M | 1558.86 / 120.52 | 1069.56 / 120.05 | 1390.17 / 116.40 | +12 % / +4 % |

Raw logs: 
esults/hip-tuned-*.txt, 
esults/hip-mmq-*.txt, 
esults/vulkan-*.txt.

This meets the project goal of +15–30 % prefill over Vulkan on 0.5B models
(+25–26 %) and improves decode on IQ1_S and the 1.5B model.

## Caveats

- The non-MMQ build computes matmul in **f16** (`hipblasGemmEx`), so greedy
  answers are not byte-identical to the CPU build (for example "help" instead of
  "assist"). This is normal for llama.cpp without MMQ, but output quality should be
  validated (perplexity, task tests) before relying on it.
- The tuned library is a runtime artifact (not committed). The release archive
  keeps the forced-MMQ default, which is byte-identical to CPU on Q8_0 and IQ1_S.
- Windows-only paths in the script (`N:\toolchain`, `N:\vega-hip`) are parameters,
  not hard requirements.

## Reproduction

```powershell
# 1) build the monolithic library (≈5–8 minutes)
powershell -ExecutionPolicy Bypass -File .\scripts\build-tensile-monolithic.ps1

# 2) benchmark with the rocBLAS build (no FORCE_MMQ)
$env:VEGA_ROOT = 'N:\vega-hip'
. .\scripts\hip-env.ps1
$env:ROCBLAS_TENSILE_LIBPATH = "$env:VEGA_ROOT\tensile-gfx900\tuned\library"
& "$env:VEGA_ROOT\build\hip-rocblas\bin\llama-bench.exe" `
    -m "$env:VEGA_ROOT\models\Qwen2.5-0.5B-Instruct-Q8_0.gguf" `
    -p 512 -n 128 -r 3 -ngl 99 -t 2
```

Raw numbers: `results/rocblas-tuned-bench.txt`.
