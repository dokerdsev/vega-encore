# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# build-rocblas-gfx900.ps1 — получение TensileLibrary_gfx900 (этап 1 ТЗ) и rocblas.dll для gfx900.
#
# ЗАЧЕМ. hipBLAS/rocBLAS из HIP SDK для Windows не содержит ни одного Tensile-ядра
# gfx900 (в 7.2.1 есть только gfx1100/1101/1102/1150/1151/1200/1201, см.
# notes/tensile-gfx900-report.md). Без gfx900-ядер rocblas_hgemm на Vega 10 либо
# упадёт, либо уйдёт в неэффективный fallback. ТЗ (этап 1) требует собрать
# rocBLAS/Tensile под gfx900 с отключёнными dot2/dot4.
#
# ДВЕ ЧАСТИ ЗАДАЧИ:
#   * Tensile-ядра (TensileLibrary_gfx900 + Kernels.so-*.gfx900.hsaco) — можно
#     генерировать на Windows из исходников rocBLAS/Tensile силами Python + clang
#     из HIP SDK; готовая библиотека подключается к штатному rocblas.dll через
#     переменную ROCBLAS_TENSILE_LIBPATH. Это режим -Mode Tensile.
#   * Сам rocblas.dll — upstream-сборка на Windows не поддерживается (сборочная
#     система rocBLAS рассчитана на Linux: bash-скрипты, ld.lld, .so). Поэтому
#     -Mode Full честно завершается с кодом 2 и печатает Linux-рецепт: собрать
#     rocblas.dll под Windows нельзя, можно только сгенерировать ядра (Tensile).
#
# СТАТУС НА ЭТОМ СТЕНДЕ: режим Tensile НЕ исполнялся — HIP runtime на gfx900
# падает до любого вызова rocBLAS (notes/tensile-gfx900-report.md), поэтому проверить загрузку библиотеки
# невозможно, а полная генерация логики vega10 занимает часы и десятки ГБ.
# Скрипт — заготовка автоматизации: он выполняет проверки, строит команды и
# верифицирует пост-условия, но его прогон требует разблокированного runtime.
# Подробности — notes/tensile-gfx900-report.md.
#
# Примеры:
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-rocblas-gfx900.ps1 -Mode Plan
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-rocblas-gfx900.ps1 -Mode Tensile -DryRun
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-rocblas-gfx900.ps1 -Mode Tensile -Jobs 2
#
# Коды возврата: 0 — стадия выполнена; 1 — ошибка окружения; 2 — путь заблокирован
# (Windows/rocBLAS DLL, отсутствие runtime и т.п.).

[CmdletBinding()]
param(
    [ValidateSet('Plan', 'Tensile', 'Full')]
    [string]$Mode = 'Plan',

    [string]$TargetArch = 'gfx900',

    [string]$Root = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }),

    [string]$RocmRoot = '',

    [string]$WorkDir = '',

    # Git-ref rocBLAS/Tensile. Ветка/тег rocBLAS, соответствующий HIP SDK (7.2.x),
    # подбирается вручную: 'develop' — последняя, 'rocm-7.2.0' — тег релиза.
    [string]$RocblasRef = 'develop',

    # Каталог из library/src/blas3/Tensile/Logic/asm_full (для Vega 10 — 'vega10').
    # Если пусто — ищется автоматически; для быстрой проверки можно указать один YAML.
    [string]$LogicDir = '',

    # Код-объект: для gfx900 безопасно v4; v5 зависит от загрузчика/драйвера.
    [int]$CodeObjectVersion = 4,

    [int]$Jobs = 2,

    # Переопределение аргументов TensileCreateLibrary (если версия Tensile в
    # выбранном ref использует другой CLI).
    [string[]]$TensileCreateLibraryArgs = @(),

    # Куда положить готовую библиотеку (по умолчанию $WorkDir\stage\rocblas\library).
    [string]$OutLibraryPath = '',

    # Минимально необходимое свободное место, ГБ.
    [int]$MinFreeGb = 50,

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$scriptDir = if ($PSScriptRoot) {
    $PSScriptRoot
} elseif ($MyInvocation.MyCommand.Path) {
    Split-Path -Parent $MyInvocation.MyCommand.Path
} else {
    (Get-Location).Path
}

if (-not $WorkDir) { $WorkDir = Join-Path $Root 'rocblas-gfx900' }
if (-not $OutLibraryPath) { $OutLibraryPath = Join-Path $WorkDir 'stage\rocblas\library' }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$logDir = Join-Path $scriptDir '..\results'
New-Item -ItemType Directory -Force $logDir | Out-Null
$logDir = (Resolve-Path $logDir).Path
$logFile = Join-Path $logDir "rocblas-gfx900-$stamp.log"

function Write-Step([string]$text) {
    Write-Host ''
    Write-Host "==> $text" -ForegroundColor Cyan
}
function Write-Log([string]$text) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $text"
    Write-Host $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}
function Invoke-Logged {
    param([string]$Exe, [string[]]$Arguments, [string]$Tag, [int]$TimeoutSec = 7200)
    $line = "$Exe $($Arguments -join ' ')"
    Write-Log "RUN: $line"
    if ($DryRun) {
        Write-Host "[dry-run] $line" -ForegroundColor Yellow
        return 0
    }
    $p = Start-Process -FilePath $Exe -ArgumentList $Arguments -NoNewWindow -PassThru `
        -RedirectStandardOutput (Join-Path $logDir "rocblas-$Tag.out") `
        -RedirectStandardError (Join-Path $logDir "rocblas-$Tag.err")
    $done = $p.WaitForExit($TimeoutSec * 1000)
    if (-not $done) { try { $p.Kill() } catch { }; Write-Log "TIMEOUT: $Tag"; return 124 }
    Write-Log "EXIT $($p.ExitCode): $Tag"
    return $p.ExitCode
}

Write-Host "=== build-rocblas-gfx900: mode=$Mode arch=$TargetArch ===" -ForegroundColor Cyan
Write-Log "mode=$Mode arch=$TargetArch root=$Root rocm=$RocmRoot work=$WorkDir ref=$RocblasRef cov=$CodeObjectVersion jobs=$Jobs dryrun=$DryRun"

# --- 0. Вежливый отказ для не-Windows-путей ---------------------------------
if (-not $IsWindows -and $PSVersionTable.PSVersion.Major -ge 6) {
    Write-Log 'Этот скрипт рассчитан на Windows; на Linux используйте upstream-сборку rocBLAS (см. -Mode Full).'
    exit 1
}

# --- 1. Проверки окружения ---------------------------------------------------
Write-Step 'Проверки окружения'

$fail = 0
$py = (Get-Command python -ErrorAction SilentlyContinue).Source
if ($py) { Write-Log "python: $py" } else { Write-Log 'ERROR: python не найден в PATH'; $fail++ }

$git = (Get-Command git -ErrorAction SilentlyContinue).Source
if ($git) { Write-Log "git: $git" } else { Write-Log 'ERROR: git не найден в PATH'; $fail++ }

if (-not $RocmRoot) {
    $cand = Get-ChildItem $Root -Directory -Filter 'rocm-*' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^rocm-\d' } | Sort-Object Name -Descending | Select-Object -First 1
    if ($cand) { $RocmRoot = Join-Path $cand.FullName '_rocm_sdk_core' }
}
$clang = $null
if ($RocmRoot) {
    $clang = @(
        (Join-Path $RocmRoot 'lib\llvm\bin\clang++.exe'),
        (Join-Path $RocmRoot 'bin\clang++.exe')
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if ($clang) {
    Write-Log "clang++: $clang"
    $env:PATH = (Split-Path $clang -Parent) + ';' + $env:PATH
} else {
    Write-Log 'ERROR: clang++ из HIP SDK не найден (нужен для сборки .hsaco под gfx900); укажите -RocmRoot'
    $fail++
}

$workDrive = (Split-Path -Qualifier $WorkDir).TrimEnd(':')
$drv = Get-PSDrive -Name $workDrive -ErrorAction SilentlyContinue
if ($drv) {
    $freeGb = [math]::Round($drv.Free / 1GB, 1)
    if ($freeGb -lt $MinFreeGb) {
        Write-Log "ERROR: на ${workDrive}: свободно $freeGb GiB < $MinFreeGb GiB (Tensile vega10 генерирует десятки ГБ)"
        $fail++
    } else {
        Write-Log "Свободно на ${workDrive}: $freeGb GiB"
    }
}

if ($fail -gt 0) {
    Write-Log "Окружение не готово ($fail проблем(ы))."
    exit 1
}

# --- 2. Режим Plan / Full ----------------------------------------------------
if ($Mode -eq 'Plan' -or $Mode -eq 'Full') {
    Write-Step 'План (этап 1 ТЗ): что и как собирается'
    Write-Host @"
1) Tensile-ядра gfx900 (выполнимо на Windows):
   git clone rocBLAS (ref=$RocblasRef) -> $WorkDir\src\rocBLAS
   pip install --target $WorkDir\pydeps -r ...requirements.txt
   python <TensileCreateLibrary> <Logic/asm_full/vega10> $WorkDir\out $TargetArch \
        --code-object-version=$CodeObjectVersion --library-format=msgpack
   Стaging -> $OutLibraryPath
   Подключение к штатному rocblas.dll: set ROCBLAS_TENSILE_LIBPATH=$OutLibraryPath
   Пост-условия (проверяются скриптом): в сгенерированных .hsaco нет v_dot2/v_dot4;
   ядра собраны строго под $TargetArch; в логике нет bf16 (на gfx900 BF16 только
   через конвертацию в FP16/FP32, ТЗ).

2) rocblas.dll (на Windows upstream-сборка НЕ поддерживается):
   сборочная система rocBLAS — Linux-ориентированная (bash, ld.lld, .so);
   в HIP SDK для Windows rocBLAS поставляется только бинарником.
   Поэтому rocblas.dll под gfx900 надо собирать на Linux с ROCm 5.7 (последняя
   ветка с gfx900) или ждать поддержки gfx900 в HIP SDK для Windows; вариант
   «подсунуть TensileLibrary_gfx900 штатному rocblas.dll» — п.1.
"@
    if ($Mode -eq 'Full') {
        Write-Step 'Проверка режима Full'
        Write-Log 'РЕЖИМ Full недостижим на Windows: полная сборка rocBLAS/DLL требует Linux-тулчейна (bash, ld.lld, .so).'
        Write-Log 'Linux-рецепт: cmake -S rocBLAS -B build -DCMAKE_BUILD_TYPE=Release -DAMDGPU_TARGETS=gfx900 -DTensile_ARCHITECTURE=gfx900 -DBUILD_CLIENTS=OFF -DBUILD_WITH_TENSILE=ON && cmake --build build -j'
        Write-Log 'Для gfx900 нужен ROCm 5.7 (в 6.x+ поддержка Vega 10 удалена) и ядро с amdgpu; TDR-ограничений WDDM там нет.'
        exit 2
    }
    exit 0
}

# --- 3. Режим Tensile --------------------------------------------------------
Write-Step 'Режим Tensile: генерация TensileLibrary_gfx900'

$srcRoot = Join-Path $WorkDir 'src\rocBLAS'
$outDir = Join-Path $WorkDir "out\$TargetArch"
$pyDeps = Join-Path $WorkDir 'pydeps'
New-Item -ItemType Directory -Force $WorkDir | Out-Null

if (-not (Test-Path (Join-Path $srcRoot 'tensilelite'))) {
    Write-Log "rocBLAS/Tensile исходники не найдены: $srcRoot"
    if ($DryRun) {
        Write-Host ''
        Write-Host '--- dry-run план Tensile-стадии ---' -ForegroundColor Yellow
        Write-Host "[dry-run] git clone --depth 1 --branch $RocblasRef https://github.com/ROCm/rocBLAS.git $srcRoot"
        Write-Host "[dry-run] python -m pip install --target $pyDeps -r <tensilelite\requirements.txt>"
        Write-Host "[dry-run] PYTHONPATH=$pyDeps;$srcRoot\tensilelite"
        Write-Host "[dry-run] python <TensileCreateLibrary> <Logic\asm_full\vega10> $outDir $TargetArch --code-object-version=$CodeObjectVersion --library-format=msgpack --jobs=$Jobs"
        Write-Host "[dry-run] пост-условия: имена .hsaco содержат $TargetArch; llvm-objdump не находит v_dot2/v_dot4; bf16 отсутствует"
        Write-Host "[dry-run] staging -> $OutLibraryPath ; подключение: set ROCBLAS_TENSILE_LIBPATH=$OutLibraryPath"
        Write-Log 'Dry-run: дальше реальных действий нет (rocBLAS ещё не склонирован).'
        exit 0
    } else {
        New-Item -ItemType Directory -Force (Split-Path $srcRoot -Parent) | Out-Null
        $code = Invoke-Logged -Exe $git -Arguments @('clone', '--depth', '1', '--branch', $RocblasRef, 'https://github.com/ROCm/rocBLAS.git', $srcRoot) -Tag 'clone'
        if ($code -ne 0) { Write-Log "ERROR: git clone завершился с кодом $code"; exit 1 }
    }
}

# Python-зависимости Tensile
$reqCandidates = @(
    (Join-Path $srcRoot 'tensilelite\requirements.txt'),
    (Join-Path $srcRoot 'requirements.txt')
)
$req = $reqCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
$pipArgs = @('-m', 'pip', 'install', '--disable-pip-version-check', '--quiet', '--target', $pyDeps)
if ($req) { $pipArgs += @('-r', $req) } else { $pipArgs += @('msgpack', 'pyyaml', 'joblib', 'packaging') }
$code = Invoke-Logged -Exe $py -Arguments $pipArgs -Tag 'pip'
if ($code -ne 0) { Write-Log 'WARN: pip install зависимостей Tensile завершился с ошибкой — проверьте PYTHONPATH вручную.' }
$env:PYTHONPATH = $pyDeps + ';' + (Join-Path $srcRoot 'tensilelite') + ';' + $env:PYTHONPATH

# TensileCreateLibrary: имя/расположение зависит от версии rocBLAS.
$tcl = Get-ChildItem $srcRoot -Recurse -File -Filter 'TensileCreateLibrary*' -ErrorAction SilentlyContinue |
    Sort-Object FullName | Select-Object -First 1
if (-not $tcl) {
    Write-Log "ERROR: TensileCreateLibrary не найден в $srcRoot (ref=$RocblasRef). Укажите другой -RocblasRef."
    exit 1
}
Write-Log "TensileCreateLibrary: $($tcl.FullName)"

# Логика GEMM для Vega 10 (vega10) или явно заданный каталог/YAML.
if (-not $LogicDir) {
    $logic = Get-ChildItem $srcRoot -Recurse -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq 'vega10' -and $_.FullName -match 'Logic' } | Select-Object -First 1
    if ($logic) { $LogicDir = $logic.FullName }
}
if (-not $LogicDir) {
    Write-Log "ERROR: логика vega10 не найдена в исходниках rocBLAS. Передайте -LogicDir <каталог или YAML>."
    exit 1
}
Write-Log "Logic: $LogicDir"
New-Item -ItemType Directory -Force $outDir | Out-Null

if ($TensileCreateLibraryArgs.Count -gt 0) {
    $tclArgs = @($tcl.FullName) + $TensileCreateLibraryArgs
} else {
    $tclArgs = @(
        $tcl.FullName,
        $LogicDir,
        $outDir,
        $TargetArch,
        "--code-object-version=$CodeObjectVersion",
        '--library-format=msgpack',
        "--jobs=$Jobs"
    )
}
$code = Invoke-Logged -Exe $py -Arguments $tclArgs -Tag 'tensile' -TimeoutSec 28800
if ($code -ne 0) {
    Write-Log "ERROR: TensileCreateLibrary завершился с кодом $code (см. rocblas-tensile.err)."
    exit 1
}

# --- 4. Пост-условия ТЗ ------------------------------------------------------
Write-Step 'Проверка пост-условий (arch, отсутствие dot2/dot4, отсутствие bf16)'

$hsaco = @(Get-ChildItem $outDir -Recurse -File -Include '*.hsaco', '*.co' -ErrorAction SilentlyContinue)
if ($hsaco.Count -eq 0) {
    Write-Log "ERROR: в $outDir нет сгенерированных .hsaco/.co — генерация не дала ядер."
    exit 1
}
Write-Log "Сгенерировано объектных файлов: $($hsaco.Count)"

$objdump = @(
    (Join-Path $RocmRoot 'lib\llvm\bin\llvm-objdump.exe'),
    (Join-Path $RocmRoot 'bin\llvm-objdump.exe')
) | Where-Object { Test-Path $_ } | Select-Object -First 1

$badArch = New-Object System.Collections.Generic.List[string]
$dotHits = New-Object System.Collections.Generic.List[string]
$bf16Hits = New-Object System.Collections.Generic.List[string]

foreach ($f in $hsaco) {
    if ($f.Name -notmatch [regex]::Escape($TargetArch)) { $badArch.Add($f.Name) }
    if ($DryRun) { continue }
    if ($objdump) {
        $dis = & $objdump -d $f.FullName 2>$null
        if ($dis -match 'v_dot2|v_dot4|s_dot2|s_dot4') { $dotHits.Add($f.Name) }
        if ($dis -match 'v_dot2_f32_f16|v_dot4_i32_i8|bf16|bf8') { $bf16Hits.Add($f.Name) }
    }
}

if ($badArch.Count -gt 0) {
    Write-Log "ERROR: $($badArch.Count) объектных файлов без '$TargetArch' в имени: $($badArch | Select-Object -First 5 -join ', ')"
    exit 1
} else {
    Write-Log "OK: все имена объектных файлов содержат $TargetArch"
}

if ($DryRun) {
    Write-Log 'Пост-условия по инструкциям не проверялись (dry-run).'
} elseif (-not $objdump) {
    Write-Log 'WARN: llvm-objdump не найден — инструкции не проверены.'
} else {
    if ($dotHits.Count -gt 0) {
        Write-Log "ERROR: dot-инструкции найдены в $($dotHits.Count) файлах (ТЗ: на gfx900 dot2/dot4 запрещены): $($dotHits | Select-Object -First 5 -join ', ')"
        exit 1
    }
    if ($bf16Hits.Count -gt 0) { Write-Log "WARN: bf16-инструкции/типы найдены в $($bf16Hits.Count) файлах (ТЗ: BF16 на gfx900 только через FP16/FP32)" }
    Write-Log 'OK: dot2/dot4 в сгенерированных ядрах отсутствуют'
}

# --- 5. Стейджинг ------------------------------------------------------------
Write-Step "Стейджинг библиотеки в $OutLibraryPath"
New-Item -ItemType Directory -Force $OutLibraryPath | Out-Null
if (-not $DryRun) {
    Copy-Item (Join-Path $outDir '*') $OutLibraryPath -Recurse -Force
    $staged = (Get-ChildItem $OutLibraryPath -Recurse -File | Measure-Object).Count
    Write-Log "Скопировано файлов: $staged"
    $manifest = [ordered]@{
        timestamp      = $stamp
        target_arch    = $TargetArch
        rocblas_ref    = $RocblasRef
        logic          = $LogicDir
        code_object    = $CodeObjectVersion
        library_path   = $OutLibraryPath
        files          = $staged
        generated_from = $outDir
    }
    $manifest | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $WorkDir "tensile-$TargetArch.json")
}

Write-Host ''
Write-Host 'Готово (Tensile-стадия).' -ForegroundColor Green
Write-Host "Подключение к rocBLAS:  set ROCBLAS_TENSILE_LIBPATH=$OutLibraryPath"
Write-Host "Лог: $logFile"
Write-Host 'ВАЖНО: загрузка библиотеки на gfx900 не проверялась — HIP runtime на этом стеке падает (notes/tensile-gfx900-report.md).' -ForegroundColor Yellow
exit 0
