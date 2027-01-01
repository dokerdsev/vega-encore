# Changelog — Vega Encore

Формат: [Keep a Changelog](https://keepachangelog.com/ru/1.1.0/), версии по SemVer.

## [1.0.0] — 2027-01-01

Первый публичный релиз. Итог: llama.cpp **работает** на RX Vega 56 (gfx900) под
Windows через драйверный HIP 5.7 runtime.

### Added
- `shim/gen_shim.py` — генератор исходника прослойки с обоими HIP-заголовками
  (5.7.1 и 7.2.1) в `shim/headers/`; кодогенерация воспроизводима офлайн.
- `THIRD_PARTY_NOTICES.md` — копирайты и тексты лицензий AMD (HIP-заголовки),
  llama.cpp (патч), ROCm/rocBLAS/Tensile.
- Прослойка `amdhip64_7.dll` (shim/): переадресация 554 экспортов системного HIP 5.7
  в имена, которые ждут бинарники HIP SDK 7.x, плюс собственная
  `hipGetDevicePropertiesR0600` (перекладка полей 5.7→R0600) и `hipExtGetLastError`.
  Генератор `gen_shim.py`, скрипт сборки `shim/build-shim.ps1`, проверка через ctypes.
- Скрипты: `hip-env.ps1` (окружение запуска), `hip-kernel-bringup.ps1` (import-lib из
  System32 → компиляция gfx900 cov4 → запуск ядра), `hip-llamacpp-smoke.ps1`
  (устройство → bench → greedy-ответ).
- Дневник bring-up `docs/11-diary.md` (записи 0–13): карта → ядро → llama.cpp →
  корректность → скорость → FORCE_MMQ → Tensile → rocBLAS end-to-end.
- `docs/12-usage-persistence.md`: что перманентно, что задаётся на запуск, `setx`,
  сторонний софт (LM Studio и т.п.).
- Тест `tests/add_arrays.hip` — простейшее ядро `a+b` с проверкой против CPU.
- Отчёты `notes/`: FORCE_MMQ, Tensile gfx900, rocBLAS end-to-end, release QA.
- Патч `patches/0001-hip-gfx900-diagnostics.patch` (+18 строк) для llama.cpp v1.2.0.

### Changed
- Сборка llama.cpp: `-mcode-object-version=4 --no-offload-compress` обязательны для
  драйверного HIP 5.7 (code object v5/v6 не принимаются для gfx900).
- Для prefill с ubatch > 8 — `-DGGML_CUDA_FORCE_MMQ` (rocBLAS-путь падает на TN/Bljk).

### Fixed
- Диагностика «нет устройства»: подтверждено, что портативные wheels ROCm 7.x gfx900
  не поддерживают, а драйверный HIP 5.7 — поддерживает (исправлен прежний вывод).
- `0xC0000135`/err=127 при загрузке 7.x-библиотек: причиной были отсутствующие экспорты,
  закрыто прослойкой.
- Kernel launch `shared object initialization failed`: code object v6 → v4.
- rocBLAS `TensileLibrary.dat not found`: ядра gfx900 сгенерированы (2718) и
  принимаются rocBLAS (TT/NT), см. `notes/tensile-gfx900-report.md`.

### Known issues
- Perplexity на HIP **не измерялась**; −0.31 % / −1.34 % относятся к Vulkan-пути.
- F16/BF16/IQ1_M при ubatch > 8 уходят в rocBLAS (FORCE_MMQ их не перехватывает) и,
  вероятно, падают — обход `-ub 8`.
- Проверено на одной машине/карте/драйвере; на чужом компьютере сборка не проверялась.
- rocBLAS `T,N` (Bljk) класс не диспатчится на этой связке — рабочий путь MMQ.
- Цель ТЗ «pp512 ≥ +15–30 % к Vulkan» не достигнута: HIP 0.77–0.83× от Vulkan на
  prefill; decode — на уровне/быстрее (см. `RELEASE.md`, `docs/08`).
- PPL-критерий «≤0.1 %» формально не подтверждён (−0.31 % на 8 чанках, `docs/05`).
- `llama-server` собран, но нагрузочно не проверялся.
