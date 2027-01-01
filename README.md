# Vega Encore — HIP-бэкенд llama.cpp для RX Vega 56 (gfx900) под Windows

**Vega Encore — экспериментальный релиз v1.0.0 (2027-01-01).** Проверен на одной карте и одном драйвере,
на нескольких небольших квантованных моделях; на чужом компьютере не проверялся. Что входит
и какие ограничения — [RELEASE.md](RELEASE.md), история — [CHANGELOG.md](CHANGELOG.md),
QA-прогон субагентом на этой же машине — [notes/release-qa-report.md](notes/release-qa-report.md).

Проект закрывает исходное ТЗ «нативный HIP-бэкенд llama.cpp для AMD RX Vega 56 (gfx900)
на Windows x64 без WSL». Итог: **llama.cpp считает на этой карте через HIP**, хотя AMD
не поддерживает gfx900 в своих HIP SDK для Windows.

Репозиторий: **Vega Encore**; релизный архив — `vega-encore-v1.0.0.zip`.

## Как это устроено (коротко)

1. Драйвер Adrenalin кладёт в `C:\Windows\System32` **HIP 5.7 runtime** (`amdhip64.dll`) —
   он gfx900 видит, а портативные wheels ROCm 7.x — нет.
2. Прослойка **`amdhip64_7.dll`** (`shim/`) переадресует 554 экспорта 5.7-рантайма в
   имена, которые ждут бинарники HIP SDK 7.x, и сама реализует
   `hipGetDevicePropertiesR0600` (перекладка `hipDeviceProp_t` 5.7→R0600) и
   `hipExtGetLastError`.
3. `ggml-hip` собирается с **`-mcode-object-version=4`** (v5/v6 рантайм 5.7 не
   принимает) и **`-DGGML_CUDA_FORCE_MMQ`**, чтобы prefill не уходил в rocBLAS
   (там нет рабочих `T,N`-ядер gfx900).

## Результат приёмки (2 потока, default ubatch 512, `-r 3`)

| Модель | Тест | HIP | Vulkan | CPU | HIP/Vulkan |
|---|---|---:|---:|---:|---:|
| Qwen2.5-0.5B Q8_0 | pp512 | 3110.39 | 3881.00 | 132.66 | 0.80× |
| Qwen2.5-0.5B Q8_0 | tg128 | 176.96 | 232.41 | 31.28 | 0.76× |
| Qwen2.5-0.5B IQ1_S | pp512 | 3360.15 | 4038.23 | 165.60 | 0.83× |
| Qwen2.5-0.5B IQ1_S | tg128 | 203.03 | 181.24 | 9.00 | 1.12× |
| Qwen2.5-1.5B Q5_K_M | pp512 | 1071.72 | 1386.21 | — | 0.77× |
| Qwen2.5-1.5B Q5_K_M | tg128 | 108.93 | 89.71 | — | 1.21× |

**Вердикт:** функциональные критерии ТЗ выполнены; цель «pp512 ≥ +15–30 % к Vulkan» —
**не достигнута** (HIP на prefill в 0.76–0.83× от Vulkan); tg128 в норме для IQ1_S и
1.5B Q5_K_M, хуже для Q8_0. Подробный разбор — [docs/08](docs/08-final-report.md) §13,
[docs/11](docs/11-diary.md) записи 11–13.

## Быстрый старт (нужна уже собранная сборка)

Здесь проверяется только работоспособность **уже собранной** HIP-сборки
(`$env:VEGA_ROOT\build\hip`) на модели GGUF. Если сборки нет — сначала раздел
«Сборка с нуля» ниже. Ничего из этого **не проверялось на чужом компьютере** — только
на одной карте и одном драйвере (см. [RELEASE.md](RELEASE.md)).

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
$env:VEGA_ROOT = 'N:\vega-hip'          # каталог с build\, rocm-7.2.1\, models\
. .\scripts\hip-env.ps1                  # PATH + ROCBLAS_TENSILE_LIBPATH + проверка драйвера/шима

# 1) карта видна рантайму:
& "$env:VEGA_ROOT\build\hip\bin\llama-cli.exe" --list-devices
#   ROCm0: Radeon RX Vega (8176 MiB, 8048 MiB free)

# 2) простейшее ядро a+b (exit 0, RESULT: OK):
powershell -ExecutionPolicy Bypass -File .\scripts\hip-kernel-bringup.ps1

# 3) llama.cpp end-to-end (exit 0, ответ совпадает с CPU):
powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1
```

## Сборка с нуля

Порядок (Windows x64, без прав администратора):

1. **llama.cpp v1.2.0.** Клонируйте в `$env:VEGA_ROOT\src\llama.cpp` (именно этот путь
   по умолчанию использует `scripts/build-gfx900-mmq.ps1`):
   `git clone https://github.com/ggml-org/llama.cpp "$env:VEGA_ROOT\src\llama.cpp"`,
   затем `git -C "$env:VEGA_ROOT\src\llama.cpp" checkout 7b923e6` (это тег v1.2.0).
   В upstream нет ветки `vega-gfx900` — в этом
   проекте она создавалась локально: коммиты `7de3b7f`, `e7dc1b7` (позже `c66785f`) —
   это ровно `7b923e6` **+ наш патч**. Если в логах проекта/QA встречается `e7dc1b7`,
   речь о локальной сборке v1.2.0 с патчем, а не об upstream-коммите.
2. **Патч** (путь к патчу абсолютный: `git -C <llama.cpp>` иначе не найдёт файл):
   `git -C "$env:VEGA_ROOT\src\llama.cpp" apply "$PWD\patches\0001-hip-gfx900-diagnostics.patch"`.
   Проверка применимости к чистому v1.2.0: `git apply --check` → `1 file changed,
   19 insertions(+)`.
   В логах проекта встречается локальный коммит `e7dc1b7` — там патч был ещё
   18-строчным; в релизном патче 19 строк (правка текста подсказки).
3. **Зависимости и SDK:** `scripts/fetch-deps.ps1` (ROCm wheels 7.2.1, официальные
   сборки llama.cpp, модели Qwen2.5-1.5B Q5_K_M **и Qwen2.5-0.5B Q8_0** для smoke-теста)
   и при необходимости `scripts/fetch-rocm.ps1 -Version 7.1.1`. Компилятор и CMake/Ninja
   эти скрипты **не ставят** — см. «Требования».
4. **Прослойка:** `shim/build-shim.ps1` → `shim/out/amdhip64_7.dll`. Исходник
   генерируется `python shim/gen_shim.py` (офлайн, заголовки HIP 5.7.1/7.2.1 лежат в
   `shim/headers/`); готовый `amdhip64_7_shim.c` закоммичен.
5. **Сборка llama.cpp:** `scripts/build-gfx900-mmq.ps1` — собирает `ggml-hip` с
   `-mcode-object-version=4 --no-offload-compress -DGGML_CUDA_FORCE_MMQ` и копирует
   шим в `build\hip\bin`.
6. **Проверки:** `scripts/hip-kernel-bringup.ps1` (ядро a+b) и
   `scripts/hip-llamacpp-smoke.ps1` (устройство, llama-bench и сверка greedy-ответа GPU
   с CPU-эталоном `tests/expected/qwen2-0.5b-q8_0-hello.txt`; при расхождении — exit 1).

## Требования

- Windows 10/11 x64; GPU gfx900 (RX Vega 56/64); драйвер Adrenalin с HIP 5.7 runtime в
  `C:\Windows\System32` (проверено на 31.0.21927.6001).
- **MSVC + Windows SDK.** `fetch-deps.ps1` их не скачивает. Варианты:
  * **Visual Studio Build Tools 2022** с workload «Desktop development with C++» +
    Windows SDK 10.0.26100: `scripts/env.ps1` находит их автоматически (vswhere /
    стандартные каталоги `C:\Program Files (x86)\Microsoft Visual Studio` и
    `C:\Program Files (x86)\Windows Kits\10`);
  * **портативный MSVC** (как в этом проекте): распаковка в
    `N:\toolchain\msvc` (ожидается
    `N:\toolchain\msvc\Contents\VC\Tools\MSVC\<ver>\bin\Hostx64\x64\cl.exe`) и
    Windows SDK в `N:\toolchain\winsdk\c`; эти пути зашиты в `scripts/env.ps1` —
    при другой раскладке поправьте `$portableRoot` / `$roots`.
- **CMake ≥ 3.24 и Ninja** — `fetch-deps.ps1` их не скачивает. Либо установите (pip/VS),
  либо используйте портативные из `N:\toolchain` (как в этом проекте); `build-gfx900-mmq.ps1`
  вызывает `cmake`/`ninja` из `PATH`.
- Python 3.10+ — для `scripts/hip_probe.py` и `shim/gen_shim.py` (диагностика и
  кодогенерация; для самой сборки не требуется).

## Статус v1.0.0

| Направление | Статус | Где |
|---|---|---|
| HIP runtime на gfx900 (драйверный 5.7) | ✅ видит карту, исполняет ядра | `docs/11` записи 6–7, `scripts/hip-kernel-bringup.ps1` |
| llama.cpp на HIP (прослойка + cov4 + FORCE_MMQ) | ✅ работает, ubatch 512, ответы = CPU | `docs/11` записи 9–11, `scripts/hip-llamacpp-smoke.ps1` |
| FlashAttention | ✅ `-fa on`/`auto` работают; ⚠️ `-fa off` при ubatch > 8 падает (rocBLAS `Bljk`) | `docs/08` §13, `notes/release-qa-report.md` |
| VRAM | ✅ Q8_0 0.5B + ctx 32768 ≈ 992 MiB (≤ 7.1 ГБ) | `docs/08` §13, `results/release-vram-verbose.txt` |
| rocBLAS/Tensile gfx900 | ⚠️ ядра собраны (2718), `sgemm` TT/NT OK; класс `T,N` не диспатчится → рабочий путь MMQ | `docs/07`, `docs/11` записи 12–13 |
| Baseline 2 (Vulkan) | ✅ рабочий альтернативный GPU-путь, быстрее на prefill | `docs/03`, `docs/05` |
| Сторонний софт (LM Studio и др.) | ⚠️ свой runtime не подхватит фикс; используйте Vulkan или наш `llama-server` | `docs/12` |
| Perplexity на HIP | ⚠️ **не измерялась** (−0.31 % / −1.34 % — это Vulkan, не HIP) | `docs/05` §4 |

## Структура

```
docs/
  00-environment-audit.md     аудит железа/драйвера/тулчейна
  01-stage1-hip-runtime.md    проверка HIP runtime и rocBLAS-поддержки gfx900 (итерация 1)
  02-architecture.md          карта gfx900-поддержки в llama.cpp v1.2.0
  03-test-report.md           отчёт о тестировании (итерация 1)
  04-runtime-recheck.md       перепроверка runtime 7.2.1 / 7.1.1 / 6.4.4-эпоха
  05-bench-gap.md             матрица Vulkan, IQ1_S, истинный CPU-PPL, ловушка -ngl 0
  06-hip-build.md             сборка GGML_HIP=ON под gfx900: обойдённые дефекты, смоуки
  07-rocblas-gfx900.md        rocBLAS/Tensile для gfx900: пайплайн и результаты
  08-final-report.md          ИТОГОВЫЙ отчёт + финальная приёмка v1.0.0 (§13)
  09-review.md                независимое ревью пакета (BLOCKER нет)
  10-review-fixes.md          что исправлено по итогам ревью
  11-diary.md                 дневник bring-up: карта → ядро → llama.cpp → корректность → скорость
  12-usage-persistence.md     перманентность окружения, запуск, сторонний софт
tests/
  add_arrays.hip              простейшее ядро a+b (компилируется под gfx900)
shim/
  README.md                   зачем прослойка, как устроена, как собрать
  gen_shim.py                 генератор amdhip64_7_shim.c (офлайн, из заголовков в headers/)
  headers/                    HIP 5.7.1 и 7.2.1 hip_runtime_api.h (MIT, AMD)
  build-shim.ps1              сборка amdhip64_7.dll
  amdhip64_7_shim.c           сгенерированный исходник прослойки
scripts/
  env.ps1                     окружение: портативный MSVC + Windows SDK + ROCm/HIP
  fetch-deps.ps1              ROCm wheels 7.2.1, сборки llama.cpp, модель
  fetch-rocm.ps1              портативная установка ROCm (7.1.1/7.2/7.2.1/6.4.4)
  verify-stack.ps1            предполётная проверка стека
  build-gfx900-mmq.ps1        сборка рабочего конфига (cov4 + --no-offload-compress + FORCE_MMQ) + шим
  build-llama.ps1             сборка llama.cpp (cpu / hip gfx900 / vulkan)
  build-hip-artifacts.ps1     HIP-сборка с патчем + смоуки на 7.2.1 и 7.1.1
  build-all.ps1               полный конвейер
  build-rocblas-gfx900.ps1    TensileLibrary_gfx900 (Plan/Tensile/Full)
  bench.ps1                   llama-bench / llama-perplexity + VRAM
  bench-matrix.ps1            матрица замеров
  hip_probe.py                проверка HIP runtime без компилятора (ctypes)
  hip-env.ps1                 окружение для запуска HIP-сборок
  hip-kernel-bringup.ps1      bring-up ядра на драйверном HIP 5.7
  hip-llamacpp-smoke.ps1      запуск llama.cpp через прослойку (устройство → bench → сверка ответа с CPU)
patches/
  0001-hip-gfx900-diagnostics.patch   диагностика «0 HIP-устройств» с подсказкой про gfx900
notes/                        отчёты: FORCE_MMQ, Tensile, rocBLAS end-to-end, release QA
results/                      сырые логи замеров (текстом)
```

## Ограничения

* **Производительность:** Vulkan на prefill быстрее HIP (0.76–0.83×); причина — у gfx900
  нет dp4a/матричных ядер, MMQ-путь эмулирует их через `v_mul_i32_i24`.
* **rocBLAS-путь:** Tensile-ядра gfx900 собраны и принимаются, но нужный llama.cpp
  класс `T,N` (`Bljk`) не диспатчится — prefill идёт через MMQ.
* **FlashAttention:** `-fa off` при ubatch > 8 падает в rocBLAS; используйте `auto`/`on`
  (по умолчанию `auto`) или `-ub 8` с `-fa off`.
* **Драйвер:** нужен Adrenalin с HIP 5.7 runtime в System32 (проверено на
  31.0.21927.6001); обновление драйвера может заменить рантайм.
* **Сторонний софт:** LM Studio и подобные со своим llama.cpp-рантаймом фикс не
  подхватят — используйте Vulkan-бэкенд или наш `llama-server` (OpenAI API).
* **Perplexity на HIP не измерялась.** −0.31 % (8 чанков) и −1.34 % (IQ1_S, 1 чанк) —
  результаты **Vulkan**-пути; PPL-критерий ТЗ «≤ 0.1 % к CPU» формально не подтверждён
  ни для одного GPU-пути на этой машине.
* **Кванты:** проверены Q8_0, Q5_K_M, IQ1_S; посимвольное совпадение с CPU — Q8_0 и
  IQ1_S. «Полный quant support» не заявляется, `test-backend-ops` не прогонялся.
* **F16 / BF16 / IQ1_M при ubatch > 8**: FORCE_MMQ не спасает (MMQ только для квантованных
  типов) — такие matmul уходят в rocBLAS и, вероятно, падают; обход — `-ub 8`.
* Стенд аппаратно нестабилен под длительной нагрузкой (MCE/Kernel-Power 41); замеры
  выполнены с `-t 2` — это влияет на абсолютные tg-цифры.

## Лицензия

**MIT** — весь код и документация репозитория (см. [LICENSE](LICENSE), SPDX-заголовки
в исходниках). Сторонние компоненты — тоже MIT: HIP-заголовки AMD и llama.cpp;
уведомления — [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Сторонние компоненты (llama.cpp, ROCm/rocBLAS/Tensile) —
MIT и в архив не входят.
