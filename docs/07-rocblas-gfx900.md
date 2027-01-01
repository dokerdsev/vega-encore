# 07 — rocBLAS/Tensile для gfx900: что требуется, что даёт HIP SDK и как это собирать


> **Обновление 31.12.2026:** здесь описан рантайм-блокер портативных wheels ROCm 7.x.
> Драйверный HIP 5.7 (`C:\Windows\System32\amdhip64.dll`) gfx900 **видит** и исполняет
> ядра (см. `docs/11-diary.md`, записи 6–8; воспроизведение —
> `scripts/hip-kernel-bringup.ps1`). Для llama.cpp на HIP остаётся пересборка под ABI 5.7
> и отсутствие rocBLAS-ядер gfx900.Этот документ закрывает **этап 1 ТЗ** («Порт YAML-конфигураций gfx900 из Tensile,
компиляция rocblas.dll с отключёнными dot2/dot4, включение только
`TensileLibrary_gfx900`») в той части, которая поддаётся проверке на этом стенде:
состав поставки HIP SDK, фактическое наличие gfx900-ядер и готовая автоматизация
(`scripts/build-rocblas-gfx900.ps1`).

## 1. Зачем это llama.cpp

В llama.cpp v1.2.0 для GCN (в т.ч. gfx900) **плотные матрицы намеренно не идут через
MMQ**: в `ggml/src/ggml-cuda/mmq.cu:525-530` написано, что gfx900/gfx909/gfx90c не
имеют нативного `dp4a` и проигрывают варианту «dequantize → hipBLAS», поэтому MMQ
оставлен только для MoE (`return n_experts > 0;`). Подробная карта — `docs/02-architecture.md`.

Следствие: на gfx900 **весь prefill-путь и часть матричных операций зависят от
rocBLAS** (`rocblas_hgemm`/`rocblas_gemm_ex` через hipBLAS). Если в rocBLAS нет ядер
gfx900, то даже при рабочем runtime корректный и быстрый граф не собирается: hipBLAS
либо вернёт ошибку «arch not supported», либо уйдёт в медленный fallback.

## 2. Что реально поставляется в HIP SDK (измерено)

Измерено на этом стенде скриптом `scripts/verify-stack.ps1` и вручную; сырые логи —
`results/rocm-tensile-arch.txt`, `results/hip-probe-6.4.4.txt`.

| Источник | Всего `.hsaco` | Архитектуры | gfx900 |
|---|---:|---|---:|
| HIP SDK **7.2.1** Windows (`_rocm_sdk_libraries_custom\bin\rocblas\library`) | 647 | gfx1100:96, gfx1101:96, gfx1102:96, gfx1150:96, gfx1151:96, gfx1200:56, gfx1201:56 | **0** |
| PyTorch-preview wheel эпохи **6.4.4** (`torch\lib\rocblas\library`) | 851 | gfx906:156, gfx1030:88, gfx1100:96, gfx1101:96, gfx1102:96, gfx1150:96, gfx1151:56, gfx1200:56, gfx1201:56 | **0** |
| hipBLASLt 7.2.1 | 1176 | gfx1100/1101/1102/1103/1150/1151/1200/1201 | **0** |

Выводы:

1. **gfx900-ядер в rocBLAS нет ни в одной доступной версии** — ни в актуальной 7.2.1,
   ни в 6.4.4-эпохе. Это не «недопоставка», а политика AMD: gfx900 не входил в
   матрицу поддержки HIP SDK для Windows (см. `docs/04-runtime-recheck.md`).
2. Поэтому пункт ТЗ «сборка rocBLAS/Tensile под gfx900» — **не преждевременная
   оптимизация, а обязательное условие** для HIP-пути на этой карте, если runtime
   когда-нибудь начнёт принимать gfx900.
3. Отдельно: `rocblas.dll` под Windows **upstream не собирается** — сборочная система
   rocBLAS рассчитана на Linux (bash-скрипты, `ld.lld`, `.so`). Значит задача
   разбивается на две части (см. §3).

## 3. Две части задачи и что можно сделать на Windows

### 3.1. TensileLibrary_gfx900 — выполнимо на Windows

`rocblas.dll` умеет брать Tensile-библиотеку не только из своего каталога, но и из
пути, заданного переменной **`ROCBLAS_TENSILE_LIBPATH`**. Значит можно:

1. сгенерировать ядра gfx900 из исходников rocBLAS/Tensile (Python + `clang++` из
   HIP SDK, без прав администратора);
2. собрать `.hsaco` строго под `gfx900` (wave64, без dot2/dot4 — их в ISA gfx900
   нет, поэтому требование ТЗ выполняется автоматически, но проверяется);
3. положить библиотеку в отдельный каталог и подключить её к штатному `rocblas.dll`
   через `ROCBLAS_TENSILE_LIBPATH`.

Логика Tensile для Vega 10 в исходниках rocBLAS называется **`vega10`**
(`library/src/blas3/Tensile/Logic/asm_full/vega10`) — ровно то, что ТЗ называет
«использовать vega10 как основу». Скрипт находит её автоматически (`-LogicDir`
позволяет указать свой YAML/каталог, например только hgemm-подмножество, чтобы
сократить генерацию с часов до минут).

### 3.2. rocblas.dll — только Linux

Собрать `rocblas.dll` под Windows из исходников на этом стенде нельзя: upstream не
поддерживает Windows-сборку rocBLAS. Практические варианты:

* собрать rocBLAS на Linux с **ROCm 5.7** (последняя ветка, где gfx900 ещё
  исполняется) и перенести артефакты — но это уже не Windows-стек;
* дождаться, пока AMD вернёт gfx900 (или хотя бы gfx906) в HIP SDK для Windows;
* обойтись без rocBLAS: собрать llama.cpp с `-DGGML_HIP_NO_ROCBLAS` (такой опции в
  upstream нет — нужен патч) и гонять gfx900 только через MMQ; для плотных матриц это
  медленнее, но для decode (MMVQ) путь не требует rocBLAS.

## 4. Автоматизация: `scripts/build-rocblas-gfx900.ps1`

Скрипт реализует §3.1 и честно отказывается от §3.2:

| Режим | Что делает | Код возврата |
|---|---|---|
| `-Mode Plan` (по умолчанию) | печатает полный план и проверяет окружение (python, git, clang++ из HIP SDK, свободное место ≥ `-MinFreeGb`) | 0 |
| `-Mode Tensile` | git clone rocBLAS (`-RocblasRef`), `pip install --target` зависимостей Tensile, `TensileCreateLibrary` для gfx900, проверка пост-условий, стейджинг, манифест | 0/1 |
| `-Mode Full` | объясняет, почему Windows-сборка `rocblas.dll` невозможна, печатает Linux-рецепт | **2** |

Пост-условия, которые скрипт проверяет **автоматически** (это и есть проверяемая
часть требований ТЗ):

1. все сгенерированные объектные файлы имеют в имени `gfx900` (никаких «за компанию»
   скомпилированных других архитектур);
2. в дизассемблере (`llvm-objdump -d`) нет `v_dot2`, `v_dot4`, `s_dot2`, `s_dot4`
   (ТЗ: DP4A/dot-инструкции запрещены);
3. предупреждение, если найдены `bf16`-инструкции/типы (ТЗ: BF16 на gfx900 — только
   через явную конвертацию в FP16/FP32).

После генерации:

```powershell
# сгенерировать (пример: только логика vega10, 2 параллельных задания)
powershell -ExecutionPolicy Bypass -File .\scripts\build-rocblas-gfx900.ps1 -Mode Tensile -Jobs 2

# подключить к штатному rocblas.dll
$env:ROCBLAS_TENSILE_LIBPATH = 'N:\vega-hip\rocblas-gfx900\stage\rocblas\library'
```

## 5. Статус на этом стенде: не исполнено, и почему

Режим `-Mode Tensile` **не запускался в полном объёме**, потому что:

1. **Проверить результат невозможно**: HIP runtime не принимает gfx900 — в 7.2.1
   падает `0xC0000005` на `hipInit`, в 7.1.1 возвращает ошибку 100 «no ROCm-capable
   device is detected» (`docs/04-runtime-recheck.md`). Загрузить библиотеку в
   `rocblas_hgemm` на этой машине нечем.
2. **Цена генерации велика**: полный `asm_full/vega10` — это часы CPU и десятки ГБ на
   диске; на нестабильном стенде (WHEA/MCE, см. `docs/03-test-report.md` §6) такой
   прогон — риск потерять сессию без возможности проверить результат.

Что проверено фактически:

* скрипт синтаксически и логически прогнан в `-Mode Plan`, `-Mode Tensile -DryRun`
  и `-Mode Full` (код 2) — команды, проверки и пост-условия отрабатывают;
* исходные данные для задачи (отсутствие gfx900-ядер, версия Tensile-логики vega10,
  путь `ROCBLAS_TENSILE_LIBPATH`) подтверждены измерениями.

**Чтобы включить этап 1 в работу, нужно ровно одно: рабочий HIP runtime для gfx900
на Windows.** Тогда порядок такой: `-Mode Tensile` → `ROCBLAS_TENSILE_LIBPATH` →
`rocblas_hgemm` smoke-тест → только после этого имеет смысл собирать `ggml-hip.dll`
и снимать pp512/tg128.

## 6. Чек-лист приёмки этапа 1 (когда runtime появится)

| # | Проверка | Как |
|---|---|---|
| 1 | `hipGetDeviceCount` = 1, `gcnArchName` = gfx900 | `python scripts\hip_probe.py <bin>` |
| 2 | `hipInit` не падает | то же |
| 3 | `rocblas_create_handle()` + `rocblas_hgemm()` без ошибок загрузки | `simple_hgemm.exe` из HIP SDK (`_rocm_sdk_devel\bin`) |
| 4 | В загруженных ядрах нет dot2/dot4 | `llvm-objdump -d` по сгенерированным `.hsaco` |
| 5 | Только gfx900 в библиотеке | имена файлов + `-Mode Tensile` пост-условия |
| 6 | BF16 не используется напрямую | дизассемблер + логика Tensile без bf16 |
| 7 | llama.cpp видит устройство | `llama-cli --list-devices` собранной HIP-сборки |

## Обновление 01.01.2027: ядра gfx900 собраны и приняты rocBLAS

Вторая фаза закрыта: `TensileCreateLibrary` (Tensile 4.45.0, тег rocm-7.2.1) по 46 YAML `Logic/asm_full/vega10` собрал 2718 ядер (41.1 МБ, exit 0, 4.7 мин); выход — `N:\vega-hip\tensile-gfx900\full-out\library` (`TensileLibrary_lazy_gfx900.dat` + типовые `.dat/.co/.hsaco`). Проверки: `rocblas_create_handle=0`, `rocblas_sgemm` TT/NT → success(0); llama-bench с `ROCBLAS_TENSILE_LIBPATH` больше не падает на `TensileLibrary.dat` (pp64 1884.89, pp512 3069.97 t/s). NN/TN → статус 6 (нужны fallback-библиотеки, которых наш прогон не выпустил). Детали — `docs/11-diary.md` запись 12, `notes/tensile-gfx900-report.md`.

## Phase 3 (01.01.2027): end-to-end rocBLAS в llama.cpp — падает на TN

Собрана отдельная сборка без FORCE_MMQ (`N:\vega-hip\build\hip-rocblas`, 371/371, exit 0). rocBLAS вызывается (трейс `rocblas_gemm_ex,T,N,896,64,896,...,f16_r`), но даёт `CUBLAS_STATUS_INTERNAL_ERROR` на первом prefill-GEMM. ctypes-диагностика: `T,T`/`N,T` → success(0), `N,N`/`T,N` → status 6 — все `Bljk`-библиотеки не работают. Fallback-библиотеки (`Logic/hip_full`, combined lib, 116 файлов) не помогли. Практический путь — FORCE_MMQ. Детали — `docs/11-diary.md` запись 13, `notes/rocblas-endtoend-report.md`.
