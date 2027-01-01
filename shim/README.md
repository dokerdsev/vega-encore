# shim — прослойка `amdhip64_7.dll` над драйверным HIP 5.7 runtime

## Зачем

llama.cpp (`ggml-hip.dll`) и rocBLAS 7.2.1 собраны против **HIP SDK 7.x** и в своих
таблицах импорта требуют из `amdhip64_7.dll` символы, которых в драйверном HIP 5.7
(`C:\Windows\System32\amdhip64.dll`) нет. На практике не хватало двух:

| Символ | Кто требует | Почему нет в 5.7 |
|---|---|---|
| `hipGetDevicePropertiesR0600` | `ggml-hip.dll`, `rocblas.dll` | в HIP 6.0 структура `hipDeviceProp_t` изменилась, функция получила версионный суффикс; в 5.7 её нет |
| `hipExtGetLastError` | `rocblas.dll` | удалён в новых HIP, в 5.7 не экспортируется |

Прослойка называется `amdhip64_7.dll` (ровно то имя, что ждут 7.x-библиотеки) и:

* **переадресует все 554 экспорта** системной `amdhip64.dll` (`.def`-форвардинг
  `name=amdhip64.name`), т.е. ведёт себя как обычный 7.x-рантайм для всего остального;
* **сама реализует `hipGetDevicePropertiesR0600`**: вызывает 5.7-функцию
  `hipGetDeviceProperties` в старую структуру и перекладывает поля в новую
  (`hipDeviceProp_t_57` → `hipDeviceProp_tR0600`);
* **сама реализует `hipExtGetLastError`** как вызов `hipGetLastError`.

## Как устроена перекладка структуры

`gen_shim.py` (в этом каталоге) парсит два заголовка — `hip_runtime_api.h` из
**ROCm 5.7** и из **ROCm 7.2.1** — и генерирует `amdhip64_7_shim.c`. Оба заголовка
лежат рядом в `shim/headers/` (MIT, Copyright (c) 2015-2023 Advanced Micro Devices,
Inc.; см. `THIRD_PARTY_NOTICES.md`), поэтому кодогенерация воспроизводима офлайн:

* структуры копируются из заголовков **дословно** (с переименованием типов), поэтому
  размеры/выравнивание гарантированно совпадают с настоящими;
* поля сопоставляются **по имени**: 55 полей в 5.7, 106 в 7.x; в обеих структурах
  совпадают 54 поля (`gcnArch` — устаревшее, пропускается), остальные 52 поля 7.x
  остаются нулевыми;
* массивы (`name[256]`, `gcnArchName[256]`, `maxThreadsDim[3]`, …) и вложенные
  структуры копируются `memcpy`, скаляры — присваиванием.

## Генерация исходника

```powershell
python .\shim\gen_shim.py
# при необходимости: python .\shim\gen_shim.py --header7x <path> --out amdhip64_7_shim.c
```

Скрипт печатает, сколько полей сопоставлено (55 полей 5.7 → 106 полей 7.x, 52 новых
поля остаются нулевыми) и перезаписывает `amdhip64_7_shim.c`. Сгенерированный файл
закоммичен, так что для сборки прослойки генератор не обязателен.

## Сборка

```powershell
powershell -ExecutionPolicy Bypass -File .\shim\build-shim.ps1
```

**Перед запуском:** `build-shim.ps1` по умолчанию берёт рабочий каталог
`N:\vega-hip\bringup` и SDK `N:\vega-hip\rocm-7.2.1\...` — это удобства автора,
а не требования. Передайте `-WorkDir <свой каталог>` и `-HipSdkCore <свой ROCm>`,
если этих путей нет (см. параметры скрипта). Import-lib системной DLL скрипт
генерирует сам.

Скрипт: (1) генерирует import-lib из `C:\Windows\System32\amdhip64.dll`
(`dumpbin /exports` → `lib /def`), (2) собирает `shim\out\amdhip64_7.dll` MSVC
(`/LD /TP`, потому что `.def`-форвардинг + `extern "C"`), (3) проверяет через ctypes,
что `hipGetDevicePropertiesR0600` отдаёт `Radeon RX Vega` / `gfx900:xnack-`.

Результат (2026-12-31): `shim\out\amdhip64_7.dll` 46 592 байт, проверка `rc=0`,
`name=Radeon RX Vega`, `gcnArchName=gfx900:xnack-`.

## Проверенный эффект

С прослойкой рядом с `ggml-hip.dll` (и DLL 7.2.1 `hipblas/rocblas/rocsolver/libhipblaslt`
в `PATH`):

```
llama-cli.exe --list-devices
  Available devices:
    ROCm0: Radeon RX Vega (8176 MiB, 8048 MiB free)
```

До прослойки загрузка падала (`0xC0000135`/err=127), после — устройство видно.
Запуск ядер требует пересборки `ggml-hip.dll` с `-mcode-object-version=4`
(5.7-рантайм не принимает code object v5): см. `docs/development-story.md`.

## Диагностика, которая привела к shim (для истории)

`dumpbin /dependents` + `LoadLibrary` цепочки DLL показали: все файлы на месте,
но `hipblas.dll`, `rocblas.dll`, `rocsolver.dll` падают с `err=127`
(`ERROR_PROC_NOT_FOUND`) — не хватало экспортов `hipGetDevicePropertiesR0600` и
`hipExtGetLastError`; `ggml-hip.dll` падал следом. После добавления обоих —
вся цепочка грузится с `err=0`.

## Итог (01.01.2027)

После пересборки `ggml-hip` с `-mcode-object-version=4 --no-offload-compress` и `-DGGML_CUDA_FORCE_MMQ` прослойка позволяет гонять llama.cpp на gfx900 без ограничения по ubatch:

```
llama-bench -m Qwen2.5-0.5B-Instruct-Q8_0.gguf -p 512 -n 64 -ngl 99 -t 2
  Device 0: Radeon RX Vega, gfx900:xnack- (0x900), VMM: no, Wave Size: 64, VRAM: 8176 MiB
  pp512 3084.02 t/s | tg64 190.84 t/s        (ROCm backend)
```

greedy-ответы Q8_0/IQ1_S совпали с CPU посимвольно. Без FORCE_MMQ батчи > 8 уходят в rocBLAS, а Tensile-ядер gfx900 в rocBLAS 7.2.1 нет (`TensileLibrary.dat`) — Tensile-путь остаётся альтернативой. Подробности — `docs/development-story.md.md`, записи 9–11.