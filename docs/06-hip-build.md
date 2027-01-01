#> **Для запуска на драйверном HIP 5.7 (System32):** собрать `ggml-hip` с `-mcode-object-version=4 --no-offload-compress` — код-объект v5 этот рантайм для gfx900 не принимает (`ROCm error: shared object initialization failed`). Плюс прослойка `amdhip64_7.dll` (см. `shim/README.md`). Дневник: `docs/11-diary.md`, записи 9–11. Для ubatch > 8 без rocBLAS — пересборка с `-DGGML_CUDA_FORCE_MMQ` (запись 11).

 06 — Сборка HIP-сборки llama.cpp под gfx900 (GGML_HIP=ON) и поведение рантайма


> **Локальный коммит:** `e7dc1b7` / `c66785f` в логах — это `7b923e6` (v1.2.0) +
> патч `patches/0001-hip-gfx900-diagnostics.patch`; в upstream такого коммита нет.

> **Обновление 31.12.2026:** здесь описан рантайм-блокер портативных wheels ROCm 7.x.
> Драйверный HIP 5.7 (`C:\Windows\System32\amdhip64.dll`) gfx900 **видит** и исполняет
> ядра (см. `docs/11-diary.md`, записи 6–8; воспроизведение —
> `scripts/hip-kernel-bringup.ps1`). Для llama.cpp на HIP остаётся пересборка под ABI 5.7
> и отсутствие rocBLAS-ядер gfx900.Документ описывает **фактически выполненную** сборку: что и как собиралось, какие
грабли пришлось обойти, что получилось, что показывают смоук-тесты на двух версиях
HIP runtime (7.2.1 и 7.1.1) и что из этого следует для ТЗ.

Дата прогона: 2026-12-30, машина `<host>` (см. `00-environment-audit.md`).
Скрипт воспроизведения: `scripts/build-hip-artifacts.ps1`.
Сырые логи: `results/hip-*.txt|log` (перечень в §9).

## 1. Итог (кратко)

| Пункт | Результат |
|---|---|
| Диагностика на ветке `vega-gfx900` | ✅ применена и доработана (коммиты `7de3b7f` + косметическая правка `e7dc1b7`; относительно `v1.2.0` — 1 файл, **+18 строк**) |
| HIP-сборка `GGML_HIP=ON`, device-код gfx900 | ✅ собрана |
| `bin\ggml-hip.dll`, `llama-cli.exe`, `llama-bench.exe`, `llama-server.exe` | ✅ все четыре на месте |
| `--offload-arch=gfx900` реально в коде | ✅ подтверждено (`compiling for gfx900` в логе, маркер `gfx900` в `ggml-hip.dll`) |
| `llama-cli --list-devices` на runtime 7.2.1 | ⛔ падение `0xC0000005` в `amdhip64_7.dll` (как и на этапе 1) |
| `llama-cli --list-devices` на runtime 7.1.1 | ✅ `exit 0`, `Available devices: (none)` + подсказка про gfx900 из патча |
| `llama-bench -ngl 99` на 7.1.1 | ✅ CPU-fallback без краша: pp32 ≈49–54 t/s, tg8 ≈15–19 t/s (разброс между прогонами; архивный `-r 3` — 54.05 ± 1.91 / 18.34 ± 1.17) |
| `llama-server` на 7.1.1 | ✅ старт, `/health` = ok, `/v1/chat/completions` → `OK` (CPU) |
| Diff сборки | ✅ `N:\vega-hip\src\llama.cpp-gfx900.diff` |

Вывод в одну строку: **патченная HIP-сборка под gfx900 собирается полностью, но
исполняться на RX Vega 56 не может — блокер находится в HIP runtime AMD, а не в
llama.cpp и не в сборке.** Подробности и подтверждения — ниже.

## 2. Что и чем собиралось

| Компонент | Версия |
|---|---|
| llama.cpp | tag `v1.2.0`, commit `7b923e60af99239b876f33c192b736623ab573cf` (официальная сборка b13368; локальная сборка сообщает `build: 7b923e6 (1)` — номер b13368 к ней не относится) |
| Ветка | `vega-gfx900` (от `v1.2.0`, локально; в upstream не коммитится) |
| HIP SDK / ROCm | 7.2.1, `hipconfig --version` = `7.2.53211-158bd99533` |
| HIP runtime DLL | `amdhip64_7.dll` 10.0.3581.0 (7.2.1) и такая же версия в 7.1.1 |
| Компилятор device/host C++ | `clang++.exe` 22.0.0git (ROCm `llvm-project`, PATCHED) + `--hip-path=<core>`; `hipcc` тоже работает, но ломает кавычки в `-D` и в разы медленнее (§4.5) |
| Компилятор C | `clang.exe` 22.0.0 (тот же LLVM из HIP SDK) |
| CMake / Ninja | 4.4.4 / 1.13.2 |
| Windows SDK | 10.0.26100.0; MSVC 14.44.35207 (для link.exe/dumpbin, cl как C-компилятор **не** используется) |
| Device target | `gfx900` (Vega 10), wave64 |
| Модель для бенча | `Qwen2.5-1.5B-Instruct-Q5_K_M.gguf` |

Собираемые цели: `llama-cli`, `llama-bench`, `llama-server` (+ их зависимости
`ggml.dll`, `ggml-base.dll`, `ggml-cpu.dll`, `ggml-hip.dll`). Тесты и примеры
отключены (`-DLLAMA_BUILD_TESTS=OFF`) — они не нужны для задачи и стоят времени.

## 3. Исходники: ветка и патч

```powershell
cd N:\vega-hip\src\llama.cpp
git branch vega-gfx900 v1.2.0
git switch vega-gfx900
git apply <repo>\vega-hip-gfx900\patches\0001-hip-gfx900-diagnostics.patch
git diff v1.2.0 --stat
#  ggml/src/ggml-cuda/ggml-cuda.cu | 19 +++++++++++++++++++
#  1 file changed, 19 insertions(+)
# затем изменения закоммичены локально на ветке: 7de3b7f и e7dc1b7
```

Патч трогает `ggml_cuda_init()` (`ggml/src/ggml-cuda/ggml-cuda.cu`) и закрывает оба
режима отказа HIP runtime под `#if defined(GGML_USE_HIP)`:
(1) error-ветка `cudaGetDeviceCount` — подсказка вклеена в ту же `ERROR`-запись
(«…; if this is a gfx900 (RX Vega 56/64): gfx900 on Windows needs the amdhip64_7.dll
shim over the driver HIP 5.7 runtime, see shim/README.md»); (2) ветка «0 устройств без ошибки» — `WARN`
«HIP runtime reported 0 devices…». В upstream не отправляется.

Diff сборки для отчёта: `N:\vega-hip\src\llama.cpp-gfx900.diff` (экспортируется
скриптом автоматически: `git diff v1.2.0..vega-gfx900`).

## 4. Пять грабель конфигурации (и как они обойдены)

Это самая полезная часть документа: без этих пяти обходов сборка либо не
конфигурируется на портативном стеке, либо молча собирает device-код не под ту
архитектуру.

### 4.1. CMake 4.4 запрещает смешивать MSVC и Clang в разных языках

Штатный `scripts/build-llama.ps1 -Backend hip` (и документация upstream для Windows)
задаёт `-DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=hipcc`. На CMake 4.4 это теперь
`FATAL_ERROR`:

```
CMake Error at Modules/Platform/Windows-Clang.cmake:187 (message):
  The current configuration mixes Clang and MSVC or some other CL compatible
  compiler tool. This is not supported. Use either Clang or MSVC as the compiler
  for all of C, C++, and/or HIP.
```

Обход: **оба** компилятора из HIP SDK —
`CMAKE_C_COMPILER=<rocm>\_rocm_sdk_core\lib\llvm\bin\clang.exe`,
`CMAKE_CXX_COMPILER=<rocm>\_rocm_sdk_core\bin\hipcc.exe`. Оба — Clang 22
(GNU-like), поэтому проверка проходит, а `link.exe` из портативного MSVC
подхватывается через PATH/`LIB`.

### 4.2. `HIP_PLATFORM` не определяется в портативном (wheel) layout

`hip-config.cmake` вызывает `hipconfig --platform`; в распакованных wheels
`hip_HIPCONFIG_EXECUTABLE` не выставлен (файл конфига собран с `if("OFF")`), процесс
не запускается, и CMake падает:

```
CMake Error at .../hip/hip-config.cmake:144 (message):
  Unexpected HIP_PLATFORM:
```

Обход: `$env:HIP_PLATFORM = 'amd'` перед конфигурацией (в `env.ps1` не задаётся,
поэтому это делает `build-hip-artifacts.ps1`).

### 4.3. Три wheels = три префикса, а CMake-конфиги ждут один

ROCm для Windows распространяется как `rocm_sdk_core` (HIP runtime:
`amdhip64.lib`, `amdhip64_7.dll`, `hipcc`, LLVM), `rocm_sdk_devel` (заголовки,
`hip-config.cmake`, `hipblas.lib`, `rocblas.lib`) и `rocm_sdk_libraries_custom`
(рантайм-библиотеки `rocblas.dll`, `hipblas.dll`, …). После распаковки это
`_rocm_sdk_core` / `_rocm_sdk_devel` / `_rocm_sdk_libraries_custom`.

Но `hip-targets.cmake` и `hipblas-targets.cmake` вычисляют префикс как
`<каталог конфига>/../../..` — то есть **`_rocm_sdk_devel`** — и ищут там:
`_rocm_sdk_devel\lib\amdhip64.lib`, `_rocm_sdk_devel\bin\amdhip64_7.dll`,
`_rocm_sdk_devel\bin\hipblas.dll`, `_rocm_sdk_devel\bin\rocblas.dll`. В wheels этих
файлов нет, поэтому:

```
CMake Error at .../hipblas/hipblas-targets.cmake:84 (message):
  The imported target "roc::hipblas" references the file
  "N:/vega-hip/rocm-7.2.1/_rocm_sdk_devel/bin/hipblas.dll" but this file does not exist.
```

Обход (без прав администратора, без копирования гигабайт): **хардлинки** (New-Item
-ItemType HardLink) внутри того же тома N: — из `_rocm_sdk_core\lib|bin` и
`_rocm_sdk_libraries_custom\bin` в `_rocm_sdk_devel\lib|bin`. Скрипт создаёт их
идемпотентно (13 ссылок: `amdhip64.lib`, `amdhip64_7.dll`, 11 DLL из custom).
Заголовки `hip/*` берутся из `_rocm_sdk_core\include` дополнительным `-I` (в
`_rocm_sdk_devel\include` есть `hipblas/`, `rocblas/`, `thrust/`, но нет
`hip/hip_runtime.h`).

### 4.4. `GPU_TARGETS` не доходит до компилятора на WIN32 → молча gfx906

В `ggml/src/ggml-hip/CMakeLists.txt:18-20` на Windows **принудительно**
`CXX_IS_HIPCC=TRUE`, поэтому ветка, которая прокидывает `GPU_TARGETS`/`AMDGPU_TARGETS`
в `CMAKE_HIP_ARCHITECTURES`, не выполняется. `hipcc` без `--offload-arch` собирает
device-код для **архитектуры по умолчанию gfx906** — сборка при этом успешна и
выглядит нормально, но к gfx900 отношения не имеет. Признак в логе:
`451 warnings generated when compiling for gfx906.`

Обход: `-DCMAKE_CXX_FLAGS="--offload-arch=gfx900 -I<core>\include"`. Параметры
`-DGPU_TARGETS=gfx900 -DAMDGPU_TARGETS=gfx900 -DCMAKE_HIP_ARCHITECTURES=gfx900` тоже
передаются (их использует `hip-config`), но решающую роль играет флаг компилятора.
Скрипт после конфигурации **проверяет** `build.ninja` на наличие
`--offload-arch=gfx900`, а после сборки — что в логе нет `compiling for gfx906`.

### 4.5. `hipcc.exe` на Windows ломает экранированные кавычки в `-D` → ошибка в `ggml-cuda.cu`

Даже с правильным `--offload-arch=gfx900` сборка падает на **одном** файле —
`ggml-cuda.cu`:

```
ggml-cuda.cu:4238:43: error: use of undeclared identifier 'q4_0'
ggml-cuda.cu:4238:43: error: use of undeclared identifier 'q8_0'
... f16, bf16, f8_e4m3 ...
```

Причина: CMake передаёт список FA-квантов как строковый макрос
`-DGGML_CUDA_FA_QUANTS=\"q4_0-q4_0,q8_0-q8_0,...\"`, а `hipcc.exe` (обёртка,
пересобирающая командную строку перед вызовом `clang++`) **съедает
экранированные кавычки**, и макрос раскрывается в `q4_0-q4_0,q8_0-q8_0,...` —
то есть в набор идентификаторов. Строка 4238 (`GGML_CUDA_FA_QUANTS` в списке
features) — единственное место, где значение используется как строка, поэтому
ошибка ровно одна.

Проверено прямым экспериментом (см. логи): один и тот же файл
`q.cu` с `printf("%s", GGML_CUDA_FA_QUANTS)`:

| Компилятор | Результат |
|---|---|
| `hipcc.exe -x hip --offload-arch=gfx900 -DGGML_CUDA_FA_QUANTS=\"a-b,c-d\"` | `error: use of undeclared identifier 'a'`, макрос = `a-b,c-d` |
| `clang++.exe -x hip --hip-path=<core> --offload-arch=gfx900 -D...` | OK, печатает `[a-b,c-d]` |

Обход: **`CMAKE_CXX_COMPILER = clang++.exe`** из того же HIP SDK вместо `hipcc.exe`.
Это не меняет поведение CMake (`ggml-hip/CMakeLists.txt` на WIN32 всё равно
принудительно ставит `CXX_IS_HIPCC=TRUE`, `-x hip` и `--offload-arch` приходят из
интерфейса цели `hip::device`), но `--hip-path=<core>` нужно передать явно — в
портативной распаковке путь ROCm не совпадает с `/opt/rocm`, и clang не находит
HIP-заголовки/device-libs сам. Побочный плюс: `clang++` заметно быстрее `hipcc`
(тот же TU: ~9 c против ~60–90 c), сборка идёт в разы бодрее.

## 5. Итоговые команды

Конфигурация (то, что реально запускалось; `$CORE = N:\vega-hip\rocm-7.2.1\_rocm_sdk_core`,
`$DEVEL = ...\_rocm_sdk_devel`):

```powershell
cmake -S N:\vega-hip\src\llama.cpp -B N:\vega-hip\build\hip -G Ninja `
  -DCMAKE_BUILD_TYPE=Release `
  -DCMAKE_C_COMPILER="$CORE\lib\llvm\bin\clang.exe" `
  -DCMAKE_CXX_COMPILER="$CORE\lib\llvm\bin\clang++.exe" `
  -DCMAKE_PREFIX_PATH="$DEVEL" `
  -DCMAKE_CXX_FLAGS="--offload-arch=gfx900 --hip-path=$CORE -I$CORE/include" `
  -DGGML_HIP=ON -DGPU_TARGETS=gfx900 -DAMDGPU_TARGETS=gfx900 -DCMAKE_HIP_ARCHITECTURES=gfx900 `
  -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF `
  -DGGML_HIP_GRAPHS=OFF -DGGML_HIP_NO_VMM=ON -DGGML_HIP_MMQ_MFMA=OFF -DGGML_CCACHE=OFF
```

Сборка (параллелизм намеренно низкий — стенд нестабилен под нагрузкой):

```powershell
cmake --build N:\vega-hip\build\hip --config Release -j 2 `
  --target llama-cli llama-bench llama-server
```

`-DGGML_HIP_GRAPHS=OFF` — графы HIP на GCN не нужны и не проверены;
`-DGGML_HIP_NO_VMM=ON` — VMM на WDDM/gfx900 не работает; `-DGGML_HIP_MMQ_MFMA=OFF` —
MFMA у GCN нет (экономит и время сборки); `-DGGML_CCACHE=OFF` — ccache не установлен.

## 6. Артефакты сборки

Сборка завершилась с `exit 0` (259/259 целей). В `N:\vega-hip\build\hip\bin`:

| Артефакт | Размер |
|---|---:|
| `ggml-hip.dll` | **127.58 MB** (все gfx900 device-код-объекты внутри) |
| `ggml.dll` / `ggml-base.dll` / `ggml-cpu.dll` | 0.08 / 0.88 / 1.39 MB |
| `llama.dll` / `llama-common.dll` / `mtmd.dll` | 4.51 / 6.92 / 3.72 MB |
| `llama-cli.exe` (+ `llama-cli-impl.dll` 1.41 MB) | launcher / impl |
| `llama-bench.exe` (+ `llama-bench-impl.dll` 0.41 MB) | launcher / impl |
| `llama-server.exe` (+ `llama-server-impl.dll` 7.89 MB) | launcher / impl |

Проверка, что device-код именно gfx900 (а не gfx906 по умолчанию):

* в логе сборки — `N warnings generated when compiling for gfx900` (и **ни одного**
  `compiling for gfx906`; скрипт падает, если такая строка появится);
* `findstr /C:gfx900 ggml-hip.dll` → маркер найден; `findstr /C:gfx906` → не найден
  (независимо перепроверено lead);
* `build.ninja` содержит `--offload-arch=gfx900` в FLAGS каждой цели `ggml-hip`.

Сборка длилась ~38 минут при `-j2`/`-j3` (первый этап `-j2` до 143/372, продолжение
`-j3`), инкрементальная пересборка после правки патча — **11 секунд** (один TU
`ggml-cuda.cu` + перелинковка). Компилятор `clang++` оказался в разы быстрее
`hipcc` на тех же файлах (~9 с против 60–90 с на `ggml-cuda.cu`).

## 7. Смоук-тесты: что показывает рантайм

Смоук-тесты запускались с PATH, в начало которого ставится `bin` нужного HIP runtime
(для 7.1.1 — ещё и его `_rocm_sdk_libraries_custom\bin`, где `libhipblas.dll`
захардлинкован как `hipblas.dll`, иначе загрузчик не находит `hipblas.dll`:
в 7.1.1 библиотека называется иначе, чем в 7.2.1).

### 7.1. `llama-cli --list-devices`

| Runtime | exit | stdout | stderr |
|---|---:|---|---|
| **7.2.1** | `-1073741819` = **`0xC0000005`** | пусто | пусто (падение до печати) — **краш в `amdhip64_7.dll`** |
| **7.1.1** | `0` | `Available devices:` / `(none)` | `E ggml_cuda_init: failed to initialize ROCm: no ROCm-capable device is detected; if this is a gfx900 (RX Vega 56/64), Windows HIP SDK 7.x does not support it -- needs the amdhip64_7.dll shim over the driver HIP 5.7 runtime, see shim/README.md.` |

Т.е. на 7.1.1 рантайм аккуратно возвращает ошибку 100 (`hipErrorNoDevice`), llama.cpp
печатает `(none)` и **подсказку про gfx900 из патча** — ровно то поведение, которое
требовалось (без тихого fallback и без падения). Логи:
`results/hip-runtime-711-listdevices.txt`, `results/hip-runtime-711-listdevices.err.txt`,
`results/hip-runtime-721-listdevices.txt` (пустой файл = падение до первого вывода).

### 7.2. `llama-bench -m Qwen2.5-1.5B-Instruct-Q5_K_M.gguf -p 32 -n 8 -ngl 99 -t 2`

Архивный прогон, `-r 3` (источник цифр — `results/hip-bench-711-rerun.txt`):

| Runtime | exit | pp32, t/s | tg8, t/s |
|---|---:|---:|---:|
| **7.2.1** | `0xC0000005` (краш) | — | — |
| **7.1.1** | `0` | **54.05 ± 1.91** | **18.34 ± 1.17** |

Разброс между прогонами (r=1, r=3 и смоуки скрипта): pp32 **48.8–54.1** t/s,
tg8 **14.6–19.0** t/s. Цифры не «эталон», а подтверждение, что процесс не падает и
считает на CPU. Другие архивные значения: `results/hip-bench-711.txt`
(51.88 ± 0.00 / 18.99 ± 0.00, `-r 1`) и `results/hip-artifacts-run.txt` §[10].
На 7.1.1 модель грузится, `-ngl 99` игнорируется (0 устройств), счёт идёт на CPU
(2 потока), предупреждение патча печатается в stderr, **краша нет**. Для сравнения
CPU-бейзлайн из `docs/03-test-report.md`: pp512 71.84 / tg128 20.94 t/s (2 потока) —
цифры того же порядка (другие p/n и другой прогон).

### 7.3. `llama-server` на HIP-сборке (7.1.1)

`llama-server.exe -m <Q5_K_M> -c 512 -ngl 99 -t 2 --host 127.0.0.1 --port 8901 --no-webui`:

| Проверка | Результат |
|---|---|
| Запуск | стартует без ошибок, `model loaded`, слушает порт |
| `GET /health` | `{"status":"ok"}` |
| `POST /v1/chat/completions` | ответ **`OK`**; prompt eval 36 ток. за 830 мс (43.3 t/s), eval 2 ток. за 52 мс |
| Краш/fallback-ошибки | нет: 0 устройств, счёт на CPU, процесс живёт штатно |

Лог: `results/hip-server-711.txt.out` / `.err`. Это закрывает замечание ревью о том,
что `llama-server` не проверялся (критерий ТЗ №1 упоминает именно его): сервер
запускается и обслуживает запросы, но, разумеется, без HIP-ускорения.

## 8. Наблюдения по HIP runtime (важно для ТЗ)

1. **Режим отказа HIP runtime зависит от версии, но результат один.** ROCm 7.2.1
   падает с `0xC0000005` внутри `amdhip64_7.dll` на первом же вызове HIP API;
   ROCm 7.1.1 возвращает `hipErrorNoDevice` (100). Ни в одной из версий gfx900 не
   принимается как устройство. Значит, «починить» ситуацию подбором версии SDK
   нельзя, и сборка llama.cpp тут ни при чём.
2. **Собранный `ggml-hip.dll` от 7.2.1-заголовков корректно работает с 7.1.1-рантаймом**
   в части загрузки: DLL грузится, `hipblas.dll`/`amdhip64_7.dll` резолвятся
   (ABI-несовместимости, ломающей загрузку, нет — обе версии используют
   `amdhip64_7.dll` формата 10.0.3581.0, импорт-библиотека ссылается на это имя).
   Единственное отличие, которое пришлось обойти, — **имя библиотеки hipBLAS**:
   в 7.2.1 это `hipblas.dll`, в 7.1.1 — `libhipblas.dll` (в 7.1.1 нет `hipblas.dll`
   вообще). Без алиаса процесс падает на загрузке с `0xC0000135` (DLL not found).
3. **Патч диагностики: важная деталь про `--list-devices`.** Первая версия подсказки
   (отдельный `GGML_LOG_WARN` в ветке ошибки) в `--list-devices` **не печаталась**:
   обработчик `--list-devices` в `common/arg.cpp` вызывает
   `common_print_available_devices()` и сразу `exit(0)`, а логгер `llama-common`
   асинхронный (`common/log.cpp`, очередь записей) — последняя запись теряется при
   выходе. Проверено 6/6 прогонов (не гонка «иногда»), при этом в `llama-bench` та же
   WARN-строка печатается, т.к. там логгер ещё стандартный (ggml) и синхронный.
   Поэтому в финальной версии патча подсказка про gfx900 **вклеена в ту же самую
   ERROR-запись**, что и сообщение об ошибке инициализации (одна запись — она точно
   попадёт в буфер и будет сброшена вместе с первым сообщением). После этого подсказка
   видна в `--list-devices` на 7.1.1 (см. §7.1).
   *Проверено ревьюером:* ограничение «256 символов» к делу не относится —
   `common/log.cpp` расширяет буфер записи при необходимости, обрезки нет; в тексте
   патча и `patches/README.md` формулировка исправлена.
4. **«0 устройств» vs «ошибка»**: ветка `physical_device_count == 0` (WARN из
   первоначального патча) на практике не срабатывает ни на 7.2.1 (краш), ни на 7.1.1
   (ошибка 100 + ранний `return info`) — срабатывает именно error-ветка. Поэтому
   улучшение патча из задачи lead'а обязательно: без него подсказка не печатается вовсе.

## 9. Логи

| Файл | Что содержит |
|---|---|
| `results/hip-configure.txt` | полный вывод CMake configure (обходы конфигурации 4.1–4.4) |
| `results/hip-server-711.txt.out` / `.err` | `llama-server` на HIP-сборке с 7.1.1: старт, `/health`, чат-запрос |
| `results/hip-bench-711-rerun.txt` | `llama-bench -r 3` на 7.1.1 (источник pp32/tg8 из §7.2) |
| `results/hip-build.txt` + `results/hip-build-tail.txt` | хвост лога сборки (полный лог — `N:\vega-hip\results\hip-build.log` и `hip-build-j3.log`) |
| `results/hip-build-hipcc-quote-failure.txt` | воспроизведение и текст ошибки сборки с `hipcc` (грабля 4.5) |
| `results/hip-runtime-721-listdevices.txt` / `.err.txt` | `--list-devices` на 7.2.1 (падение, оба файла пустые) |
| `results/hip-runtime-711-listdevices.txt` / `.err.txt` | `--list-devices` на 7.1.1: `(none)` + подсказка |
| `results/hip-bench-721.txt` / `.err.txt` | `llama-bench` на 7.2.1 (падение) |
| `results/hip-bench-711.txt` / `.err.txt` | `llama-bench` на 7.1.1: pp32/tg8 + подсказка |
| `results/hip-artifacts-run.txt` | полный вывод `scripts/build-hip-artifacts.ps1 -SkipBuild` (12 шагов) |
| `results/hip-reliability-check.txt` | журнал событий: WHEA 18 / Kernel-Power 41 за час сборки — **чисто** |
| `N:\vega-hip\src\llama.cpp-gfx900.diff` | `git diff v1.2.0..vega-gfx900` (1805 байт, один файл, +18; UTF-8 без BOM, чтобы `git apply` принимал файл) |

Журнал событий проверялся после сборки: `Microsoft-Windows-WHEA-Logger` Id 18 и
`Microsoft-Windows-Kernel-Power` Id 41 за последний час отсутствуют — сборка на
`-j2`/`-j3` при включённом ограничении CPU 80 % (`PROCTHROTTLEMAX = 0x50`) прошла без
аппаратных сбоев (в прошлом именно `-j4` давал ICE и MCE).

## 10. Воспроизведение: `scripts/build-hip-artifacts.ps1`

Скрипт делает всё, что описано выше, одной командой и идемпотентен (повторный
запуск не пересобирает лишнего и не ломает уже применённый патч/хардлинки):

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\build-hip-artifacts.ps1 -Jobs 2
```

Шаги: env → ветка → патч → починка wheel-layout → cmake (с проверкой
`--offload-arch`) → ninja → проверка артефактов → смоук на 7.2.1 и 7.1.1 →
`git diff` → проверка журнала событий (WHEA 18 / Kernel-Power 41).

Ключи: `-Clean`, `-ForceReconfigure`, `-SkipBuild`, `-SkipSmoke`, `-SkipDiff`,
`-Jobs`, `-Targets`, `-Model`, `-ResultsDir`. Скрипт **намеренно ASCII-only**
(Windows PowerShell 5.1 без BOM ломается на кириллице), сообщения — по-английски.
При ошибке печатает хвост соответствующего лога и завершается с понятным текстом.

## 11. Выводы для ТЗ

1. **Задача «собрать патченный HIP-бэкенд» выполнена и воспроизводима** (один скрипт,
   ~40 минут на чистом дереве, 11 секунд на инкрементальную пересборку). Все пять
   граблей конфигурации решены без прав администратора и без изменения исходников
   llama.cpp (кроме самого диагностического патча).
2. **Ценность HIP-бэкенда на этом стенде по-прежнему нулевая**: runtime не отдаёт
   gfx900 ни в 7.2.1 (краш), ни в 7.1.1 (ошибка 100). Собранная DLL не может исполнять
   ни одного ядра. Это подтверждает вывод этапа 1 (`docs/01-stage1-hip-runtime.md`):
   блокер — вендорский, на уровне HIP SDK для Windows.
3. **Единственный практический эффект патча** — диагностика: пользователь видит
   не «тихий fallback на CPU» и не голый `0xC0000005`, а явное сообщение «gfx900 не
   поддерживается HIP SDK 7.x на Windows; нужна прослойка amdhip64_7.dll поверх драйверного HIP 5.7 (shim/README.md)».
   На 7.1.1 подсказка печатается в обоих сценариях (`--list-devices`, `llama-bench`).
4. Для ТЗ: пункты «собрать rocBLAS/Tensile под gfx900», «добавить WDDM-бюджет-чек»,
   «настроить порог ubatch» **не имеют смысла**, пока runtime не принимает gfx900;
   их проверка требует либо GPU из матрицы поддержки, либо Linux + ROCm.
5. Если появится рабочий runtime gfx900, эта сборка — готовый кандидат для проверки:
   device-код уже собран именно под gfx900, останется проверить наличие gfx900-ядер
   в `rocblas.dll` (их нет в 7.2.1: только gfx1100/1101/1102/1150/1151/1200/1201).

## 12. Ограничения этого результата

* **`llama-server` на HIP-сборке проверен только как «чистый старт»**: на 7.1.1
  сервер поднимается и отвечает (`/health`, `/v1/chat/completions` → `OK`, см. §7.3),
  но счёт идёт на CPU — HIP-ускорения нет по определению (0 устройств).
* **Смоук-тесты на 7.2.1 завершаются падением процесса**, поэтому stdout/stderr
  пустые; диагностическую информацию даёт только код исключения `0xC0000005`
  (и `docs/01-stage1-hip-runtime.md` — падение в `amdhip64_7.dll`).
* **`rocblas`/`hipblas` на gfx900 не проверялись** — до них исполнение не доходит
  (падает/отказывает `hipGetDeviceCount`). Наличие gfx900-Tensile-ядер в rocBLAS
  проверено отдельно (этап 1): их нет.
* **Параллелизм сборки** держался на `-j2`/`-j3`; выше не поднимали из-за
  нестабильности стенда (MCE/перезагрузки в прошлом). Полная чистая сборка ~38 минут.
* **`PROCTHROTTLEMAX = 80 %`** (мера стабилизации стенда) не снимался, поэтому
  скорость сборки и CPU-цифры в §7.2 занижены относительно штатного профиля.


