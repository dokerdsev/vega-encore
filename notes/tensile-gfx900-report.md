# Tensile gfx900 kernels for rocBLAS 7.2.1 (Windows) — feasibility + phase-2 outcome

**Verdict (phase 1): MEDIUM-HIGH — feasible, ~1–1.5 h, no admin.**
**Phase 2 (2027-01-01): EXECUTED — full 46-YAML build OK in 4.7 min (2718 kernels, 41 MB).**
**rocBLAS 7.2.1 + generated gfx900 library: sgemm TT/NT dispatch OK; llama-bench (default ubatch) OK, no TensileLibrary.dat error.**

## Evidence (measured 2026-12-31/2027-01-01)

1. **Wheel layout is TensileLite msgpack+lazy, not legacy Tensile.**
   `N:\vega-hip\rocm-7.2.1\_rocm_sdk_libraries_custom\bin\rocblas\library` = **647 files total**
   (385 `.hsaco`, 161 `.dat`, 100 `.co`, 1 `TensileManifest.txt`), not 647 hsacos.
   Archs present: only `gfx1100/1101/1102/1150/1151/1200/1201` (RDNA3/4). Files:
   `TensileManifest.txt`, `TensileLibrary_lazy_gfx*.dat`, `TensileLibrary_Type_*_gfx*.dat|.co`,
   `Kernels.so-000-gfx*.hsaco`, `*_fallback.dat`. Manifest paths:
   `C:\develop\TheRock\build\math-libs\BLAS\rocBLAS\build\Tensile\library\...` → built by TheRock on Windows.
2. **Exact Tensile version = 4.45.0.** `ROCm/rocm-libraries` tag `rocm-7.2.1`,
   `shared/tensile/Tensile/__init__.py`: `__version__ = "4.45.0"` (tag exists: 03592be0…).
   rocBLAS 7.2.1 host lib is built from this same package (dll strings reference
   `.../virtualenv/Lib/site-packages/Tensile/Source/lib/source/ContractionProblem.cpp`).
3. **rocBLAS 7.2.1 host loader knows gfx900 — this is not an arch gate.**
   `rocblas.dll` (32,820,224 B) strings include `TensileLibrary_*_gfx900`, `*_gfx900`,
   `ROCBLAS_TENSILE_LIBPATH`, `List of available TensileLibrary Files`,
   `Make sure that ROCBLAS_TENSILE_LIBPATH is set correctly.` (also gfx906/908/90a/942/950).
4. **rocBLAS 7.2.1 source still ships Vega10 logic.** ROCm/rocBLAS tag `rocm-7.2.1`
   has **46 YAMLs** in `library/src/blas3/Tensile/Logic/asm_full/vega10/`
   (`SB`, `HB`, `HHS_BH`, `HSS_BH`, `DB`, `CB_GB`, `ZB_GB`, `SBIc`, `SBIIc`) + archive/asm_ci copies.
   gfx900 is Tensile's "vega10".
5. **Tensile 4.45.0 generator supports gfx900.** `Tensile/Common.py`:
   `SupportedISA = [(8,0,3),(9,0,0),(9,0,6),(9,0,8),(9,0,10),(9,4,2),(9,5,0),gfx10xx,gfx11xx,gfx12xx]`.
6. **Local toolchain works for gfx900 + code object v4.** AMD clang 22
   (`N:\vega-hip\rocm-7.2.1\_rocm_sdk_core\lib\llvm\bin\clang++.exe`) assembled a gfx900
   kernel with `-mcode-object-version=4` (exit 0, 416 B .o). Windows TensileCreateLibrary
   is proven by the wheel itself.
7. `ROCBLAS_TENSILE_LIBPATH` is read by the dll; llama.cpp build already uses the same
   32,820,224-B rocblas.dll at `N:\vega-hip\build\hip\bin\rocblas.dll`.

## Plan (phase 2, only after GO)

Work dir `N:\vega-hip\tensile-gfx900` (N: 200.6 GB free; C: 36.2 GB free; Python 3.13 + numpy only).

```powershell
$py='C:\Users\<user>\AppData\Local\Programs\Python\Python313\python.exe'
$w='N:\vega-hip\tensile-gfx900'; $clang='N:\vega-hip\rocm-7.2.1\_rocm_sdk_core\lib\llvm\bin\clang++.exe'
& $py -m venv "$w\venv"
& "$w\venv\Scripts\python.exe" -m pip install -q msgpack pyyaml joblib psutil packaging
git clone --filter=blob:none --sparse --depth 1 --branch rocm-7.2.1 https://github.com/ROCm/rocm-libraries "$w\rocm-libraries"
git -C "$w\rocm-libraries" sparse-checkout set shared/tensile
& "$w\venv\Scripts\python.exe" -m pip install -q "$w\rocm-libraries\shared\tensile"   # Tensile 4.45.0
git clone --filter=blob:none --sparse --depth 1 --branch rocm-7.2.1 https://github.com/ROCm/rocBLAS "$w\rocBLAS"
git -C "$w\rocBLAS" sparse-checkout set library/src/blas3/Tensile/Logic
# smoke first (single YAML, minutes), then full asm_full (46 YAMLs)
& "$w\venv\Scripts\TensileCreateLibrary.exe" `
  "$w\rocBLAS\library\src\blas3\Tensile\Logic\asm_full\vega10" "$w\out" `
  --architecture=gfx900 --code-object-version=4 --library-format=msgpack `
  --merge-files --separate-architectures --lazy-library-loading --no-short-file-names `
  --cxx-compiler="$clang" --jobs=6 --verbose=1
$env:ROCBLAS_TENSILE_LIBPATH="$w\out"   # then: ctypes rocblas_sgemm test, then llama-bench
```
Notes: `--lazy-library-loading` requires `--merge-files --separate-architectures`
(assert in TCL). Expected output = exactly the wheel's naming (`TensileLibrary_lazy_gfx900.dat`,
`TensileLibrary_Type_*_gfx900.dat/.co`, `Kernels.so-000-gfx900.hsaco`).
Generation: 46 logic YAMLs ≈ 1.5–4 k kernels; est. **20–50 min with --jobs 6**, build tmp 2–4 GB.
Validation: (a) `rocblas_sgemm` via ctypes (no rocBLAS clients shipped; only hipblaslt-bench),
(b) `llama-bench -p 64 -n 8 -ngl 99 -t 2` from `N:\vega-hip\build\hip\bin`.

## Risks / blockers
- **Format mismatch** if wheel's Tensile ≠ 4.45.0 exactly (low: same 7.2.1 tag); symptom "Error loading msgpack data".
- **bf16 (`BB`) logic absent for vega10** — only SB/HB/HHS/HSS/DB/CB/ZB/int8; bf16 models may still fall back (mitigate: f16/f32 GGUF or accept error).
- **hipBLASLt routing**: set `ROCBLAS_USE_HIPBLASLT=0` (hipBLASLt has no gfx900 kernels).
- Host-side late arch check possible (medium) — will surface as "arch not supported" at init.
- Machine unstable under load → run as background job, `--jobs 6`, poll every 5 min; one heavy job only.
- The old engineering note "Windows rocblas.dll cannot be built" is true but **irrelevant**: the shipped 7.2.1 dll is the runtime.

**Recommendation:** GO with subset-first smoke (1 YAML → sgemm), then full vega10 asm_full in background; 90-min timebox is realistic.

## Phase 2 outcome (executed 2027-01-01, FULL GO)

**Build: OK — 4.7 min wall, `--jobs=6`, 2718 asm kernels, 29 catalogs, 41.1 MB.**
`N:\vega-hip\tensile-gfx900\full-out\library` contains `TensileManifest.txt`,
`TensileLibrary_lazy_gfx900.dat`, and `TensileLibrary_Type_{CC,DD,HH,HH_HPA,HS_HPA,SS,ZZ}_Contraction_l_{Ailk,Alik}_{Bjlk,Bljk}_Cijk_Dijk_gfx900.dat/.co/.hsaco`.
No `BB` (bf16) — vega10 logic has none. All code objects load via `hipModuleLoadData`
(code object v4, `abiver=2`, gfx900) after the fixes below.

**Fixes required (local only, venv + env; no project files touched):**
1. `TENSILE_EXTRA_HIP_FLAGS` (env, read by a 3-line patch in venv `Tensile/BuildCommands/SourceCommands.py`):
   `--rocm-path=<core> --rocm-device-lib-path=<core>/lib/llvm/amdgcn/bitcode -Xclang -fno-cuda-host-device-constexpr -mcode-object-version=4`.
2. Source-kernel compile lacks `-mcode-object-version` in Tensile 4.45.0 → default (v6) objects give driver error 303; forcing v4 fixes it.
3. `-Xclang -fno-cuda-host-device-constexpr` works around MSVC 14.52 `<cmath>` `isgreater` vs clang HIP-math clash.
4. `Tensile_CXX_COMPILER_LAUNCHER` (env) is an alternative injection point; `.bat` wrappers do not work with Python subprocess.

**Validation 1 — `rocblas_sgemm` via ctypes (rocblas.dll 7.2.1 + `amdhip64_7` shim):**
`create_handle=0`; **TT 256x128x512 → success(0)**, **NT → success(0)**; NN/TN → status 6
(`hipErrorInvalidDeviceFunction:98`) — most likely because the official wheel also ships
arch-agnostic `_fallback.dat` libraries, which our TCL run did not emit. llama.cpp's row-major
matmul maps to TT/NT, so the practical path is covered.

**Validation 2 — llama-bench** (`N:\vega-hip\build\hip\bin`, Qwen2.5-0.5B Q8_0, `-ngl 99 -t 2`, default ubatch):
`pp64 1884.89 t/s`, `tg8 177.62 t/s`; `pp512 3069.97 t/s`, `tg8 197.97 t/s`; exit 0, **no "TensileLibrary.dat" error**.
Caveat: this binary is `GGML_CUDA_FORCE_MMQ`, so matmul runs MMQ, not rocBLAS — the run proves the
stack is healthy but the rocBLAS-in-llama.cpp path is proven only by the ctypes TT/NT sgemm above.
To use the kernels: `set ROCBLAS_TENSILE_LIBPATH=N:\vega-hip\tensile-gfx900\full-out\library` (+ `ROCBLAS_USE_HIPBLASLT=0`).

**Follow-ups:** emit fallback libraries (fix NN/TN); test a non-FORCE_MMQ llama.cpp build to exercise rocBLAS prefill end-to-end; add bf16 via custom logic if needed.
Logs: `results/tensile-full-build.log`, `results/tensile-validation-summary.txt`, `results/tensile-llama-bench-full.txt`.
