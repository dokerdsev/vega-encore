# 04 — Перепроверка блокера HIP runtime на gfx900 и альтернативные версии ROCm

Дата: 2026-12-30. Стенд: RX Vega 56 (Vega 10, `0x687F`, gfx900), Adrenalin 26.12.1 /
`31.0.21927.6001`, Windows 11 Pro build 26200, без прав администратора.

Задача: установить, является ли падение HIP runtime (`0xC0000005` в `amdhip64_7.dll`)
специфичным для ROCm 7.2.1, и существует ли версия Windows HIP SDK, где gfx900 виден.

## 1. Сводная таблица: версия runtime × поведение на gfx900

| Версия runtime | Источник | `hipInit(0)` | `hipGetDeviceCount` | Падение / код | Вывод |
|---|---|---|---|---|---|
| **7.2.1** (amdhip64_7.dll, 14.8 MB) | wheels `rocm_sdk_core-7.2.1` | **падение** | **падение** | **`0xC0000005`**, модуль `amdhip64_7.dll`, смещение `0x4cddc1` | runtime не переживает первый вызов API |
| **7.1.1** (amdhip64_7.dll, 17.6 MB) | wheels `rocm_sdk_core-0.1.dev0` (rocm-rel-7.1.1) | `100` «no ROCm-capable device is detected» | `100`, `count=0` | **падения нет**, чистая ошибка | runtime работает, но gfx900 не принимает |
| **6.4.4** | SDK-wheels на repo.radeon.com **отсутствуют** (404) | — | — | — | runtime получить нельзя без прав администратора |
| 6.4.4-эпоха (rocBLAS) | PyTorch-preview wheel `torch-2.8.0a0+gitfc14c65`, HIP 6.4.50101 | — | — | — | `amdhip64*.dll` в wheel нет; rocBLAS без ядер gfx900 |
| Baseline 1: официальная ROCm-сборка llama.cpp b13805 | `llama-b13805-bin-win-rocm-10.0` | — | 0 устройств | падения нет | `--list-devices` → `(none)`, откат на CPU |

Доказательства: `results/hip-probe-7.2.1.txt`, `results/hip-probe-7.1.1.txt`,
`results/hip-probe-6.4.4.txt`, `results/rocm-official-listdevices-recheck.txt`.

### 1.1. 7.2.1 — падение воспроизведено (свежие доказательства)

```
python scripts\hip_probe.py N:\vega-hip\rocm-7.2.1\_rocm_sdk_core\bin
  loaded: amdhip64_7.dll
  OSError: exception: access violation reading 0x0000000000008660   (на hip.hipInit(0))

hipInfo.exe (из SDK 7.2.1) → exit -1073741819 (0xC0000005), stdout/stderr пусты

Application Error, Id 1000, 2026-12-30 22:11:38:
  Имя сбойного приложения: hipInfo.exe
  Имя сбойного модуля: amdhip64_7.dll, версия 10.0.3581.0
  Код исключения: 0xc0000005
  Смещение ошибки: 0x00000000004cddc1
```

Смещение `0x4cddc1` совпадает с зафиксированным 2026-12-29 — падение детерминированное.

### 1.2. 7.1.1 — падения НЕТ, но устройства тоже нет

```
hipconfig --version  → 7.1.52802-561cc400e1
hipRuntimeGetVersion → 0, version=70152802
hipInit(0)           → 100 'no ROCm-capable device is detected'
hipGetDeviceCount    → 100 'no ROCm-capable device is detected', count=0
hipGetDeviceProperties(0) → 100 'no ROCm-capable device is detected'

hipInfo.exe → exit 1
  checkHipErrors() HIP API error = 0100 "no ROCm-capable device is detected"
  from ...hipInfo.cpp, line 197.
```

Это важный результат: **7.1.1 корректно обрабатывает отсутствие устройства**, а 7.2.1
на том же железе и драйвере валится access violation. То есть `0xC0000005` — регрессия
именно 7.2.1, а не «gfx900 ломает любой runtime».

### 1.3. 6.4.4 — версия недоступна портативно

Проверено HTTP-запросами к `repo.radeon.com`:

| URL | Ответ |
|---|---|
| `https://repo.radeon.com/rocm/windows/` | каталоги: `rocm-rel-6.4.4`, `7.1.1`, `7.2`, `7.2.1` |
| `.../rocm-rel-6.4.4/` | только `torch/`, `torchaudio/`, `torchvision/` (PyTorch-preview) |
| `.../rocm-rel-6.4.4/rocm_sdk_core-6.4.4-py3-none-win_amd64.whl` | **404** |
| `.../rocm-rel-6.4.4/rocm_sdk_core-6.4.4.dev0-py3-none-win_amd64.whl` | **404** |
| `.../rocm-rel-6.4.4/rocm-6.4.4.tar.gz` | **404** |
| `https://repo.radeon.com/rocm/whl/rocm_sdk_core/` | **404** |
| `AMD-Software-PRO-Edition-25.Q{2,3,4}/24.Q4-Win10-Win11-For-HIP.exe` | **404** |

Для 6.4.4 AMD публиковала только PyTorch-preview. Штатный установщик HIP SDK требует
прав администратора, которых на стенде нет. Поэтому **runtime 6.4.4 проверить не удалось** —
это ограничение стенда, а не вывод «6.4.4 не работает».

Что всё-таки получено для 6.4.4-эпохи: официальный wheel
`torch-2.8.0a0+gitfc14c65-cp312-cp312-win_amd64.whl` (781 653 850 байт,
`torch.version.hip = 6.4.50101-9a6572ae7`), распакован в `N:\vega-hip\tmp\extract-644\`.
В нём есть `rocblas.dll` (44.5 MB), `hipblas.dll`, `rocsolver.dll`, `MIOpen.dll`,
`amd_comgr0604.dll`, `hiprtc0604.dll` — но **нет `amdhip64_*.dll`**: PyTorch для Windows
использует HIP runtime из установленного HIP SDK.

## 2. Есть ли gfx900 внутри runtime и rocBLAS (строки архитектур)

Метод: извлечение ASCII-строк из бинарников и поиск `gfx[0-9a-f]{3,4}`
(`N:\vega-hip\tmp\scan_arch.py`). Полный вывод — `results/rocm-arch-strings.txt`.

| Бинарник | gfx900 | В каком виде встречается |
|---|---:|---|
| `amdhip64_7.dll` 7.2.1 | 4 | `gfx900`, `gfx900:xnack+`, `amdgcn-amd-amdhsa--gfx900` — **имена LLVM-таргетов** |
| `amdhip64_7.dll` 7.1.1 | 4 | то же |
| `rocblas.dll` 7.2.1 | 2 | `TensileLibrary_*_gfx900`, `*_gfx900` — **шаблон имени файла ядер** |
| `rocblas.dll` 6.4.4-эпоха | 2 | то же |

Ключевой момент: gfx900 в runtime присутствует **только как имя цели компиляции**
(это нужно, чтобы `clang++ --offload-arch=gfx900` вообще собрал код — и он собирает,
см. `docs/01`, §3). Таблицы устройств, которые runtime согласен принять, в виде строк
не хранится, но её поведение видно по факту: 7.1.1 отвечает `100 no ROCm-capable device`.
В `rocblas.dll` gfx900 есть только как шаблон имени Tensile-библиотеки — то есть код
умеет искать gfx900-ядра, но в поставке их нет.

## 3. rocBLAS/Tensile: ядер gfx900 нет ни в одной версии

Полный вывод — `results/rocm-tensile-arch.txt`.

| Поставка | Файлов | Объём | gfx900 | gfx906 | Реально присутствуют |
|---|---:|---:|---:|---:|---|
| ROCm 7.2.1, `bin\rocblas\library` | 647 | 117.7 MB | **0** | **0** | gfx1100/1101/1102/1150/1151 (по 96), gfx1200/1201 (по 56) |
| 6.4.4-эпоха, `torch\lib\rocblas\library` | 851 | 1060.2 MB | **0** | **156** | gfx906 (156), gfx1030 (88), gfx1100/1101/1102/1150 (96), gfx1151/1200/1201 (56) |
| 6.4.4-эпоха, `torch\lib\hipblaslt\library` | 1176 | 152.7 MB | **0** | 0 | gfx1100/1101/1102/1103/1150/1151/1200/1201 |

Два независимых вывода:

1. **gfx900 не поддерживался rocBLAS и в 6.4.4-эпоху** — значит «rocBLAS 6.4.4 + Tensile
   под gfx900» не был готовым решением, ядра пришлось бы собирать и тогда.
2. **Между 6.4.4 и 7.2.1 AMD выбросила и gfx906**: 156 файлов → 0. То есть деградация
   поддержки GCN в Windows-поставке продолжается, а не заканчивается на Vega 10.

## 4. Сверка с официальной документацией AMD

Полный вывод с цитатами — `results/rocm-docs-support-matrix.txt`.

Источник: **HIP SDK for Windows 7.2.0 — System requirements**,
<https://rocm.docs.amd.com/projects/install-on-windows/en/latest/reference/system-requirements.html>
(дата документа 2026-07-31).

Дословно с страницы:

> «The tables below show supported GPUs/APUs for AMD Radeon™ PRO, AMD Radeon™, and AMD
> Ryzen™. **If a GPU is not listed on this table, it is not officially supported by AMD.**»

> «❌: **Unsupported** — The current HIP SDK release does not support this hardware.
> Prebuilt HIP SDK libraries are not officially supported and **might cause runtime errors**.»

Факты по таблицам:

* **gfx900 в таблицах отсутствует полностью** — ни в Radeon PRO, ни в Radeon, ни в APU.
* **gfx906** (Radeon PRO VII — ближайшая GCN 5.1) присутствует, но с ❌ и по Runtime, и по HIP SDK.
* **gfx1030** (RDNA2, RX 6800/6900) — тоже ❌. Поддержка сузилась до RDNA3+ (gfx1100/1101/1102,
  gfx1150/1151) и RDNA4 (gfx1200/1201).

Формулировка AMD про ❌ («might cause runtime errors») прямо описывает наблюдаемое:
`0xC0000005` в `amdhip64_7.dll` на неподдерживаемом устройстве.

Версионированные URL документации 6.4.4 сейчас отдают 404 (сайт перестроен: актуальны
только «latest» = HIP SDK for Windows 7.2.0 и ROCm Core SDK 10.2.0), поэтому по 6.4.4
использовано косвенное подтверждение — состав поставки (см. §3) и срез из `docs/01`.

## 5. Baseline 1 воспроизведён

`N:\vega-hip\baseline\rocm\llama-cli.exe --list-devices` (exit 0):

```
Available devices:
  (none)
```

`llama-bench -p 64 -n 16` на Qwen2.5-1.5B Q5_K_M: загружаются только RPC- и CPU-бэкенды,
`ggml-hip.dll` устройств не даёт; цифры — CPU (pp64 66.12 t/s, tg16 13.87 t/s, 4 потока).
Лог: `results/rocm-official-listdevices-recheck.txt`.

## 6. Вердикт

**1. Блокер версионно-независим по результату, но версионно-зависим по режиму отказа.**
Ни 7.1.1, ни 7.2.1 не дают gfx900-устройства. Но 7.1.1 отвечает чистой ошибкой
`100 no ROCm-capable device is detected`, а 7.2.1 падает `0xC0000005` в
`amdhip64_7.dll+0x4cddc1`. То есть падение — **регрессия 7.2.1**, а отсутствие
gfx900 — **свойство всей линейки Windows HIP SDK**.

**2. Шанс у gfx900 на Windows-стеке — нулевой в текущей экосистеме.** Три независимых
подтверждения: (а) gfx900 нет в официальной таблице поддерживаемых GPU HIP SDK для Windows;
(б) runtime 7.1.1 явно отвечает «no ROCm-capable device»; (в) даже в 6.4.4-эпоху rocBLAS
не поставлял ни одного Tensile-ядра gfx900. Дополнительно: gfx906 (Radeon VII) в 7.2.x
уже помечен ❌, а в rocBLAS 7.2.1 ядер gfx906 — 0. Линия GCN в Windows закрыта целиком.

**3. Что именно нужно от AMD, чтобы проект разблокировался** (по убыванию реализуемости):

| # | Что нужно | Кто может дать | Комментарий |
|---|---|---|---|
| 1 | **Windows-сборка HIP runtime с gfx900 в таблице устройств** (не только как LLVM-таргет) | AMD (HIP SDK) | сейчас runtime отказывает на `hipInit`; без этого не запустится ни одно HIP-ядро |
| 2 | **rocBLAS/Tensile с ядрами gfx900** для Windows | AMD или самостоятельная сборка Tensile | ядер нет ни в 6.4.4, ни в 7.2.1; собрать можно, но исполнять нечем (см. п. 1) |
| 3 | **Фикс регрессии 7.2.1** (`0xC0000005` вместо кода 100) | AMD | не разблокирует gfx900, но убирает падение и делает диагностику предсказуемой |
| 4 | **Права администратора на стенде** | владелец машины | позволит поставить HIP SDK 6.4.4 штатно и проверить его runtime (сейчас — только 404 на wheels) |
| 5 | **Linux + ROCm** как альтернативный путь для Vega 10 | владелец машины | в Linux gfx900 ещё исполняется; это единственный путь получить HIP-цифры на этой GPU |

**4. Практический вывод для ТЗ.** Нативный HIP-бэкенд llama.cpp для RX Vega 56 под
Windows **неразблокируем силами проекта**: барьер — отсутствие gfx900 в матрице поддержки
AMD, а не код llama.cpp и не сборка. Единственный работающий GPU-путь на этом стенде —
Vulkan (1393.7 t/s pp512, 117.9 t/s tg128, см. `docs/03`). Если нужен именно HIP —
только Linux+ROCm либо смена GPU на gfx110x/gfx120x.

## 7. Артефакты

| Файл | Содержимое |
|---|---|
| `results/hip-probe-7.2.1.txt` | свежее падение 7.2.1: exit code, Application Error (модуль/смещение/код) |
| `results/hip-probe-7.1.1.txt` | 7.1.1: `hipInit`/`hipGetDeviceCount` = 100, падения нет |
| `results/hip-probe-6.4.4.txt` | почему runtime 6.4.4 недоступен + состав 6.4.4-эпохи |
| `results/rocm-arch-strings.txt` | строки gfx* в `amdhip64_*.dll` и `rocblas.dll` |
| `results/rocm-tensile-arch.txt` | Tensile-ядра по архитектурам: 7.2.1 и 6.4.4-эпоха |
| `results/rocm-docs-support-matrix.txt` | официальные списки AMD с URL и цитатами |
| `results/rocm-official-listdevices-recheck.txt` | Baseline 1: `(none)` + CPU-бенч |
| `scripts/fetch-rocm.ps1` | переиспользуемая портативная установка ROCm (`-Version`, `-Destination`) |

Состояние стенда после серии запусков: событий `WHEA-Logger` и `Kernel-Power 41`
за 3 часа нет — прогоны были лёгкими (без компиляции) и стабильность не нарушили.

## 8. Обновление 2026-12-31: драйверный HIP 5.7 runtime gfx900 РАБОТАЕТ

Выводы §6 выше сделаны **только по портативным wheels ROCm 7.x** (`rocm-7.2.1`,
`rocm-7.1.1`) и по официальной ROCm-сборке llama.cpp, которая линкуется с 7.x. В тот
же день нашлась вторая линия HIP на этой машине, которая не проверялась:

* драйвер Adrenalin кладёт в `C:\Windows\System32` **свой HIP 5.7 runtime**
  (`amdhip64.dll`, FileVersion 10.0.3584.0, «AMD Accelerated Parallel Processing
  amdhip64 5.7 Runtime»);
* он **видит** gfx900: `hipInit=0`, `hipGetDeviceCount=1`, `Radeon RX Vega`,
  `gcnArchName = gfx900:xnack-`, total 7.98 GiB / free 7.86 GiB;
* простейшее ядро (`a+b`, 1024 float) **исполняется на GPU** и считается верно:
  `RESULT: OK (0/1024 mismatches)`, если собрать с `-mcode-object-version=4`
  (v5 этот рантайм для gfx900 не принимает);
* линковать нужно через import-lib, сгенерированный из самой системной DLL, т.к.
  заголовки 7.x требуют отсутствующий в 5.7 символ `hipGetDevicePropertiesR0600`.

Следствие: **прежний вердикт «HIP runtime не поддерживает gfx900» неверен по
области действия** — он верен для wheels 7.x и неверен для драйверного 5.7.
Что осталось для llama.cpp на HIP: собрать её против HIP 5.7 ABI и без rocBLAS 7.x
(ядер gfx900 в нём нет) — варианты в `docs/11-diary.md`, запись 8. Пока llama.cpp
работает на Vulkan (шаги 3–5 лестницы, `docs/11-diary.md`).

Воспроизведение одной командой: `scripts/hip-kernel-bringup.ps1` (exit 0,
`RESULT: OK`). Дневник: `docs/11-diary.md`, записи 6–8.

**Итог (01.01.2027):** llama.cpp **работает** на gfx900 через драйверный HIP 5.7 (прослойка `amdhip64_7.dll` + пересборка `ggml-hip` с code object v4 + `-DGGML_CUDA_FORCE_MMQ`): default ubatch 512, Q8_0 `pp512 3084.02` / `tg64 190.84` t/s, greedy-ответы совпали с CPU. Ограничение `-ub` > 8 снято (MMQ вместо rocBLAS); Tensile-путь остаётся альтернативой. `docs/11-diary.md`, записи 6–11.

**Обновление 02:15:** rocBLAS-ветка end-to-end проверена на отдельной сборке (`build\hip-rocblas`): rocBLAS вызывается, но `T,N`-класс GEMM не диспатчится (`CUBLAS_STATUS_INTERNAL_ERROR`; ctypes: `N,N`/`T,N` → status 6). Практический путь — FORCE_MMQ. `docs/11-diary.md` запись 13.
