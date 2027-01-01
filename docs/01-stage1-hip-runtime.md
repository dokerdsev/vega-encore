# 01 — Этап 1: HIP runtime / rocBLAS на gfx900 под Windows

## 1. Что сделано

1. HIP SDK установлен **портативно, без прав администратора**: wheels
   `rocm_sdk_core` / `rocm_sdk_devel` / `rocm_sdk_libraries_custom` (ROCm 7.2.1,
   `repo.radeon.com/rocm/windows/rocm-rel-7.2.1/`) распакованы в
   `N:\vega-hip\rocm-7.2.1\`. Это даёт `hipcc`, `clang` 22, HIP runtime
   (`amdhip64_7.dll`), заголовки, `rocblas`/`hipblas` (в libraries_custom).
2. Проверена компиляция под gfx900 (см. п. 3).
3. Проверен запуск HIP runtime на RX Vega 56 (см. п. 2).

## 2. Главный результат: HIP runtime не инициализируется на gfx900

| Проверка | Результат |
|---|---|
| `hipInfo.exe` (из SDK) | падение, `0xC0000005`, модуль `amdhip64_7.dll`, смещение `0x4cddc1` |
| Python `ctypes`: `hipGetDeviceCount` | падение, `0xC0000005`, чтение адреса `0x8660` |
| Собственный бинарник: `hipInit`/`hipGetDeviceCount` | падение, `0xC0000005` |
| `hipconfig --version` | OK: `7.2.53211-158bd99533` (runtime не грузится, только утилита) |

Собственный бинарник собран здесь же: `t.hip` с ядром для gfx900 скомпилирован
`clang++ 22` (`--offload-arch=gfx900`, `--rocm-device-lib-path=...`), слинкован с
`amdhip64.lib`. То есть **проблема не в llama.cpp и не в коде пользователя**, а в
самом HIP runtime: падение происходит на первом же обращении к API.

Доказательства из журнала событий Windows:

```
Имя сбойного приложения: hipInfo.exe
Имя сбойного модуля: amdhip64_7.dll, версия 10.0.3581.0
Код исключения: 0xc0000005
Смещение ошибки: 0x00000000004cddc1
```

## 3. Компиляция под gfx900 работает

```
clang++ -x hip --offload-arch=gfx900 --rocm-device-lib-path=<sdk>\lib\llvm\amdgcn\bitcode \
        -c t.hip -o t.o -I<sdk>\include     → exit 0, t.o = 14 649 байт
```

`llvm-objdump` подтверждает код gfx900. Значит цепочка «clang → gfx900 code object»
исправна, и ТЗ в части «нужен clang из HIP SDK» выполнимо.

Дополнительно проверена компиляция **реальных ядер llama.cpp** под gfx900
(заголовки hipBLAS/rocBLAS берутся из `_rocm_sdk_devel\include`):

| Файл | Результат |
|---|---|
| `ggml/src/ggml-cuda/convert.cu` (dequantize, включая IQ1_S/IQ1_M) | exit 0, `convert_gfx900.o` = 489 036 байт |
| `ggml/src/ggml-cuda/mmvq.cu` (MMVQ, GCN-параметры) | exit 0, `mmvq_gfx900.o` = 4 963 656 байт |

Предупреждения — только `-Wignored-attributes` на `__declspec(dllimport)` в
`hipblas.h` и C++17-extension при отсутствии `-std=c++17`; ошибок нет. То есть
**исходники llama.cpp под gfx900 собираются**, блокирует только runtime.

## 4. Почему runtime падает: gfx900 не поддержан в HIP SDK для Windows

Проверена официальная документация AMD (срезы репозитория `ROCm/rocm-install-on-windows`):

| Срез документации | gfx900 в списке | gfx906 |
|---|---|---|
| 2024-02 (HIP SDK 5.x) | нет | есть |
| 2025-03 | нет | есть |
| 2025-09 (HIP SDK 6.4.x) | нет | есть (позже — ❌) |
| 2026-07 (HIP SDK 7.2) | **нет** | ❌ Unsupported |

То есть **Vega 10 (gfx900) не входила в список поддерживаемых GPU HIP SDK для
Windows ни в одной публичной версии**. Ближайшая поддерживаемая GCN — gfx906
(Radeon VII), и она уже помечена как неподдерживаемая.

Дополнительно: в актуальном индексе wheel-пакетов ROCm (`stable.repo.amd.com/rocm/whl-next/`)
есть device-пакеты `rocm-sdk-device-gfx908 ... gfx950, gfx1010 ... gfx1250`, но
**нет `gfx900` и `gfx906`**. Мульти-арх сборка ROCm 10.x физически не содержит
gfx900.

## 5. rocBLAS: gfx900-ядер нет

Проверен состав `rocblas.dll` из `rocm_sdk_libraries_custom-7.2.1`:
`bin\rocblas\library\` содержит Tensile-ядра только для

```
gfx1100, gfx1101, gfx1102, gfx1150, gfx1151, gfx1200, gfx1201
```

Файлов `*gfx900*` — **0**, `*gfx906*` — **0**. То есть даже если бы runtime
запустился, `rocblas_hgemm` на gfx900 не нашёл бы ни одного ядра и упал бы (или
ушёл в fallback). Это подтверждает вторую часть ТЗ: rocBLAS/Tensile для gfx900
пришлось бы собирать отдельно.

## 6. Что это значит для ТЗ

ТЗ исходит из того, что «ROCm 7.14 + Adrenalin 26.6.4» дадут рабочий HIP на Windows
для gfx900, а проблема только в отсутствии Tensile-ядер gfx900 в rocBLAS. Факты на
этой машине показывают другое:

1. HIP runtime падает **до** любой работы с rocBLAS (на `hipInit`), поэтому собрать
   «rocblas.dll + TensileLibrary под gfx900» недостаточно — исполняться это не будет.
2. gfx900 отсутствует в матрице поддержки Windows HIP SDK и в device-пакетах ROCm.

Следствие: **нативный HIP-бэкенд llama.cpp на RX Vega 56 под Windows в текущей
экосистеме AMD не запускается**. Это ограничение вендора, а не дефект llama.cpp
(в самом llama.cpp поддержка gfx900 есть: `GGML_CUDA_CC_VEGA`, GCN-ветки в
`mmq-config.cuh`/`mmvq.cu`, решение «для gfx900 плотные матрицы — dequant + hipBLAS»
уже реализовано в `mmq.cu`).

## 7. Что проверяется дальше

1. Официальная сборка `llama-b13805-bin-win-rocm-10.0-x64.zip` — Baseline 1:
   ожидается либо тот же crash runtime, либо отказ «no device».
2. Baseline 2 (Vulkan) — снимаются реальные цифры pp512/tg128.
3. Проверка наличия gfx900-ядер в `rocblas.dll` из libraries_custom (для полноты
   отчёта): даже при их наличии runtime-блокер остаётся.
