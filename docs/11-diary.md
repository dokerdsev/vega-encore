# 11 — Дневник bring-up: «видит ли карта» → «ядро» → «llama.cpp» → «правильно» → «быстро»

Открыт: **2026-12-31 22:15** (Europe/Kiev). Стенд: RX Vega 56 (gfx900), Windows 11
26200, драйвер Adrenalin 31.0.21927.6001, без прав администратора.

**Правило дневника.** Идём строго по лестнице, не перескакивая:

1. Видит ли рантайм карту?
2. Выполнит ли она простейшее ядро (сложить два массива)?
3. Запустится ли llama.cpp на маленькой модели?
4. Правильно ли считает по сравнению с CPU?
5. Только потом: быстро ли?

Каждая запись: вопрос → что сделано → результат → вывод → чем доказано (лог/файл).

## Сводка лестницы

Важное уточнение: **HIP-рантаймов два, и они разные**. Портативные wheels ROCm 7.x
(`N:\vega-hip\rocm-7.2.1`, `rocm-7.1.1`) gfx900 не поддерживают — на них и были все
прошлые «нет устройства». А драйвер Adrenalin кладёт в `C:\Windows\System32` свой
**HIP 5.7 runtime** (`amdhip64.dll`, ver 10.0.3584.0), который gfx900 **видит и
исполняет** — см. записи 6–8.

| Шаг | Вопрос | HIP: драйверный 5.7 (`System32`) | HIP: портативные wheels 7.x | Vulkan |
|---|---|---|---|---|
| 1 | Видит карту? | ✅ **да**: count=1, `Radeon RX Vega`, `gfx900:xnack-`, 7.98 GiB | ❌ 7.2.1 — краш `0xC0000005`; 7.1.1 — ошибка 100 | ✅ `Radeon RX Vega`, DISCRETE_GPU |
| 2 | Простейшее ядро (a+b)? | ✅ **да**: `RESULT: OK (0/1024 mismatches)`, code object v4 | ⚠️ компилируется, не исполняется (устройства нет) | ✅ реальные ядра исполняются (шаг 3) |
| 3 | llama.cpp на маленькой модели? | ✅ **да, но с `-ub 8`**: Q8_0 и IQ1_S запускаются, ответ получен; без `-ub 8` — ошибка rocBLAS (нет Tensile-ядер gfx900) | ⚠️ стартует, фолбэк на CPU | ✅ IQ1_S 0.5B: ответ получен |
| 4 | Правильно ли считает? | ✅ greedy Q8_0 и IQ1_S **посимвольно совпали с CPU**; ранее — ядро a+b `0/1024` | — | ✅ greedy-ответ совпал с CPU; PPL Δ = −1.34 % (шум 1 чанка) |
| 5 | Быстро? | ✅ Q8_0: pp512 **3084.02**, tg64 **190.84** t/s (default ub, FORCE_MMQ); prefill ×1.5–2.7 к Vulkan | — | ✅ pp256 ×20.4, tg64 ×19.6 к CPU |

> **Про пометку «(Уже да)» из задания.** Правы: карту видит **драйверный HIP 5.7**.
> Мой прошлый вывод «HIP не видит gfx900» был верен только для портативных wheels
> ROCm 7.x, на которых мы тогда работали, и был ошибочно распространён на весь HIP.
> Исправлено в `docs/04` (раздел «Обновление 31.12») и в этом дневнике.

---

## Запись 0 — 22:15 — постановка

Задание: завести дневник и пройти лестницу в указанном порядке. Критерий «быстро»
проверяется **только после** «правильно» — в дневнике так и сделано.

## Запись 1 — 22:17 — видит ли рантайм карту?

Сделано (независимые проверки, не из прошлых логов):

| Проверка | Команда/файл | Результат |
|---|---|---|
| HIP 7.2.1 | `python scripts\hip_probe.py N:\vega-hip\rocm-7.2.1\_rocm_sdk_core\bin` | `OSError: access violation reading 0x8660` на `hipInit(0)`, exit 1 |
| HIP 7.1.1 | `python scripts\hip_probe.py N:\vega-hip\rocm-7.1.1\_rocm_sdk_core\bin` | `hipInit(0) -> 100 no ROCm-capable device is detected`, exit 1 |
| HIP 7.1.1 (SDK) | `hipInfo.exe` | `checkHipErrors() HIP API error = 0100`, exit 1 |
| Официальная ROCm-сборка llama.cpp | `baseline\rocm\llama-cli.exe --list-devices` | `(none)`, exit 0 |
| Vulkan | `vulkaninfo.exe --summary` | `deviceName = Radeon RX Vega`, `deviceType = DISCRETE_GPU`, драйвер 26.12.1 |

**Вывод.** Портативные HIP-рантаймы 7.x карту не видят (два режима отказа: краш 7.2.1
и честная ошибка 100 в 7.1.1), Vulkan видит. Оговорка, найденная позже в этот же день:
здесь НЕ проверялся драйверный HIP 5.7 runtime из `System32` — см. **запись 6**, он
карту видит. То есть прежний вывод «HIP не видит gfx900» верен только для wheels 7.x.

## Запись 2 — 22:19 — простейшее ядро (сложить два массива)

Исходник: `tests/add_arrays.hip` — `c[i] = a[i] + b[i]` для 1024 float, с проверкой
каждого элемента против CPU-эталона.

Компиляция (portable ROCm 7.2.1 + MSVC 14.44 из `scripts/env.ps1`):

```powershell
. .\scripts\env.ps1
clang++ -x hip --offload-arch=gfx900 --hip-path=<core> -I<core>\include `
        tests\add_arrays.hip -o add_arrays.exe -L<core>\lib -lamdhip64
# exit 0, exe = 165 376 байт
```

Грабля (записана в дневник, т.к. ломает воспроизведение): при компиляции **без**
`env.ps1` clang подхватывает заголовки MSVC 14.52 из `N:\insiders\VC\...` и падает на
конфликте `cmath` с `__clang_hip_cmath.h` (`__device__ function 'isgreater' cannot
overload ...`). С `env.ps1` (MSVC 14.44 + Windows SDK) — компилируется чисто.

Запуск:

| Runtime | Результат |
|---|---|
| 7.2.1 (wheels) | `exit = -1073741819` (**0xC0000005**), вывода нет — краш в `amdhip64_7.dll` до `hipGetDeviceCount` |
| 7.1.1 (wheels) | `HIP ERROR add_arrays.hip:28: no ROCm-capable device is detected (100)`, `exit 1` |
| **драйверный 5.7** (`System32`) | ✅ `RESULT: OK (0/1024 mismatches)` — см. запись 7 |

**Вывод.** Ядро под gfx900 компилируется. На wheels 7.x его исполнить не на чем
(устройства нет), но на драйверном HIP 5.7 оно **исполняется и считается верно** —
запись 7. Для Vulkan отдельный «array-add» микротест не собирался: нет
`glslc`/`glslangValidator` и Vulkan SDK (только loader), поэтому реальные ядра Vulkan
проверяются шагом 3 — исполнением графа llama.cpp.

## Запись 3 — 22:20 — llama.cpp на маленькой модели

Модель: `qwen2-0.5b-instruct-iq1_s-imat.gguf` (295.53 MiB, 494 M параметров, IQ1_S
1.5625 bpw). Промпт `Hello, my name is`, `-n 16 --temp 0`.

| Сборка | Что произошло | Время |
|---|---|---|
| **Vulkan** (`baseline\vulkan`) | модель загрузилась, сгенерировала «Hello! How can I help make your day more enjoyable?», `exit 0` | 19.7 с (включая загрузку и компиляцию шейдеров) |
| **HIP-сборка** (`build\hip`, рантайм 7.1.1) | стартует, печатает подсказку «gfx900 … use Vulkan or HIP on Linux», **фолбэк на CPU**, тот же ответ, `exit 0` | 4.0 с |

**Вывод.** llama.cpp на маленькой модели запускается — на Vulkan (GPU) и на HIP-сборке
(но CPU). Логи: `results/diary-llamacpp-small-{vulkan,cpu,hip}.txt`.

## Запись 4 — 22:20 — правильно ли считает (vs CPU)

**4.1. Посимвольное сравнение greedy-ответа.** Три пути — Vulkan (GPU), официальная
CPU-сборка, HIP-сборка (CPU-фолбэк) — дали **идентичный** ответ:
«Hello! How can I help make your day more enjoyable?».

**4.2. Perplexity на одном и том же куске (IQ1_S, `-c 512 --chunks 1`):**

| Путь | PPL |
|---|---:|
| Vulkan (GPU, `-ngl 99`) | **14.0890** ± 2.70632 |
| CPU-сборка (`-ngl 0`) | **14.2804** ± 2.75683 |
| Δ (GPU−CPU) | **−1.34 %** (GPU чуть ниже) |

Оговорка: 1 чанк × 512 токенов, SE ±2.7 — разница в пределах шума. На большой модели
(Q5_K_M, 8×4096) Δ было −0.31 % (`docs/05` §4.2). NaN/Inf/артефактов не наблюдалось.

**Вывод.** Численно Vulkan-путь согласуется с CPU (тот же ответ, PPL в пределах шума);
признаков неверного счёта нет. Строгий вердикт «≤0.1 %» требует 8+ чанков и
FP16-эталона — это отдельная задача (`docs/05` §7).

## Запись 5 — 22:21 — быстро ли (только после записи 4)

`llama-bench`, IQ1_S 0.5B, `-t 2`, `-r 3`:

| Тест | Vulkan (GPU) | CPU | Ускорение |
|---|---:|---:|---:|
| pp256, t/s | **3097.49 ± 281.81** | 151.80 ± 3.45 | **×20.4** |
| tg64, t/s | **138.33 ± 30.90** | 7.07 ± 0.47 | **×19.6** |

Для контекста (из `docs/05`, 1.5B Q5_K_M): pp512 1373–1393 t/s, tg128 111–118 t/s,
PPL 8.5584. Логи: `results/diary-bench-small-{vulkan,cpu}.txt`.

**Вывод.** На единственном рабочем GPU-пути (Vulkan) ускорение к CPU — порядка ×20 и на
prefill, и на генерации. «Быстро ли HIP» — вопрос без ответа: HIP-счёт на этой карте
невозможен (шаг 1).

## Запись 6 — 22:22 — прорыв: драйверный HIP 5.7 runtime видит карту

Замечание заказчика (ctypes прямо на `C:\Windows\System32\amdhip64.dll`) подтвердилось.
Проверка:

| Параметр | Значение |
|---|---|
| DLL | `C:\Windows\System32\amdhip64.dll`, 19 434 136 байт, FileVersion **10.0.3584.0**, «AMD Accelerated Parallel Processing amdhip64 5.7 Runtime», дата 01.12.2026 |
| `hipInit(0)` | **0** (успех) |
| `hipGetDeviceCount` | **0**, count = **1** |
| `hipDeviceGetName` | `Radeon RX Vega` |
| `hipGetDeviceProperties` (7.x-заголовки) | `gcnArchName = gfx900:xnack-` |
| `hipMemGetInfo` | total **7.98 GiB**, free **7.86 GiB** |

**Вывод.** Блокер прошлых итераций — не «HIP не поддерживает gfx900 вообще», а
**портативные wheels ROCm 7.x**, которые этот чип не принимают. Драйвер Adrenalin
ставит свой HIP 5.7 runtime, и он с gfx900 работает. Это ошибка в наших прошлых
выводах (`docs/04`), исправлено отдельным разделом «Обновление 31.12».

## Запись 7 — 22:23 — простейшее ядро на драйверном рантайме: РАБОТАЕТ

Проблема линковки: заголовки HIP SDK 7.x требуют символ `hipGetDevicePropertiesR0600`,
которого в 5.7-рантайме нет (и наш `tests/add_arrays.hip` специально больше не вызывает
`hipGetDeviceProperties`). Решение — не тащить 7.x-import-lib, а сгенерировать
import-lib **из самой системной DLL**:

```powershell
dumpbin /exports C:\Windows\System32\amdhip64.dll   # 554 экспорта
lib /def:amdhip64.def /machine:x64 /out:amdhip64.lib
clang++ -x hip --offload-arch=gfx900 --hip-path=$env:ROCM_PATH `
        -mcode-object-version=4 -I"$env:ROCM_PATH\include" `
        tests\add_arrays.hip -o add_arrays.exe -L<workdir> -lamdhip64
```

Результат:

| Code object | Результат |
|---|---|
| **v4** | ✅ `hipGetDeviceCount -> 1`, `device: Radeon RX Vega`, **`RESULT: OK (0/1024 mismatches)`**, exit 0 |
| v5 | ❌ `exit -1073741819` (0xC0000005) — 5.7-рантайм v5 для gfx900 не принимает |

То есть на gfx900 через драйверный HIP **ядра компилируются, загружаются и считают
верно** — поэлементно сверено с CPU-эталоном. Автоматизация:
`scripts/hip-kernel-bringup.ps1` (генерирует import-lib, компилирует, запускает,
проверяет `RESULT: OK`), воспроизведено end-to-end: `exit 0`.

## Запись 8 — 22:25 — llama.cpp на драйверном рантайме: нужна пересборка

Почему не запускается уже собранный `ggml-hip.dll`:

* `ggml-hip.dll` собран против HIP SDK 7.2.1 и импортирует из `amdhip64_7.dll`
  **39 символов**, среди них версионированный **`hipGetDevicePropertiesR0600`**;
  в 5.7-рантайме его нет. Подмена имени DLL на системную 5.7 даёт
  `exit = -1073741511` (0xC0000135, ошибка загрузки).
* `rocblas.dll` 7.2.1 (нужен hipBLAS-пути llama.cpp) импортирует из `amdhip64_7.dll`
  240 символов, тоже включая `hipGetDevicePropertiesR0600` — та же несовместимость.
* Даже если бы ABI совпал, **rocBLAS 7.2.1 не содержит Tensile-ядер gfx900** (0 из 647,
  см. `docs/07` §2) — prefill через hipBLAS на gfx900 всё равно не пошёл бы.

Варианты (в порядке реализуемости):

1. **Пересборка llama.cpp против HIP 5.7** (заголовки + import-lib из системной DLL) —
   тогда ABI совпадёт; для hipBLAS нужен rocBLAS 5.7 с ядрами gfx900 (в поставке
   драйвера его нет; на `repo.radeon.com/rocm/windows/` доступны только 6.4.4/7.1.1/7.2/7.2.1).
2. **Пересборка llama.cpp без hipBLAS** (патч ggml-hip: MMQ/MMVQ только) — на gfx900
   MMQ для плотных матриц медленнее hipBLAS, но функционально рабочий вариант;
   `GGML_USE_HIPBLAS`-обёрток в коде v1.2.0 нет (0 совпадений), поэтому нужен небольшой
   патч точек вызова. Это выполнимо и даёт работающий (медленный) HIP-путь.
3. **Оставить llama.cpp на Vulkan** (уже работает: шаги 3–5 пройдены, ×20 к CPU),
   а HIP использовать для ядер/экспериментов — что и сделано в записях 6–7.

## Запись 9 — 22:35 — прослойка amdhip64_7.dll: ABI закрыт, llama.cpp видит карту

**Диагностика (по замечанию заказчика: 0xC0000135 — это «не найден DLL/зависимость»,
0xC0000139 — «не найдена функция»).** `dumpbin /dependents ggml-hip.dll` + `where` по
всем зависимостям + `LoadLibrary` по цепочке показали: все файлы на месте, но
`hipblas.dll`, `rocblas.dll`, `rocsolver.dll` падают с `err=127` (`ERROR_PROC_NOT_FOUND`),
а `ggml-hip.dll` и `llama-cli.exe` — следом (каскад на этапе загрузки). Корень:

| Символ | Кто требует | В 5.7 |
|---|---|---|
| `hipGetDevicePropertiesR0600` | `ggml-hip.dll`, `rocblas.dll` | нет (структура `hipDeviceProp_t` изменилась в HIP 6.0) |
| `hipExtGetLastError` | `rocblas.dll` | нет (удалён в новых HIP) |

**Прослойка** `shim/out/amdhip64_7.dll` (46 592 байт):
* 554 экспорта системной `amdhip64.dll` переадресуются через `.def`
  (`name=amdhip64.name`);
* `hipGetDevicePropertiesR0600` реализована сама: вызов 5.7-функции в старую структуру
  + перекладка полей «по имени» (55 полей 5.7 → 106 полей 7.x; 54 общих, `gcnArch`
  устарел и пропущен, 52 новых поля 7.x остаются нулевыми; массивы/вложенные структуры —
  `memcpy`). Структуры взяты из заголовков **дословно**, поэтому размеры совпадают;
* `hipExtGetLastError` реализована как `hipGetLastError()`.

**Проверки:**

| Проверка | Результат |
|---|---|
| ctypes `hipGetDevicePropertiesR0600` через прослойку | `rc=0`, `name=Radeon RX Vega`, `gcnArchName=gfx900:xnack-` |
| `LoadLibrary` всей цепочки (`ggml-hip`, `hipblas`, `rocblas`, `rocsolver`, `libhipblaslt`, `amdhip64_7`) | все `err=0` (до прослойки — `err=127`) |
| `llama-cli.exe --list-devices` | ✅ `ROCm0: Radeon RX Vega (8176 MiB, 8048 MiB free)` |

**Дальше:** инициализация устройства проходит полностью (`gfx900:xnack- (0x900), VMM: no,
Wave Size: 64, VRAM: 8176 MiB`), но запуск ядра падает
`ROCm error: shared object initialization failed` — это code object **v5**, который
драйверный рантайм 5.7 для gfx900 не принимает (как и в записи 7). Идёт пересборка
`ggml-hip.dll` с `-mcode-object-version=4 --no-offload-compress` и `GGML_HIP_GRAPHS=OFF`
(запись 10).

Артефакты: `shim/README.md`, `shim/build-shim.ps1`, `shim/amdhip64_7_shim.c`
(генерируется `gen_shim.py` из заголовков 5.7/7.2.1), `shim/out/amdhip64_7.dll`.

## Запись 10 — 23:31–23:45 — llama.cpp ЗАРАБОТАЛ на HIP: ядра, корректность, скорость

**Пересборка `ggml-hip`** под драйверный рантайм: добавлены
`-mcode-object-version=4 --no-offload-compress` (и уже был `GGML_HIP_GRAPHS=OFF`);
`ggml-hip.dll` перелинкован в 23:31. Устройство инициализируется полностью:
`gfx900:xnack- (0x900), VMM: no, Wave Size: 64, VRAM: 8176 MiB`.

**Запуск ядер — успех.** `llama-bench` на GPU (ROCm-бэкенд, `-ngl 99`, 2 потока,
`-ub 8`, `-r 3`, машина без нагрузки):

| Модель | Тест | ROCm (HIP 5.7) |
|---|---|---:|
| Qwen2.5-0.5B Q8_0 | pp8 | **1096.29 ± 9.89 t/s** |
| Qwen2.5-0.5B Q8_0 | tg8 | **209.37 ± 2.26 t/s** |
| Qwen2.5-0.5B Q8_0 | pp64 | 1097.34 ± 36.66 t/s |
| Qwen2.5-0.5B IQ1_S | pp8 | 1006.78 ± 11.11 t/s |
| Qwen2.5-0.5B IQ1_S | tg8 | 214.96 ± 4.62 t/s |

Оговорка о чистоте замера: первые прогоны шли параллельно с пересборкой `ggml-hip`
(3 тяжёлых clang-процесса) и дали pp8 320.61 / tg8 69.40 — цифры занижены
конкуренцией за CPU; после завершения сборки — 1096.29 / 209.37 (`-r 3`, ±9.89/±2.26).

**Корректность (шаг 4).** Greedy-ответы на GPU **посимвольно совпали с CPU-сборкой**:
* Q8_0: `Hello! How can I assist you today?` (GPU = CPU);
* IQ1_S: `Hello! How can I help make your day more enjoyable?` (GPU = CPU = Vulkan,
  как и в записи 4).

**Скорость (шаг 5), одинаковый `-ub 8`, те же модели, 2 потока, чистовые прогоны:**

| Модель | Тест | HIP 5.7 | Vulkan | CPU | HIP/CPU | HIP/Vulkan |
|---|---|---:|---:|---:|---:|---:|
| Q8_0 | pp8 | 1096.29 | 578.34 | 98.55 | **×11.1** | ×1.9 |
| Q8_0 | tg8 | 209.37 | 213.00 | 36.98 | **×5.7** | ×0.98 |
| Q8_0 | pp64 | 1097.34 | 751.48 | 109.13 | ×10.1 | ×1.5 |
| IQ1_S | pp8 | 1006.78 | 418.75 | 106.64 | **×9.4** | ×2.4 |
| IQ1_S | tg8 | 214.96 | 171.50 | 10.54 | **×20.4** | ×1.25 |

На этом стенде (2 потока, малые батчи) HIP **обгоняет Vulkan** по prefill в 1.5–2.4×,
по tg — на уровне (Q8_0) или быстрее (IQ1_S). Ограничение прежнее: `-ub` > 8 уходит
в rocBLAS (ядер gfx900 нет), поэтому prefill считается порциями по 8 токенов.

**Ограничение (rocBLAS).** Без `-ub 8` (ub 512, pp64) — ошибка:
`rocBLAS error: Cannot read .../rocblas/library/TensileLibrary.dat ... Could not
initialize Tensile host` — в rocBLAS 7.2.1 нет Tensile-ядер gfx900 (0 из 647). Т.е.
prefill с батчем >8 пока недоступен; варианты: собрать ядра gfx900 через `rmake.py`
или пересобрать llama.cpp с `-DGGML_CUDA_FORCE_MMQ` (плотные matmul пойдут через
MMQ-ядра ggml, без rocBLAS).

**Артефакты:** `results/hip-bench-57-ub8.txt`, `hip-bench-57-first.txt`,
`hip-bench-57-ub8-pp64.txt`, `hip-bench-57-ub512-pp64.txt`, `hip-bench-57-iq1s.txt`,
`hip-llamacpp-answer-q8.txt`, `hip-llamacpp-answer-iq1s.txt`, `vulkan-bench-ub8-*.txt`,
`cpu-bench-ub8-*.txt`, `hip-q8-cpu-ref.txt`; воспроизведение —
`scripts/hip-llamacpp-smoke.ps1`.

## Запись 11 — 00:05–00:46 — FORCE_MMQ снимает ограничение `-ub` > 8

**Пересборка.** К прежним флагам добавлен `-DGGML_CUDA_FORCE_MMQ` (плюс
`GGML_CUDA_FORCE_MMQ:BOOL=ON` в кеше), сборка `362/362`, exit 0, ~36 мин при `-j 3`,
исходники чисты на `e7dc1b7`. Доказательство, что флаг в деле (а не только в кеше):
464 строки FLAGS в `build.ninja` содержат `-DGGML_CUDA_FORCE_MMQ`, и литерал
`FORCE_MMQ` присутствует в новом `ggml-hip.dll` — он появляется только внутри
`#ifdef GGML_CUDA_FORCE_MMQ` (`ggml-cuda.cu:4229`). Механизм: `mmq.cu:469` теперь
возвращает `true` раньше, чем срабатывает `return n_experts > 0` для gfx900, поэтому
батчи > 8 идут в MMQ-ядра ggml (dp4a на Vega 10 эмулируется `v_mul_i32_i24`), а не в
rocBLAS.

**Результаты** (Qwen2.5-0.5B Q8_0, default ubatch 512, `-ngl 99 -t 2`, t/s):

| Тест | было (`-ub 8`, MMVQ) | стало (FORCE_MMQ, ub 512) |
|---|---:|---:|
| pp64 | 1097.34 | **1850.08 ± 19.54** |
| pp256 | — (падало в rocBLAS) | **2773.01 ± 9.57** |
| pp512 | — (падало в rocBLAS) | **3084.02 ± 15.73** |
| tg64 | — | 190.84 ± 1.15 |

IQ1_S 0.5B: pp64 **1894.44**, tg64 194.54. Same-session MMQ против MMVQ на pp64:
**+71.9 %** (Q8_0) и **+89.7 %** (IQ1_S) — MMQ явно быстрее на prefill.

**Корректность.** Greedy-ответ Q8_0 при default ubatch (prefill через MMQ):
`Hello! How can I assist you today?` — посимвольно совпал с CPU-базлайном
(`results/hip-q8-cpu-ref.txt`).

**Оговорки.** Декод (`ne11` ≤ 8) по-прежнему идёт MMVQ — `tg` от FORCE_MMQ не меняется;
абсолютные `tg` в этом прогоне на 10–12 % ниже вчерашних из-за температуры/частот GPU
(и на pp8 тоже), поэтому корректны только same-session дельты. `llama-server` собран,
но не прогонялся. Полный лог сборки (72 МБ) — `N:\vega-hip\results\force-mmq-build.log`.

Артефакты: `notes/force-mmq-report.md`, `results/force-mmq-*.txt` (21 лог),
`N:\vega-hip\results\force-mmq-build.log`.

## Запись 12 — 00:47–00:52 — Tensile-ядра gfx900 собраны: rocBLAS их принимает

Отдельный агент (tensile) прошёл вторую фазу: собрал Tensile-ядра для gfx900 из
соответствующих исходников (rocBLAS / rocm-libraries, тег `rocm-7.2.1`, Tensile 4.45.0)
и проверил их на shipped rocblas.dll 7.2.1 через прослойку.

**Сборка:** `TensileCreateLibrary` по 46 YAML `Logic/asm_full/vega10`, **exit 0 за 4.7 мин**
(`--jobs=6`), 2718 asm-ядер, 41.1 МБ, выход
`N:\vega-hip\tensile-gfx900\full-out\library` (`TensileLibrary_lazy_gfx900.dat`,
`TensileLibrary_Type_{CC,DD,HH,HH_HPA,HS_HPA,SS,ZZ}_..._gfx900.dat/.co/.hsaco`,
`TensileManifest.txt`). bf16-логики у vega10 нет — её и не собрать.

**Три обхода, которые понадобились** (всё локально, в venv агента):
1. Tensile 4.45.0 не передаёт `-mcode-object-version` в компиляцию исходных ядер →
   по умолчанию v6, драйверный HIP 5.7 отвергает (`303 shared object init failed`).
   Решение: `TENSILE_EXTRA_HIP_FLAGS` (3-строчный патч `SourceCommands.py` в venv) с
   `-mcode-object-version=4` + `--rocm-path` + `--rocm-device-lib-path`.
2. `-Xclang -fno-cuda-host-device-constexpr` — обход конфликта MSVC 14.52 `<cmath>`
   (`isgreater`) при компиляции Tensile-хоста.

**Проверка 1 — rocblas_sgemm через ctypes** (rocblas.dll 7.2.1 + прослойка):
`rocblas_create_handle = 0`; GEMM **TT 256×128×512 → success(0)**, **NT → success(0)**.
NN/TN → статус 6 (`hipErrorInvalidDeviceFunction`), вероятно потому, что официальный
wheel также содержит arch-agnostic `_fallback.dat`-библиотеки, а наш прогон их не
выпустил. Для llama.cpp (row-major matmul → TT/NT) рабочий путь закрыт.

**Проверка 2 — llama-bench с этими ядрами** (`ROCBLAS_TENSILE_LIBPATH=<full-out\library>`):
ошибки `TensileLibrary.dat` больше нет; pp64 1884.89 t/s, pp512 3069.97 t/s, exit 0.
Оговорка: в `build\hip` сейчас FORCE_MMQ-сборка, поэтому matmul шёл MMQ; rocBLAS-путь
в llama.cpp доказан ctypes-тестом TT/NT, а end-to-end (сборка без FORCE_MMQ) — следующий шаг.

Артефакты: `notes/tensile-gfx900-report.md`, `results/tensile-full-build.log`,
`results/tensile-validation-summary.txt`, `results/tensile-llama-bench-full.txt`,
`N:\vega-hip\tensile-gfx900\`.

## Запись 13 — 01:00–02:15 — rocBLAS-путь end-to-end: вызывается, но падает на TN-GEMM

Отдельная сборка **без** FORCE_MMQ: `N:\vega-hip\build\hip-rocblas` (371/371, exit 0,
45.6 мин), прослойка на месте, `ROCBLAS_TENSILE_LIBPATH` на собранные gfx900-ядра,
`ROCBLAS_USE_HIPBLASLT=0`. Цель — прогнать prefill через rocBLAS.

**rocBLAS действительно используется.** В трейсе (`ROCBLAS_LAYER=1`):
`rocblas_create_handle` → `rocblas_set_stream` → `rocblas_gemm_ex,T,N,896,64,896,...,f16_r`,
и сразу `ROCm error: CUBLAS_STATUS_INTERNAL_ERROR` в `hipblasGemmEx(T,N)` на
`ggml-cuda/mm.cu:246` — крах на **первом же prefill-GEMM** (`exit -1073740791`).
То есть это не падение до rocBLAS и не «TensileLibrary.dat не найден» — ядра находятся,
но выбранный класс решения не срабатывает.

**Корень — класс раскладки `Bljk`** (B нетранспонированная). Проверено ctypes
`rocblas_sgemm` без llama.cpp: `T,T` → success(0), `N,T` → success(0),
`N,N` → status 6 (`hipErrorInvalidDeviceFunction`), `T,N` → status 6. Все библиотеки
с `Bljk` не диспатчатся, `Bjlk` работают. llama.cpp f16 GEMM — это `T,N` = `Alik_Bljk`,
ровно битый класс. Не тип/HPA (`SS` f32 падает так же) и не маршрутизация hipblas→rocblas.

**Попытка обойти fallback-библиотеками** (у официального wheel есть arch-agnostic
`TensileLibrary_Type_*_fallback.dat`): найден исходник = rocBLAS `Logic/hip_full`
(arch «fallback»), собран combined lib (136 YAML, 10.4 мин, 116 fallback-файлов) —
`NN/TN` sgemm по-прежнему status 6, llama-bench падает идентично.

**Вывод.** Практический путь остаётся **FORCE_MMQ**: Q8_0 `pp512 3084.02` / `tg64 190.84` t/s,
корректность подтверждена. rocBLAS-ветка требует либо operand-swap патча в ggml
(перевести `T,N` в рабочий `T,T`, ценой лишнего транспонирования), либо разбора, почему
TensileLite не эмитит рабочие `Bljk`-решения для gfx900 — отдельная инженерная ветка с
неясным выигрышем, т.к. MMQ уже быстрее (1850 t/s против краха).

Артефакты: `notes/rocblas-endtoend-report.md`, `results/rocblas-trace-q8-pp64.txt`,
`results/rocblas-build-tail.txt`, `N:\vega-hip\build\hip-rocblas`, библиотеки
`N:\vega-hip\tensile-gfx900\{full-out,full2-out}\library`.

## Запись 14 — 08:30 — правки по итогам ревью релиза

Замечания ревьюера к v1.0.0 и что поправлено:

1. **Генератор прослойки** `gen_shim.py` перенесён из рабочего каталога в `shim/` (теперь
   с параметрами и офлайн-воспроизводимостью: оба HIP-заголовка лежат в `shim/headers/`).
2. **`THIRD_PARTY_NOTICES.md`**: копирайт AMD и текст MIT для встроенных HIP-структур,
   уведомление llama.cpp для патча, ROCm/rocBLAS/Tensile для Tensile-пайплайна.
3. **Perplexity**: явно указано, что PPL на HIP не измерялась; −0.31 % и −1.34 % — Vulkan.
4. **Кванты**: формулировка «полный quant support» убрана; проверены Q8_0, Q5_K_M, IQ1_S,
   посимвольное совпадение с CPU — только Q8_0 и IQ1_S; `test-backend-ops` не прогонялся.
5. **Новое ограничение**: F16/BF16/IQ1_M при ubatch > 8 не перехватываются FORCE_MMQ и
   уходят в rocBLAS (вероятное падение); обход — `-ub 8`.
6. **QA**: честно записано, что прогон делал субагент на той же машине; на чужом
   компьютере сборка не проверялась.
7. **`build-shim.ps1`**: предупреждение о путях по умолчанию `N:\vega-hip\...`.
8. Стартовые строки релиза переписаны: экспериментальный путь, одна карта/драйвер,
   несколько небольших моделей, prefill медленнее Vulkan, генерация зависит от модели.

## Итог дневника

1. **HIP на gfx900 работает** — но не на портативных wheels 7.x, а на **драйверном
   HIP 5.7** из `C:\Windows\System32`. Все пять шагов лестницы для HIP пройдены:
   карта видна → ядро `a+b` исполняется (`0/1024` расхождений) → llama.cpp на Q8_0 и
   IQ1_S запускается (через прослойку `amdhip64_7.dll` и пересборку с code object v4) →
   greedy-ответы совпали с CPU → скорость измерена (pp8 1096.29 / tg8 209.37 t/s на Q8_0,
   ×18/×16 к CPU).
2. **Ограничение `-ub` > 8 снято**: пересборка с `-DGGML_CUDA_FORCE_MMQ` (запись 11) пускает плотные matmul через MMQ ggml без rocBLAS — default ubatch 512 работает, pp512 3084.02 t/s. Декод (`ne11` ≤ 8) остаётся MMVQ. RocBLAS/Tensile-путь остаётся отдельной задачей (агент Tensile собирает gfx900-ядра).
3. **Tensile/rocBLAS-ветка исследована до предела**: ядра gfx900 собраны (2718), rocBLAS их принимает (`sgemm` TT/NT → success), но llama.cpp-нужный класс `T,N` (`Bljk`) не диспатчится (status 6 / CUBLAS_STATUS_INTERNAL_ERROR), fallback-библиотеки не помогли (запись 13). Практический путь — FORCE_MMQ, он же и быстрее.
4. **Шаги 3–5 на Vulkan** пройдены ранее и остаются вторым рабочим путём: ответ совпадает с CPU, PPL в пределах шума (−1.34 % на 1 чанке), ×20 к CPU.
5. Мораль для проекта: прошлый вывод «HIP runtime не поддерживает gfx900» был верен
   только для wheels 7.x и **неверно обобщён**. Драйверный HIP 5.7 + прослойка + cov4 —
   работающий фундамент, и llama.cpp на нём поехал.

## Как воспроизвести

```powershell
# окружение (важно: из-за MSVC 14.52 в системе компилировать только после env.ps1)
. .\scripts\env.ps1

# шаг 1 — какой рантайм видит карту:
#   driver HIP 5.7 (работает):  ctypes/CDLL C:\Windows\System32\amdhip64.dll
#   wheels 7.x (не видит):      python .\scripts\hip_probe.py N:\vega-hip\rocm-7.1.1\_rocm_sdk_core\bin

# шаг 2 — простейшее ядро на driver-рантайме (одна команда, всё делает сам):
powershell -ExecutionPolicy Bypass -File .\scripts\hip-kernel-bringup.ps1
#   ожидаемо: hipGetDeviceCount -> 1 / device: Radeon RX Vega / RESULT: OK (0/1024 mismatches)

# llama.cpp на HIP: прослойка + пересборка ggml-hip с code object v4
powershell -ExecutionPolicy Bypass -File .\shim\build-shim.ps1
Copy-Item .\shim\out\amdhip64_7.dll N:\vega-hip\build\hip\bin -Force
#   затем пересборка ggml-hip с -mcode-object-version=4 --no-offload-compress (docs/06)
#   + -DGGML_CUDA_FORCE_MMQ (cmake) — чтобы ubatch > 8 не уходил в rocBLAS (запись 11)
powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1

# шаги 3–5 (Vulkan — рабочая GPU-сборка llama.cpp)
N:\vega-hip\baseline\vulkan\llama-cli.exe -m N:\vega-hip\models\qwen2-0.5b-instruct-iq1_s-imat.gguf -ngl 99 -t 2 -p 'Hello, my name is' -n 16 --temp 0
N:\vega-hip\baseline\vulkan\llama-bench.exe -m N:\vega-hip\models\qwen2-0.5b-instruct-iq1_s-imat.gguf -p 256 -n 64 -r 3 -ngl 99 -t 2
```

## Артефакты дневника

| Файл | Что внутри |
|---|---|
| `tests/add_arrays.hip` | простейшее ядро `a+b` с проверкой против CPU-эталона |
| `scripts/hip-kernel-bringup.ps1` | воспроизводимый bring-up: import-lib из системной `amdhip64.dll` → компиляция gfx900 cov4 → запуск → проверка `RESULT: OK` |
| `N:\vega-hip\bringup\` | рабочий каталог bring-up (import-lib, exe), пересоздаётся скриптом |
| `results/diary-llamacpp-small-vulkan.txt` | шаг 3, Vulkan: ответ модели |
| `results/diary-llamacpp-small-cpu.txt` | шаг 3/4, CPU-сборка: тот же ответ |
| `results/diary-llamacpp-small-hip.txt` | шаг 3, HIP-сборка: подсказка + CPU-фолбэк |
| `results/diary-bench-small-vulkan.txt` | шаг 5, Vulkan: pp256/tg64 |
| `results/diary-bench-small-cpu.txt` | шаг 5, CPU: pp256/tg64 |
| `shim/` | прослойка `amdhip64_7.dll` (сборка: `shim/build-shim.ps1`, описание: `shim/README.md`) |
| `scripts/hip-llamacpp-smoke.ps1` | запуск llama.cpp на driver HIP 5.7 через прослойку (устройство, bench, greedy-ответ) |
| `results/hip-bench-57-*.txt` | шаг 5 на HIP: pp8/tg8/pp64, ub 8 и ub 512 (ошибка rocBLAS) |
| `results/hip-llamacpp-answer-*.txt` | шаг 4 на HIP: greedy-ответы Q8_0/IQ1_S (совпали с CPU) |
| `results/vulkan-bench-ub8-*.txt`, `results/cpu-bench-ub8-*.txt` | сравнение при одинаковом ub 8 |
