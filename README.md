# vega-hip-gfx900 — HIP-бэкенд llama.cpp для RX Vega 56 (gfx900) под Windows

Репозиторий содержит результат обследования и инженерные артефакты по ТЗ «Нативный
высокопроизводительный HIP-бэкенд llama.cpp для AMD RX Vega 56 (gfx900) на Windows».

## Статус (итерация 2, 2026-12-30)

| Направление | Статус |
|---|---|
| Аудит стенда | ✅ `docs/00-environment-audit.md` |
| Портативный стек без прав администратора (MSVC + Windows SDK + HIP SDK) | ✅ `scripts/env.ps1`, `fetch-deps.ps1`, `fetch-rocm.ps1` |
| Компиляция HIP-ядер под gfx900 | ✅ `clang++ 22 --offload-arch=gfx900` |
| **HIP runtime на gfx900: драйверный 5.7** (`C:\Windows\System32\amdhip64.dll`) | ✅ **работает**: `hipGetDeviceCount=1`, `Radeon RX Vega`, `gfx900:xnack-`, 7.98 GiB; ядро `a+b` исполняется и считается верно (code object v4) — `docs/11-diary.md` записи 6–7, `scripts/hip-kernel-bringup.ps1` |
| HIP runtime: портативные wheels ROCm 7.x | ❌ 7.2.1 — падение `0xC0000005`; 7.1.1 — код 100 «no ROCm-capable device»; 0 устройств (`docs/04`) |
| llama.cpp на HIP (прослойка `amdhip64_7.dll` + cov4 + `GGML_CUDA_FORCE_MMQ`) | ✅ **работает** на gfx900 без ограничений по ubatch: Q8_0 `pp512 3084.02` / `tg64 190.84` t/s, greedy-ответы совпали с CPU (`docs/11-diary.md`, запись 11) |
| rocBLAS: Tensile-ядра gfx900 | ⚠️ **собраны** (2718 ядер, 41.1 МБ), `rocblas_sgemm` TT/NT → success(0); но llama.cpp-класс `T,N` (`Bljk`) не диспатчится (`CUBLAS_STATUS_INTERNAL_ERROR`), prefill через rocBLAS падает. Практический путь — FORCE_MMQ (`docs/11-diary.md` записи 11–13) |
| Патченная HIP-сборка llama.cpp под gfx900 | ✅ **собрана** (259/259 целей, device-код строго gfx900) и **исполняется** на драйверном HIP 5.7 через прослойку `amdhip64_7.dll` + пересборку cov4 (`docs/11-diary.md` записи 9–10, `docs/06`) |
| Высокоуровневые оптимизации из ТЗ (волна 64, DP4A-off, GCN-тaйлы, MMVQ) | ✅ уже в upstream llama.cpp — патчить не нужно (`docs/02`) |
| Baseline 1 (официальный HIP/ROCm b13805) | ✅ измерен: 0 устройств, откат на CPU |
| **Baseline 2 (Vulkan) — единственный рабочий GPU-путь** | ✅ **pp512 1393.70 ± 7.09 t/s, tg128 117.93 ± 0.64 t/s** (`-t 4`), PPL 8.5584, пик VRAM 2.62 GB (`docs/05`) |
| IQ1_S на GPU (Vulkan) | ✅ pp512 4128 t/s, tg64 151 t/s, PPL конечный, без NaN/Inf |
| Критерий «PPL ≤0.1 % от CPU» | ⚠️ **не подтверждён**: Δ(GPU−CPU) = −0.31 % на одной и той же Q5_K_M; FP16-эталон не измерен (`docs/05` §4) |
| Target (патченный HIP gfx900) | ❌ **недостижим** на текущем стеке AMD — см. `docs/08-final-report.md` |
| Сборка/тесты одним скриптом | ✅ `scripts/build-all.ps1`, `verify-stack.ps1`, `build-hip-artifacts.ps1`, `bench.ps1`, `bench-matrix.ps1` |

**Главный вывод (обновлён 01.01.2027):** HIP на gfx900 **работает полностью**. Драйверный HIP 5.7 runtime (System32) видит карту и исполняет ядра; llama.cpp запускается через прослойку `amdhip64_7.dll` (перекладка `hipDeviceProp_t` 5.7→R0600), пересборку `ggml-hip` с code object v4 и `-DGGML_CUDA_FORCE_MMQ`: default ubatch 512 работает, Q8_0 `pp512 3084.02` / `tg64 190.84` t/s, greedy-ответы совпали с CPU (`docs/11-diary.md`, записи 6–11). Портативные wheels ROCm 7.x gfx900 не принимают — именно они дали прежний ошибочный вывод «HIP невозможен» (`docs/04` §8). Остаётся rocBLAS/Tensile-путь как альтернатива MMQ (сборка gfx900-ядер идёт отдельным агентом); Vulkan — второй рабочий GPU-путь (`docs/03`, `docs/05`).

**Что осталось:** rocBLAS/Tensile-путь как альтернатива MMQ (агент Tensile собирает gfx900-ядра; FORCE_MMQ уже даёт рабочий prefill с ubatch 512) и проверка `llama-server`.

## Что измерено

| Конфигурация | pp512, t/s | tg128, t/s | PPL (8×4096) | VRAM |
|---|---:|---:|---:|---:|
| **Vulkan** (официальная сборка b13805) | **1393.70 ± 7.09** | **117.93 ± 0.64** | 8.5584 ± 0.16539 | 2.62 GB |
| CPU (2 потока) | 71.84 | 20.94 | 8.5853 ± 0.16542 | — |
| HIP/ROCm (официальная сборка) | — | — | — | 0 устройств |
| Target: патченный HIP gfx900 | — | — | — | runtime отказывает |

Модель: Qwen2.5-1.5B-Instruct Q5_K_M. Дополнительно: pp4096 = 974.68 t/s,
tg128 на глубине 4096 = 113.41 t/s; IQ1_S 0.5B — pp512 4128 t/s / tg64 151 t/s.
Пик VRAM за сессию — 2.62 GB dedicated (≈4.1 GB с shared) против бюджета 7.1 GB.
Полные таблицы — `docs/05-bench-gap.md` и `docs/03-test-report.md`.

## Структура

```
docs/
  00-environment-audit.md     аудит железа/драйвера/тулчейна, нестабильность стенда
  01-stage1-hip-runtime.md    проверка HIP runtime и rocBLAS-поддержки gfx900 (итерация 1)
  02-architecture.md          карта gfx900-поддержки в llama.cpp v1.2.0
  03-test-report.md           отчёт о тестировании (итерация 1)
  04-runtime-recheck.md       перепроверка runtime 7.2.1 / 7.1.1 / 6.4.4-эпоха, матрица AMD
  05-bench-gap.md             матрица Vulkan, IQ1_S, истинный CPU-PPL, ловушка -ngl 0
  06-hip-build.md             сборка GGML_HIP=ON под gfx900: 5 обойдённых дефектов, смоуки
  07-rocblas-gfx900.md        rocBLAS/Tensile для gfx900: состав поставки, пайплайн, чек-лист
  08-final-report.md          ИТОГОВЫЙ отчёт: критерии приёмки ТЗ, этапы, вердикт, рекомендации
  09-review.md                независимое ревью пакета (4 HIGH / 7 MEDIUM / 4 LOW / 3 NIT, BLOCKER нет)
  10-review-fixes.md          что исправлено по итогам ревью, с доказательствами
  11-diary.md                 дневник bring-up: карта → ядро → llama.cpp → корректность → скорость`r`n  13-usage-persistence.md     перманентность окружения, запуск, сторонний софт (LM Studio и т.п.)
tests/
  add_arrays.hip              простейшее ядро a+b для проверки запуска HIP (компилируется под gfx900)
scripts/
  env.ps1                     окружение: портативный MSVC + Windows SDK + ROCm/HIP
  fetch-deps.ps1              ROCm wheels 7.2.1, сборки llama.cpp, модель, корпус
  fetch-rocm.ps1              портативная установка любой версии ROCm (7.1.1/7.2/7.2.1/6.4.4)
  verify-stack.ps1            предполётная проверка: GPU/gfx, тулчейн, rocBLAS-ядра, runtime, WDDM
  build-llama.ps1             сборка llama.cpp (cpu / hip gfx900 / vulkan)
  build-hip-artifacts.ps1     HIP-сборка с патчем + смоуки на 7.2.1 и 7.1.1
  build-all.ps1               полный конвейер: preflight → сборки → rocBLAS → смоуки → манифест
  build-rocblas-gfx900.ps1    TensileLibrary_gfx900 (Plan/Tensile/Full), пост-условия ТЗ
  bench.ps1                   llama-bench / llama-perplexity + сэмплинг VRAM
  bench-matrix.ps1            матрица замеров: произвольные args, VRAM, таймауты
  hip_probe.py                проверка HIP runtime без компилятора (ctypes)
  hip-kernel-bringup.ps1      bring-up ядра на драйверном HIP 5.7: import-lib из System32, компиляция gfx900, запуск
  hip-llamacpp-smoke.ps1      запуск llama.cpp на driver HIP 5.7 через прослойку (Q8_0, -ub 8)`r`n  hip-env.ps1                 окружение для запуска HIP-сборок (PATH, Tensile-ядра, hipblaslt off)
patches/
  0001-hip-gfx900-diagnostics.patch   диагностика «0 HIP-устройств» с подсказкой про gfx900
results/                      сырые логи замеров, проб runtime, сборки, манифесты
```

## Быстрый старт

```powershell
# 1) зависимости (без прав администратора)

> **Релиз v1.0.0 (2027-01-01).** Что входит, результаты приёмки и известные ограничения — `RELEASE.md`; история — `CHANGELOG.md`; свежий QA-отчёт — `notes/release-qa-report.md`.
powershell -ExecutionPolicy Bypass -File .\scripts\fetch-deps.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\fetch-rocm.ps1 -Version 7.1.1

# 2) предполётная проверка (ожидаемо exit code 2: gfx900-ядер нет, runtime отказывает)
powershell -ExecutionPolicy Bypass -File .\scripts\verify-stack.ps1 -ProbeRuntime -Json

# 3) рабочая GPU-сборка (Vulkan) + HIP-сборка с диагностикой
powershell -ExecutionPolicy Bypass -File .\scripts\build-all.ps1 -Backends vulkan,hip -Jobs 2 -Force

# 4) замеры (bench-matrix требует явных аргументов; запускать в сессии PowerShell)
powershell -ExecutionPolicy Bypass -File .\scripts\bench.ps1 -Backend vulkan -Mode bench
$m = 'N:\vega-hip\models\Qwen2.5-1.5B-Instruct-Q5_K_M.gguf'
.\scripts\bench-matrix.ps1 -Name vulkan-base -Exe 'N:\vega-hip\baseline\vulkan\llama-bench.exe' `
    -BenchArgs @('-m', $m, '-ngl', '99', '-p', '512', '-n', '128', '-r', '3', '-t', '2')

# 5) этап 1 ТЗ (rocBLAS/Tensile gfx900): план и dry-run
powershell -ExecutionPolicy Bypass -File .\scripts\build-rocblas-gfx900.ps1 -Mode Plan
```

## Независимое ревью

Пакет прошёл независимый аудит (`docs/09-review.md`): вердикт ядра проекта
(«HIP/gfx900 на Windows не запускается; рабочий путь — Vulkan») подтверждён
независимыми прогонами; найденные замечания (4 HIGH, 7 MEDIUM, 4 LOW, 3 NIT,
BLOCKER нет) исправлены — построчная реакция с доказательствами в
`docs/10-review-fixes.md`. Ревью также закрыло два пробела: протестирован
`llama-server` на HIP-сборке и заархивированы все ранее «непубликованные» числа
(см. `results/ngl0-trap-archive.txt`).

## Ограничения результата

* Target-сборка HIP **не исполняется на gfx900**: блокер — HIP runtime AMD, а не
  llama.cpp/сборка (см. `docs/08-final-report.md` §2, §5).
* Этап 1 ТЗ (rocBLAS/Tensile под gfx900) **не исполнен**: пайплайн готов и
  документирован, но проверить его нечем — runtime не принимает gfx900 (`docs/07`).
* Критерий «PPL ≤0.1 % от CPU-FP16» не подтверждён: измерено 0.31 % на одной и той же
  квантованной модели; абсолютный FP16-эталон не снимался.
* Стенд аппаратно нестабилен под длительной нагрузкой (MCE/Kernel-Power 41 29.12);
  частота GPU/HBM2 не измерялась (нет прав администратора) — профиль из ТЗ.
* Замеры итерации 2 выполнены с `-t 2` (нагрузка/стабильность), поэтому tg128
  ниже цифр итерации 1 (`-t 4`) на 4–6 %; pp воспроизводится.
