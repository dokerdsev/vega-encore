# 12 — Как это запускать: перманентность, окружение, сторонний софт

Короткий ответ на два вопроса: «перезапускать каждый раз?» и «заработает ли в LM Studio
и другом стороннем ПО?».

## 1. Что перманентно, а что нужно на каждый запуск

| Компонент | Где живёт | Перманентно? |
|---|---|---|
| Драйверный HIP 5.7 runtime | `C:\Windows\System32\amdhip64.dll` (ставится драйвером Adrenalin) | ✅ переживает перезагрузки; ⚠️ **обновление драйвера может заменить/убрать** — после апдейта проверить заново |
| Прослойка `amdhip64_7.dll` | `shim\out\amdhip64_7.dll`, копируется в `build\hip\bin` | ✅ файл на диске; ничего пересобирать не надо |
| Tensile-ядра gfx900 | `N:\vega-hip\tensile-gfx900\full-out\library` | ✅ файлы на диске |
| Сборки llama.cpp | `N:\vega-hip\build\hip` (FORCE_MMQ), `N:\vega-hip\build\hip-rocblas` (rocBLAS), `baseline\*` | ✅ |
| `PATH` (bin + ROCm libs) | переменная окружения процесса | ❌ на каждый запуск, но легко сделать постоянной |
| `ROCBLAS_TENSILE_LIBPATH` (для rocBLAS-пути) | переменная окружения процесса | ❌ на каждый запуск, можно `setx` |
| `ROCBLAS_USE_HIPBLASLT=0` | переменная окружения процесса | ❌ на каждый запуск (иначе hipblaslt без ядер gfx900) |

**Вывод:** пересобирать/переустанавливать каждый раз не нужно. Нужно только, чтобы при
запуске `llama-cli/bench/server` были: (а) DLL рядом с exe или в `PATH`, (б) переменные
окружения. Это делает один скрипт — `scripts/hip-env.ps1` (dot-source), или постоянные
пользовательские переменные:

```powershell
# один раз на пользователя (без прав администратора):
setx PATH "$env:PATH;N:\vega-hip\build\hip\bin;N:\vega-hip\rocm-7.2.1\_rocm_sdk_libraries_custom\bin;N:\vega-hip\rocm-7.2.1\_rocm_sdk_core\bin"
setx ROCBLAS_TENSILE_LIBPATH "N:\vega-hip\tensile-gfx900\full-out\library"
setx ROCBLAS_USE_HIPBLASLT "0"
```

Ярлык/обёртка для запуска (то же, что делает `hip-env.ps1`):

```powershell
. .\scripts\hip-env.ps1
N:\vega-hip\build\hip\bin\llama-cli.exe -m <model.gguf> -ngl 99 -t 2 -p "Hello" -n 16
```

Проверка окружения: `scripts/hip-kernel-bringup.ps1` (ядро a+b) и
`scripts/hip-llamacpp-smoke.ps1` (llama.cpp end-to-end) — обе должны вернуть exit 0.

## 2. Стороннее ПО (LM Studio, KoboldCpp, Open WebUI и т.п.)

Важно понимать: наш HIP-путь — это **наши собственные бинари llama.cpp**, собранные
специально под gfx900:
* device-код с `-mcode-object-version=4` (иначе драйверный HIP 5.7 падает);
* прослойка `amdhip64_7.dll` (перекладка ABI 5.7↔7.x);
* `-DGGML_CUDA_FORCE_MMQ` или Tensile-ядра gfx900 для prefill с батчем > 8.

Любое чужое приложение со **своим** llama.cpp-рантаймом этого не имеет, поэтому:

| Приложение | HIP на gfx900 «из коробки» | Почему |
|---|---|---|
| **LM Studio** (Windows) | ❌ нет | свой runtime (Vulkan/CPU; ROCm-бэкенд для Windows не поддерживает gfx900), чужая сборка `ggml-hip.dll` без шима/cov4/MMQ-Tensile |
| KoboldCpp / llama.cpp-форки | ❌ нет (если не пересобрать) | нужна пересборка с нашими флагами + шим |
| **Vulkan-бэкенд** (LM Studio, llama.cpp) | ✅ да | Vulkan-драйвер карту видит; это путь без наших патчей (`docs/03`, `docs/05`) |
| Наш **`llama-server.exe`** (OpenAI-совместимый API) | ✅ да | это наша сборка; к серверу можно подключить любого клиента (Open WebUI, SillyTavern, свой код) |

Практические варианты для стороннего софта:
1. **Vulkan**: если приложение умеет Vulkan и даёт выбрать GPU — это самый простой путь,
   без наших патчей (на этом стенде Vulkan работает и даёт ×20 к CPU).
2. **Наш `llama-server.exe`**: запускаем сервер на gfx900 (HIP) и подключаем клиентов по
   OpenAI API (`http://127.0.0.1:8080/v1`). LM Studio как клиент к внешнему серверу не
   подключается, но Open WebUI / SillyTavern / любые API-клиенты — да.
3. **Подменить runtime в LM Studio** теоретически можно (каталог runtime/бэкендов), но
   LM Studio проверяет/обновляет свои пакеты, ABI и layout у них свои — не проверено и
   хрупко, гарантий нет.

Оговорка про будущее: gfx900 (Vega 10) выпадает из поддержки AMD — новые драйверы/ROCm
могут убрать HIP-рантайм из System32. Тогда наш путь деградирует до Vulkan, пока
драйвер не откатить. Всё это проверено на драйвере Adrenalin 31.0.21927.6001.

## 3. Если нужно перенести на другую машину

Нужны: тот же драйвер (или совместимый с HIP 5.7 в System32), `shim/`, ядра Tensile
(`N:\vega-hip\tensile-gfx900\full-out\library`), и наши сборки llama.cpp. Либо собственные:
`docs/06` (сборка), `docs/11` (последовательность bring-up), `scripts/` (автоматизация).
