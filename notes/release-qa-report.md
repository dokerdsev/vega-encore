# Release QA — v1.0.0 (прогон субагентом на той же машине, «свежий взгляд»)

> **Historical report.** References to \docs/NN\ point to engineering notes that
> were removed from the public repository; see \docs/development-story.md\.


Оговорка: прогон выполнялся субагентом на той же машине и драйвере, что и разработка;
на чужом компьютере сборка не проверялась.

Примечание: упомянутый в логах `e7dc1b7` — локальный коммит ветки `vega-gfx900`
(upstream `7b923e6` v1.2.0 + наш патч); в upstream его нет.

Дата: 2027-01-01. Аудит: git HEAD `37c638d` (репо правилось параллельно; zip `release/` собран ДО
последнего коммита). Стенд: RX Vega 56 gfx900, Adrenalin 31.0.21927.6001, HP 5.7 (`amdhip64.dll
10.0.3584.0`), HIP-сборка `e7dc1b7` FORCE_MMQ, Vulkan b13805, `-t 2`, один GPU-джоб.
## Вердикт на момент прогона: НЕ готов к публикации как есть
Работоспособность **подтверждена** (ядро, llama.cpp, FA, VRAM, server, корректность), но пакет содержит
**самопротиворечащую документацию** и **устаревший релизный архив**. Блокеры B1–B4, B7.

> **Резолюция (после прогона).** Все блокеры, найденные этим прогоном, исправлены до
> публикации: противоречия в `docs/08` убраны, README переписан, `docs/13` переименован
> в `docs/12`, архив пересобран из HEAD и сверен по SHA256, добавлеΓы `gen_shim.py`,
> `THIRD_PARTY_NOTICES.md`, CPU-эталон в smoke. Актуальный статус — `RELEASE.md` и
> `notes/release-review.md` (повторное ревью изменений).
## 1. Fresh-user quick start (новый процесс WinPS 5.1, по docs/12)
| Шаг | Ожидание | Факт | Итог |
|---|---|---|---|
| `. .\scripts\hip-env.ps1` (docs/12:33) | env задан | **UnauthorizedAccess**: политика Undefined→Restricted, переменные НЕ выставлены | ⚠️ |
| `llama-cli --list-devices` | ROCm0 Vega | exit 0, `ROCm0: Radeon RX Vega (8176 MiB, 8048 MiB free)` | ✅ |
| `hip-kernel-bringup.ps1` | exit 0, a+b | exit 0, `hipGetDeviceCount -> 1`, `RESULT: OK (0/1024 mismatches)` | ✅ |
| `hip-llamacpp-smoke.ps1` | exit 0, bench+ответ | exit 0, pp8 1005.37 / tg8 189.99, `Hello! How can I assist you today?` | ✅ |

`list-devices` работает и без env (DLL co-located) — но документированная команда шумит ошибкой.
## 2. Матрица приёмки (мой прогон; `-p 512 -n 128 -r 3 -t 2`, default ub 512)
| Тест | HIP | Vulkan | CPU | HIP/Vulkan | HIP/CPU |
|---|---:|---:|---:|---:|---:|
| 0.5B Q8_0 pp512 | 3102.48 ± 4.86 (r1 3085.24) | 3887.39 ± 147.35 | 102.30 ± 4.19 | **0.80×** | 30× |
| 0.5B Q8_0 tg128 | 182.09 ± 17.22 (r1 190.17) | 233.71 ± 5.45 | 32.02 ± 4.75 | **0.78×** | 5.7× |
| 0.5B IQ1_S pp512 | 3322.12 ± 9.21 | 4056.51 ± 219.01 | 178.30 ± 1.59 | **0.82×** | 18.6× |
| 0.5B IQ1_S tg128 | 199.67 ± 4.20 | 175.95 ± 3.17 | 8.80 ± 0.70 | **1.13×** | 22.7× |
| 1.5B Q5_K_M pp512 | 1052.77 ± 6.07 | 1383.32 ± 6.91 | 57.69 ± 1.73 | **0.76×** | 18.2× |
| 1.5B Q5_K_M tg128 | 114.78 ± 1.18 | 113.74 ± 2.52 | 13.86 ± 1.56 | **1.01×** | 8.3× |

**Цель ТЗ pp512 ≥ +15–30 % к Vulkan — НЕ достигнута** (HIP 0.76–0.83×, на 17–24 % медленнее).
tg128 ≥ ±0 %: да для IQ1_S (+13 %) и Q5_K_M (+1 %), НЕТ для Q8_0 (−22 %). Цифры воспроизводят
`docs/08:293-298` в пределах 10 % (кроме CPU pp512: 102–133, стенд шумный). Оговорка: HIP e7dc1b7
vs Vulkan b13805 — сравнение кросс-версионное.
## 3. VRAM, FA, server, корректность (HIP)
`system_info: ... ROCm : FORCE_MMQ = 1 | NO_VMM`; device total 8176 MiB. Q8_0 `-v`, ctx 2048:
`ROCm0 model buffer size = 500.84 MiB`, `KV buffer = 24.00 MiB`, `compute buffer = 37.51 MiB`,
`ROCm_Host compute = 9.02 MiB` → **≈572 MiB**; ctx 32768 (default): 500.84 + `KV 384.00` + 67.51 +
39.02 + 0.58 → **≈992 MiB**. Пик ≤ ~1.0 GB, бюджет 7.1 GB соблюдён с запасом ≥7×. ✅

`-fa`: default auto работает; `-fa on` exit 0, ответ корректен. **`-fa off` при default ub 512 —
краш**, exit `-1073740791`, `CUBLAS_STATUS_INTERNAL_ERROR` в `ggml_cuda_mul_mat_cublas_impl` /
`hipblasGemmBatchedEx(T,N)` (rocBLAS `Bljk`, diary 13); `-fa off -ub 8` работает → при ub>8 FA
**обязательна**, нигде не задокументировано. ⚠️

`llama-server`: `/health` = ok, `/v1/chat/completions` → `Hi.`, prompt eval 674 t/s (GPU) — claim
docs/12:55 и docs/10:43 подтверждён. Корректность: greedy Q8_0 HIP = CPU = `Hello! How can I assist you today?`.
## Must-fix (блокеры)
1. **B1 `docs/08-final-report.md:10-16, 37, 39, 52-53, 185`** — «HIP на gfx900 не может быть запущен»
   противоречит §13 того же файла (284-319) и фактам. Переписать §1/§2/§3.1/§7/§10.
2. **B2 `README.md`** — L59/L75 литеральные `` `r`n `` ломают блок структуры; L86 релиз-баннер вставлен
   **внутрь** ```powershell (L83-104) → битый front page. Плюс устаревшие противоречия: L20, L23, L37,
   L90 («ожидаемо exit 2»), L106-114 (ревью с неверным вердиктом), L116-121.
3. **B3 `release/vega-encore-v1.0.0.zip`** — собран до HEAD: внутри `docs/13-usage-persistence.md`,
   нет `docs/12`, нет `notes/release-qa-report.md` (ссылки: RELEASE.md:78, README:86), мусор
   `results/_tmp.json`, `SHA256SUMS` устарел. Пересобрать после freeze.
4. **B4** переименование доки не завершено: `docs/12-usage-persistence.md:1` — заголовок «# 13»;
   `RELEASE.md:17,65` ссылаются на несуществующий `docs/13`.
5. **B5** ограничение FA не задокументировано (RELEASE.md:34 звучит как «FA опциональна»).
6. **B6 приватность**: `C:\Users\<user>` в 5 tracked-файлах (`notes/tensile-gfx900-report.md:42`,
   `results/hip-artifacts-run.txt`, `hip-bench-57-ub8.txt`, `hip-probe-7.2.1.txt`, `review-rocblas-full.txt`);
   в дереве лишние `projectNo1.zip`, `amdhip64_7_shim.obj`.
7. **B7 воспроизводимость**: ни один скрипт не собирает рабочую конфигурацию —
   `scripts/build-hip-artifacts.ps1` не добавляет `-mcode-object-version=4 --no-offload-compress` и
   `-DGGML_CUDA_FORCE_MMQ`, не копирует shim; RELEASE.md:25-26 («всё собирается скриптами») — неверно.
8. **B8 скрипты вводят в заблуждение**: `scripts/hip-kernel-bringup.ps1:94` печатает ложное
   «llama.cpp ... несовместим»; `scripts/hip-llamacpp-smoke.ps1:7,17` дефолт `-ub 8` + устаревшее
   объяснение про rocBLAS — противоречит README:15 «без ограничений по ubatch».
## Прочие пробелы (не блокеры)
- README «Быстрый старт» не содержит шагов запуска HIP; docs/12 требует dot-source без Bypass (см. §1);
  `docs/12:25` `setx PATH "$env:PATH;..."` обрезает PATH до 1024 симв. и тащит machine-PATH в user.
- `CHANGELOG.md:36` «llama-server ... нагрузочно не проверялся» vs `docs/10:43`; функционально проверен.
- `docs/08:276` опечатка `g64` вместо `tg64`; атрибуция llama.cpp (MIT) для `patches/` отсутствует.

Сырые логи: `results/qa-*.txt` (копии в `N:\vega-hip\results`). Ограничения: `-t 2`, один прогон,
стенд чувствителен к нагрузке; репо менялось во время аудита.
