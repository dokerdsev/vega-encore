# 02 — Архитектура gfx900 в llama.cpp v1.2.0: что уже есть и чего не хватает

Ключевой вывод: **большая часть «Этапа 2–4» ТЗ уже реализована в upstream
llama.cpp** (коммит `7b923e6`, тег v1.2.0). Ниже — карта соответствия требований ТЗ
и реального кода. Это важно, потому что менять ядра под gfx900 не требуется; блокер
находится уровнем ниже — в HIP runtime (см. `01-stage1-hip-runtime.md`).

## 1. Идентификация архитектуры и wave64

| Требование ТЗ | Код llama.cpp v1.2.0 |
|---|---|
| gfx900 = Vega 10, wave64 | `ggml/src/ggml-cuda/common.cuh:64` — `GGML_CUDA_CC_VEGA (OFFSET_AMD + 0x900)` |
| Физический размер волны 64 | `common.cuh:236` — `ggml_cuda_get_physical_warp_size()` возвращает 64 для `__GFX9__`/`__GFX8__` |
| Логический `WARP_SIZE` | `common.cuh:39` — `#define WARP_SIZE 32`; редукции/шаффлы используют `width <= 64` и физический размер волны (`common-reduce.cuh:48,123`) |
| Определение cc по `gcnArchName` | `ggml-cuda.cu:442` — `ggml_cuda_parse_id(prop.gcnArchName)`; в логе печатается `Wave Size: %d` |
| Число CU (56) | `ggml-cuda.cu:431` — `nsm = prop.multiProcessorCount`; используется в stream-k/выборе конфигураций |

## 2. Отключение DP4A/dot2/dot4 на gfx900

| Требование ТЗ | Код |
|---|---|
| Не использовать MMQ для плотных матриц на gfx900 | `mmq.cu:525-530`: «gfx900 (Vega 10), gfx909, and gfx90c lack native dp4a, losing to dequant + hipBLAS for dense matrices; keep MMQ only for MoE» → `return n_experts > 0;` |
| MMQ для MoE | там же: при `n_experts > 0` MMQ остаётся |
| Отдельные GCN-тaйлы MMQ | `mmq-config.cuh:146-147` → `mmq-config-gcn.cuh` (тайлы 256/512, J=64/128) |
| GCN-специфика в MMQ | `mmq.cuh:868-874` («GCN wave64 needs the full MMQ thread count»), `mmq.cuh:1082-1083,1137-1138` (stream-k, fixup) |

Это ровно то архитектурное решение, которое ТЗ требует «зафиксировать»: на gfx900
плотный prefill идёт через dequant → hipBLAS, а MMQ остаётся для MoE.

## 3. MMVQ (decode) для GCN

| Требование ТЗ | Код |
|---|---|
| Отдельная таблица параметров MMVQ для GCN | `mmvq.cu:105` (`MMVQ_PARAMETERS_GCN`), `mmvq.cu:126-127`, `157-158` |
| Выбор таблицы по cc | `mmvq.cu:538` — `table_id == MMVQ_PARAMETERS_GCN` |

## 4. Форматы

| Формат | Поддержка в ggml-cuda v1.2.0 |
|---|---|
| FP16 | нативный путь; для gfx900 плотные матрицы уходят в hipBLAS (`mmq.cu:528`) |
| BF16 | `vendors/hip.h` подключает `hip/hip_bf16.h`; конвертации/редукции с BF16 есть (`allreduce.cu`), отдельного «повисшего» типа нет |
| Q4_0 / Q8_0 / Q5_K_M | dequantize + vec_dot + MMQ-шаблоны; на gfx900 MMQ только MoE, иначе dequant+hipBLAS |
| IQ1_S / IQ1_M | `convert.cu:228-238` — `dequantize_block_iq1_s` / `dequantize_block_iq1_m`; `convert.cu:390-405` — row-функции; `convert.cu:567-570` — регистрация типов |

То есть IQ1_* на gfx900 обслуживаются тем же путём «dequantize → hipBLAS», что и
остальные кванты; отдельный MMQ-путь для IQ1_M не нужен, пока работает hipBLAS.

## 5. FlashAttention на GCN

| Требование ТЗ | Код |
|---|---|
| Учёт GCN при выборе FA-ядер | `fattn.cu:304` — `if (GGML_CUDA_CC_IS_GCN(cc))` |
| Ограничения LDS/ресурсов | конфигурации FA выбираются по `smpbo` (sharedMemPerBlock) в `fattn.cu`; при нехватке — обычное внимание |

## 6. Чего в upstream нет (и что пришлось бы делать, если бы HIP работал)

1. **Проверка бюджета WDDM перед аллокацией** (ТЗ, этап 4.2). В llama.cpp есть
   только `hipMemGetInfo`-подобные проверки при загрузке модели; отдельного
   `D3DKMTQueryVideoMemoryInfo` нет.
2. **Явный порог `ubatch` для гибридного выбора** — сейчас выбор MMQ/hipBLAS
   зашит эвристикой по `n_experts`, `ne11` и типу (см. `mmq.cu:460-538`), а не
   конфигурируется пользователем.
3. **Логирование «тихих» откатов** — частично есть (`GGML_LOG_WARN`), но не для
   всех переходов dequant↔MMQ.
4. **Сборка rocBLAS/Tensile под gfx900** — не нужна llama.cpp как коду, но нужна
   этому пути исполнения: hipBLAS-библиотека в HIP SDK **не содержит ни одного
   gfx900-ядра**. Это проверено измерением состава поставки (647 ядер в 7.2.1 и 851
   в 6.4.4-эпохе, gfx900 — 0; `docs/04-runtime-recheck.md` §3). Практический план
   сборки/подключения — `docs/07-rocblas-gfx900.md`.

## 7. Вывод

Если бы HIP runtime на Windows поддерживал gfx900, проект сводился бы к:

* сборке llama.cpp с `-DGGML_HIP=ON -DGPU_TARGETS=gfx900`;
* проверке, что `rocblas.dll` содержит gfx900-Tensile-ядра (иначе — сборка
  rocBLAS/Tensile под gfx900, этап 1 ТЗ);
* добавлению WDDM-бюджет-чека и настраиваемого порога ubatch (пункты 6.1–6.2).

Ядерные патчи (half2-распаковка, LDS-тайлы, wave64-редукции) **не требуются**:
они уже в upstream и покрывают gfx900.
