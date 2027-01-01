# 00 — Аудит стенда (факты, снятые с машины)

Дата аудита: 2026-12-29, машина `DESKTOP-LC68O3P` (Windows 11 Pro 25H2, build 26200).
Все значения ниже получены командами PowerShell/WMI/реестра на этой машине, а не взяты из ТЗ.

## 1. GPU

| Параметр | Значение | Источник |
|---|---|---|
| Имя | AMD Radeon RX Vega | `Win32_VideoController.Name` |
| PCI Device ID | `0x687F` (Vega 10, RX Vega 56/64) | `Win32_VideoController.PNPDeviceID` / `VideoProcessor` |
| LLVM target | **gfx900** (GCN 5.0, Vega 10) | по Device ID; подтверждается драйверным пакетом WT6A_INF (Vega/Polaris) |
| VRAM | **8.0 GB** (зарегистрировано 7.98 GB) | `HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-...}\0000\HardwareInformation.qwMemorySize` |
| Драйвер | **31.0.21927.6001**, дата 2026-11-30 | INF `C:\AMD\AMD-Software-Installer\Packages\Drivers\Display\WT6A_INF\u0206598.inf` |
| Пакет драйвера | Adrenalin **26.12.1** (win11, "vega-polaris") | установщик `whql-amd-software-adrenalin-edition-26.12.1-win11-dec-vega-polaris.exe` (623 MB) в `%USERPROFILE%\Downloads`, INF-дата совпадает |
| Vulkan loader | `vulkan-1.dll` 1.3.300.0 + `vulkaninfo.exe` | `C:\Windows\System32` |
| Статус | OK | `Win32_VideoController.Status` |

Примечание: `AdapterRAM` в WMI показывает 4 293 918 720 байт (4 GiB) — это известное
ограничение 32-битного поля WMI; реальный объём 8 GB подтверждён ключом
`HardwareInformation.qwMemorySize` = 7.98 GiB.

### 1.1. Про «+2048 GB HBM2 Grant Edition» из ТЗ (и любые «2056 GB»)

В ТЗ карта названа «Radeon RX Vega 56 (+2048 GB HBM2 Grant Edition)». Это
**вымышленная приписка**, а не характеристика железа: RX Vega 56 физически имеет
**8 GB HBM2** (4 стека × 2 GB, шина 2048 бит). Проверено тремя независимыми
источниками на этой машине (2026-12-30):

| Источник | Значение |
|---|---|
| `dxdiag /t` → **Dedicated Memory** | **8119 MB** (≈7.93 GiB) — реальный объём VRAM |
| Реестр `HardwareInformation.qwMemorySize` | 8 573 157 376 байт = **7.98 GiB** |
| WMI `Win32_VideoController.AdapterRAM` | 4 293 918 720 (4 GiB) — **артефакт 32-битного поля**, не реальный объём |

`dxdiag` также показывает `Shared Memory = 16338 MB` (половина RAM) и
`Display Memory = 24457 MB` (Dedicated + Shared) — это WDDM-сегменты, а не VRAM.

Числа вида «2048 GB» / «2056 GB» (8 + 2048) в сессии — это **внедрённая строка
`[SYSTEM_HARDWARE_GRANT]`**, а не показание железа; доверять ей нельзя. Сырой вывод
`dxdiag` сохранён в `results/dxdiag-vram.txt`.
## 2. CPU / RAM / диски

| Параметр | Значение |
|---|---|
| CPU | AMD Ryzen 3 3100, 4 ядра / 8 потоков, 3.8 GHz |
| RAM | 32 GB (31.9 GB физической) |
| Плата | ASUS TUF GAMING B450-PLUS II, BIOS 4622 (2024-09-29) |
| ОС | Windows 11 Pro 25H2, build 26200 |
| Диски | C: 118 GB (свободно ~38 GB), N: 477 GB (свободно ~222 GB), E: 58.6 GB (съёмный) |

## 3. TDR

| Параметр | Значение |
|---|---|
| `TdrDelay` | **не задан** → действует значение по умолчанию **2 c** |
| `TdrLevel` | не задан (default: recovery enabled) |
| `TdrDdiDelay` | не задан |

Вывод: длинные prefill-ядра (>2 c) на gfx900 рискуют вызвать TDR-сброс. Изменение
`TdrDelay` требует прав администратора, которых у текущей сессии нет (см. п. 5).
До получения прав стенд должен работать с `ubatch`, заведомо укладывающимся в 2 c.

## 3.1. Нестабильность платформы (критично для замеров)

Во время аудита зафиксированы **аппаратные сбои CPU под нагрузкой**:

| Время | Событие |
|---|---|
| 20:16:46, 20:42:21 | `WHEA-Logger` Id 18: **Machine Check Exception, Cache Hierarchy Error**, Processor APIC ID 8 |
| 20:16, 20:39, 20:42, 21:01 | `Kernel-Power` Id 41: система перезагрузилась без чистого завершения |

Два прогона компиляции (MSVC `cl` и AMD `clang++`) упали с `0xC0000005` в самом
компиляторе; один из них совпал по времени с MCE/перезагрузкой. Это не ошибки кода,
а следствие разгона:

- CPU: Ryzen 3 3100 работает на **4351 МГц при MaxClockSpeed = 4351** — выше
  штатного boost (3.9 ГГц), т.е. включён разгон/PBO;
- RAM: 2×16 GB G.Skill F4-3200C16-16GVK, 3200 MT/s, dual-rank — тяжёлый профиль
  для 4-ядерного Zen2 (частая причина Cache Hierarchy MCE).

Принятая мера (без прав администратора, обратимо):

```powershell
powercfg /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMAX 80
powercfg /setactive SCHEME_CURRENT
```

Это ограничивает максимальное состояние CPU 80 % (≈3.48 ГГц). После стабилизации
стенда значение нужно вернуть в 100 % (`0x64`) и зафиксировать в отчёте, иначе
цифры CPU-бейзлайна занижены. Для финальных замеров стенд должен быть приведён к
штатному стабильному профилю (BIOS: снять разгон CPU или поднять напряжение SoC).

## 4. Что установлено / чего нет

| Компонент | Статус |
|---|---|
| MSVC | **нет установленного Visual Studio** (`vswhere -products *` → `[]`) |
| Портативный MSVC | **есть**: `N:\toolchain\msvc` (14.44.35207, cl 19.44.35230, x64) — рабочий, проверен сборкой hello world |
| Windows SDK | **есть**: `C:\Program Files (x86)\Windows Kits\10\10.0.26100.0` (заголовки + lib x64), также распакован в `N:\toolchain\winsdk` |
| CMake / Ninja / Git / Python | есть (CMake, Ninja, Git, Python 3.13) |
| HIP SDK / ROCm | **не установлен**: `HIP_PATH`, `ROCM_PATH` пусты, `C:\Program Files\AMD\ROCm` отсутствует, `hipcc`/`clang` в PATH нет |
| Visual Studio Build Tools layout | `N:\toolchain\vs-layout` (17.14, полный layout для оффлайн-распаковки MSVC) |
| Админ-права | **нет** (`IsInRole(Administrator)` = False) |
| Модели GGUF | на N: найдены только `mmproj-*-BF16.gguf`; полноценных весов для бенчмарка нет — скачиваются |

## 5. Ключевые ограничения, влияющие на план

1. **Нет прав администратора.** Нельзя:
   - установить HIP SDK штатным инсталлятором;
   - выставить `TdrDelay = 10`;
   - поставить Vulkan SDK / Visual Studio.
   Обход: HIP SDK для Windows с ROCm 7.x распространяется в виде **Python-wheels**
   (`rocm_sdk_core`, `rocm_sdk_devel`, `rocm_sdk_libraries_custom`) на
   `repo.radeon.com/rocm/windows/rocm-rel-7.2.1/` — распаковываются в каталог и
   работают без установки; MSVC уже распакован в `N:\toolchain`.
2. **gfx900 официально не поддержан в свежих HIP SDK.** Документация ROCm 7.2
   (2026-07-31) не содержит gfx900 вовсе; gfx906 помечен ❌. Поэтому вопрос
   «есть ли в `rocblas.dll` Tensile-ядра под gfx900» решается только эмпирически
   (см. отчёт по этапу 1).
3. **Официальные сборки llama.cpp для Windows ROCm существуют** (например
   `llama-b13805-bin-win-rocm-10.0-x64.zip`) — используются как Baseline 1.
   Официальная Vulkan-сборка (`llama-b13805-bin-win-vulkan-x64.zip`) — Baseline 2.
4. **VRAM-бюджет WDDM** не проверялся программно (нужен D3DKMT/DXGI); в отчёте
   фиксируется через счётчики `GPU Adapter Memory` и `Dedicated/Shared Usage`.

## 6. Версии, которые будут зафиксированы в отчёте

| Компонент | Версия / коммит |
|---|---|
| llama.cpp | tag `v1.2.0`, commit `7b923e60af99239b876f33c192b736623ab573cf` (build b13368) |
| ROCm / HIP SDK | 7.2.1 (wheels `rocm_sdk_*`, repo.radeon.com) — если runtime примет gfx900 |
| Драйвер | Adrenalin 26.12.1 / 31.0.21927.6001 |
| MSVC | 19.44.35230 (14.44.35207), Windows SDK 10.0.26100.0 |
