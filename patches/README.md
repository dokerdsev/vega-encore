# Патчи

## 0001-hip-gfx900-diagnostics.patch

Единственный патч, который имеет смысл на текущем стеке: **диагностика случая
«HIP runtime не даёт устройство»**. Сейчас llama.cpp в этой ситуации молча уходит на
CPU (именно это наблюдается с официальной ROCm-сборкой на gfx900), а пользователь не
понимает, почему `-ngl 99` не даёт ускорения.

Патч трогает одно место — `ggml_cuda_init()` в `ggml/src/ggml-cuda/ggml-cuda.cu`
(+18 строк относительно `v1.2.0`, только под `#if defined(GGML_USE_HIP)`) и закрывает
**оба** режима отказа HIP runtime, наблюдаемых на gfx900/Windows:

| Режим отказа | Что делает патч | Пример на стенде |
|---|---|---|
| `hipGetDeviceCount()` вернул ошибку (7.1.1: код 100 «no ROCm-capable device») | в существующую `ERROR`-запись инициализации вклеивается условная подсказка «…; if this is a gfx900 (RX Vega 56/64), Windows HIP SDK 7.x does not support it -- use Vulkan or HIP on Linux» | `llama-cli --list-devices` печатает подсказку и `(none)` (exit 0) |
| `hipGetDeviceCount()` вернул успех, но устройств 0 | добавляется `WARN` «HIP runtime reported 0 devices… does not support gfx900; use the Vulkan backend instead» | печатается при любом runtime, отдающем 0 без ошибки |

Формулировка условная («if this is a gfx900»), потому что в error-ветку попадает любая
ошибка счёта устройств (нет драйвера, неподдерживаемая GPU, …) — подсказка не должна
уводить по ложному следу.

Почему подсказка вклеена в ту же `ERROR`-запись, а не отдельным `WARN` (выяснено
экспериментально, 6 прогонов): обработчик `--list-devices` (`common/arg.cpp:2735-2737`)
перечисляет устройства и сразу `exit(0)`, а логгер llama-common асинхронный
(`common/log.cpp`; в исходниках прямо написано, что записи могут теряться перед
выходом) — вторая, отдельно поставленная в очередь запись не успевает сброситься.
Поэтому подсказка — часть одной `ERROR`-записи, и она видна гарантированно.
Про обрезку записей по 256 символов в первой версии комментария было написано
**ошибочно** (логгер расширяет буфер); независимое ревью это поймало, формулировка
исправлена. Подробности — `docs/06-hip-build.md` §4.5, §7.1, `docs/09-review.md` H3.

### Проверка

Патч применён к тегу `v1.2.0` и собран в реальную HIP-сборку под gfx900:
`N:\vega-hip\build\hip\bin\ggml-hip.dll` (127.58 MB, device-код gfx900).

```powershell
# 1) применимость к чистому v1.2.0 (commit 7b923e6)
git -C N:\vega-hip\src\llama.cpp worktree add --detach N:\vega-hip\src\verify v1.2.0
git -C N:\vega-hip\src\verify apply --check patches\0001-hip-gfx900-diagnostics.patch
#   → exit 0, 1 file changed, 18 insertions(+)
git -C N:\vega-hip\src\llama.cpp worktree remove --force N:\vega-hip\src\verify

# 2) поведение собранного бинарника (PATH = нужный HIP runtime + его libraries_custom\bin)
#    7.2.1: краш 0xC0000005 (падение до печати) — ожидаемо, регрессия runtime
#    7.1.1: exit 0, "(none)" + подсказка про gfx900 из патча
llama-cli.exe --list-devices
```

Сырые логи: `results/hip-runtime-721-listdevices.txt`,
`results/hip-runtime-711-listdevices.txt`; полная сборка —
`results/hip-build.txt`, `docs/06-hip-build.md`.

### Замечание о сборке, а не о коде

Часть «патчей под gfx900» не нужна самому llama.cpp, но нужна **сборочной
конфигурации** (в upstream-коде это не исправлено, поэтому живёт в
`scripts/build-hip-artifacts.ps1`, а не в patch-файле):

1. `GGML_HIP` на WIN32 принудительно ставит `CXX_IS_HIPCC=TRUE` и **не прокидывает**
   `GPU_TARGETS` в `CMAKE_HIP_ARCHITECTURES` → без явного `--offload-arch=gfx900`
   `hipcc` молча собирает device-код под **gfx906**;
2. `hipcc.exe` на Windows ломает экранированные кавычки в `-D`-макросах
   (`GGML_CUDA_FA_QUANTS="…"`) → лечение: `CMAKE_CXX_COMPILER=clang++.exe --hip-path=<core>`
   (и это в разы быстрее);
3. CMake 4.4 запрещает смешивать MSVC (C) и Clang (C++/HIP);
4. в wheel-раскладке ROCm `HIP_PLATFORM` не определяется (`hip-config.cmake` ждёт
   `hipconfig --platform`, а в распаковке переменная не выставлена) → лечится
   `$env:HIP_PLATFORM='amd'`;
5. три wheel-префикса (`_rocm_sdk_core`/`_devel`/`_libraries_custom`) не совпадают с
   ожиданиями `hip-targets.cmake`/`hipblas-targets.cmake` → хардлинки (без прав
   администратора).

Подробный разбор с ошибками и логами — `docs/06-hip-build.md` §4.

## Почему больше патчей нет

ТЗ предполагает переписать ядра под gfx900 (half2-распаковка, LDS-тайлы, wave64,
MMQ/MMVQ для Q5_K_M и IQ1_*). В llama.cpp v1.2.0 это **уже сделано upstream**:

* `GGML_CUDA_CC_VEGA` и физический wave64 — `common.cuh:64,236`;
* решение «gfx900: плотные матрицы — dequant + hipBLAS, MMQ только для MoE» —
  `mmq.cu:525-530`;
* GCN-конфигурации MMQ — `mmq-config-gcn.cuh`, `mmq-config.cuh:146`;
* GCN-параметры MMVQ — `mmvq.cu:105,126,157,538`;
* dequantize IQ1_S/IQ1_M — `convert.cu:228-238,390-405,567-570`;
* GCN-ветка FlashAttention — `fattn.cu:304`.

Подробная карта — `docs/02-architecture.md`.

Дублировать эти пути патчами означало бы поддерживать форк ради функциональности,
которая уже есть. Реальный блокер находится ниже уровня llama.cpp — в HIP runtime
(см. `docs/04-runtime-recheck.md`), и патчами llama.cpp он не решается.

## Что патчить, если runtime gfx900 появится

1. `GGML_HIP_NO_ROCBLAS` — сборка без `rocblas`/`hipblas` для случая, когда в
   HIP SDK нет gfx900-Tensile-ядер. Проверено на v1.2.0: такой опции в upstream нет
   (0 совпадений по `GGML_HIP_NO_ROCBLAS`), а `ggml/src/ggml-hip/CMakeLists.txt:46-48`
   жёстко требует `find_package(hip/hipblas/rocblas REQUIRED)` и линкует
   `roc::rocblas roc::hipblas` (строка 140). Отсутствие gfx900-ядер в поставке
   подтверждено измерением: см. `docs/07-rocblas-gfx900.md` §2.
2. Проверка бюджета WDDM (`D3DKMTQueryVideoMemoryInfo`) перед де-квантом в FP16.
3. Настраиваемый порог `ubatch` для выбора MMQ/hipBLAS вместо жёсткой эвристики.
