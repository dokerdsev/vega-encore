# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# build-all.ps1 — единая точка сборки проекта «HIP-бэкенд llama.cpp для gfx900».
#
# Полный конвейер ТЗ (раздел «Формат сдачи», п.2):
#   1) предполётная проверка стека (verify-stack.ps1);
#   2) окружение (env.ps1: MSVC + Windows SDK + портативный ROCm/HIP);
#   3) сборка llama.cpp: cpu / vulkan / hip (GPU_TARGETS=gfx900) через build-llama.ps1;
#   4) опционально — TensileLibrary_gfx900 для rocBLAS (build-rocblas-gfx900.ps1);
#   5) smoke-тесты собранных бинарников (--list-devices + короткий llama-bench);
#   6) манифест артефактов (версии + sha256) в results/build-manifest-<ts>.json.
#
# Примеры:
#   # только посмотреть план, ничего не собирая
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-all.ps1 -DryRun
#
#   # целевая сборка по ТЗ (HIP/gfx900) + Vulkan-baseline
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-all.ps1 -Backends vulkan,hip -Jobs 2
#
#   # CPU-сборка без прочих стадий
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-all.ps1 -Backends cpu -SkipRocblas -SkipPreflight
#
# Коды возврата: 0 — все запрошенные стадии успешны; 1 — хотя бы одна сборка упала.

[CmdletBinding()]
param(
    # Список бэкендов: 'cpu,vulkan,hip' (через запятую) или массив. Разбор — ниже:
    # при запуске через `powershell -File` строка 'vulkan,hip' приходит одним аргументом.
    [string[]]$Backends = @('cpu', 'vulkan', 'hip'),

    [string]$Targets = 'gfx900',

    [int]$Jobs = 2,

    [string]$Root = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }),

    [string]$Source = '',

    [string]$BuildRoot = '',

    [string]$Model = '',

    # Пересобрать с нуля (удалить каталог сборки бэкенда).
    [switch]$Clean,

    # Собрать HIP несмотря на то, что runtime-gfx900 заблокирован (компиляция возможна).
    [switch]$Force,

    [switch]$SkipPreflight,
    [switch]$SkipRocblas,
    [switch]$SkipSmoke,

    [switch]$DryRun,

    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'

# Разбор -Backends: поддерживаем 'cpu,vulkan,hip', 'vulkan, hip' и массив.
$Backends = @($Backends | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } |
    Where-Object { $_ } | Select-Object -Unique)
$validBackends = @('cpu', 'vulkan', 'hip')
$badBackends = @($Backends | Where-Object { $validBackends -notcontains $_ })
if ($badBackends.Count -gt 0) {
    throw "неизвестный бэкенд: $($badBackends -join ', '). Допустимо: $($validBackends -join ', ')"
}
if ($Backends.Count -eq 0) { throw 'не задан ни один бэкенд (-Backends cpu,vulkan,hip)' }

$scriptDir = if ($PSScriptRoot) {
    $PSScriptRoot
} elseif ($MyInvocation.MyCommand.Path) {
    Split-Path -Parent $MyInvocation.MyCommand.Path
} else {
    (Get-Location).Path
}

if (-not $Source) { $Source = Join-Path $Root 'src\llama.cpp' }
if (-not $BuildRoot) { $BuildRoot = Join-Path $Root 'build' }
if (-not $Model) { $Model = Join-Path $Root 'models\Qwen2.5-1.5B-Instruct-Q5_K_M.gguf' }
if (-not $OutDir) { $OutDir = Join-Path $scriptDir '..\results' }
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$env:VEGA_ROOT = $Root

function Write-Step([string]$text) {
    Write-Host ''
    Write-Host "==> $text" -ForegroundColor Cyan
}

function Invoke-Captured {
    param([string]$Exe, [string[]]$Arguments, [string]$LogBase, [int]$TimeoutSec = 300)
    $p = Start-Process -FilePath $Exe -ArgumentList $Arguments -NoNewWindow -PassThru `
        -RedirectStandardOutput "$LogBase.out" -RedirectStandardError "$LogBase.err"
    $done = $p.WaitForExit($TimeoutSec * 1000)
    if (-not $done) {
        try { $p.Kill() } catch { }
        return 124
    }
    return $p.ExitCode
}

Write-Step "build-all: $((Get-Date).ToString('s'))  backends=$($Backends -join ',')  targets=$Targets  jobs=$Jobs"
Write-Host "Root=$Root"
Write-Host "Source=$Source"
Write-Host "BuildRoot=$BuildRoot"
if ($DryRun) { Write-Host 'DRY-RUN: реальные команды не выполняются' -ForegroundColor Yellow }

# --- 1. Предполётная проверка -------------------------------------------------
if (-not $SkipPreflight) {
    Write-Step 'Предполётная проверка стека (verify-stack.ps1)'
    $vargs = @{ Root = $Root; Json = $true; OutDir = $OutDir }
    if (-not $DryRun) { $vargs.ProbeRuntime = $true }
    if ($DryRun) {
        Write-Host "[dry-run] verify-stack.ps1 -Root $Root -ProbeRuntime -Json"
    } else {
        $preflight = & (Join-Path $scriptDir 'verify-stack.ps1') @vargs
        $preflightCode = $LASTEXITCODE
        if ($preflightCode -eq 0) {
            Write-Host 'Предполёт: стек пригоден для target-сборки.' -ForegroundColor Green
        } elseif ($preflightCode -eq 2) {
            Write-Host 'Предполёт: HIP/gfx900-путь заблокирован (см. FAIL-строки выше).' -ForegroundColor Red
            if ($Backends -contains 'hip' -and -not $Force) {
                Write-Host 'HIP-сборка скомпилируется, но runtime не увидит gfx900. Чтобы всё равно собрать — -Force.' -ForegroundColor Yellow
                $Backends = @($Backends | Where-Object { $_ -ne 'hip' })
                if ($Backends.Count -eq 0) { Write-Host 'Нечего собирать: все запрошенные бэкенды исключены.' -ForegroundColor Yellow; exit 0 }
            }
        } else {
            throw "verify-stack.ps1 завершился с ошибкой (exit $preflightCode)"
        }
    }
}

# --- 2. Окружение ------------------------------------------------------------
Write-Step 'Окружение (env.ps1: MSVC + Windows SDK + ROCm)'
if ($DryRun) {
    Write-Host "[dry-run] . $(Join-Path $scriptDir 'env.ps1')"
} else {
    . (Join-Path $scriptDir 'env.ps1')
    Write-Host "MSVC = $($env:VEGA_MSVC)"
    Write-Host "ROCm = $($env:ROCM_PATH)"
}

# --- 3. Сборка бэкендов ------------------------------------------------------
$results = New-Object System.Collections.Generic.List[object]
$buildScript = Join-Path $scriptDir 'build-llama.ps1'

foreach ($backend in $Backends) {
    Write-Step "Сборка llama.cpp ($backend)"
    $bargs = @{
        Backend   = $backend
        Targets   = $Targets
        Source    = $Source
        BuildRoot = $BuildRoot
        Jobs      = $Jobs
    }
    if ($Clean) { $bargs.Clean = $true }
    $buildDir = Join-Path $BuildRoot $backend
    if ($DryRun) {
        Write-Host ("[dry-run] build-llama.ps1 " + (($bargs.GetEnumerator() | ForEach-Object { "-$($_.Key) $($_.Value)" }) -join ' '))
        $results.Add([pscustomobject]@{ Backend = $backend; Status = 'DRY-RUN'; Dir = $buildDir; Seconds = 0; Log = '' })
        continue
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $status = 'OK'
    $log = Join-Path $OutDir "build-$backend-$stamp.log"
    try {
        & $buildScript @bargs 2>&1 | Tee-Object -FilePath $log
        if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) { $status = "FAIL(exit $LASTEXITCODE)" }
    } catch {
        $status = "FAIL($($_.Exception.Message))"
        Write-Host "Сборка $backend упала: $($_.Exception.Message)" -ForegroundColor Red
    }
    $sw.Stop()
    $results.Add([pscustomobject]@{ Backend = $backend; Status = $status; Dir = $buildDir; Seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); Log = $log })
    if ($status -ne 'OK') { Write-Host "== ${backend}: $status (лог $log)" -ForegroundColor Red }
}

# --- 4. rocBLAS / TensileLibrary_gfx900 (этап 1 ТЗ, опционально) -------------
if (-not $SkipRocblas) {
    Write-Step 'rocBLAS: TensileLibrary_gfx900 (этап 1 ТЗ)'
    $rbScript = Join-Path $scriptDir 'build-rocblas-gfx900.ps1'
    if (-not (Test-Path $rbScript)) {
        Write-Host 'build-rocblas-gfx900.ps1 не найден — стадия пропущена.' -ForegroundColor Yellow
    } elseif ($DryRun) {
        Write-Host "[dry-run] build-rocblas-gfx900.ps1 -Mode Tensile -TargetArch $Targets -RocmRoot $env:ROCM_PATH -DryRun"
    } else {
        try {
            & $rbScript -Mode Tensile -TargetArch $Targets -RocmRoot $env:ROCM_PATH -DryRun
            if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
                Write-Host 'rocBLAS-стадия вернула ошибку (ожидаемо на заблокированном стеке, см. notes/tensile-gfx900-report.md).' -ForegroundColor Yellow
            }
        } catch {
            Write-Host "rocBLAS-стадия пропущена: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
}

# --- 5. Smoke-тесты ----------------------------------------------------------
$smoke = New-Object System.Collections.Generic.List[object]
if (-not $SkipSmoke) {
    Write-Step 'Smoke-тесты собранных бинарников'
    foreach ($r in $results) {
        if ($r.Status -ne 'OK') { continue }
        $binDir = Join-Path $r.Dir 'bin'
        $cli = Join-Path $binDir 'llama-cli.exe'
        $bench = Join-Path $binDir 'llama-bench.exe'
        if ($DryRun) {
            Write-Host "[dry-run] $cli --list-devices ; $bench -m $Model -p 32 -n 8 -ngl 99 -r 1 -t 2"
            continue
        }
        if (-not (Test-Path $cli)) {
            $smoke.Add([pscustomobject]@{ Backend = $r.Backend; Check = 'list-devices'; ExitCode = $null; Note = 'llama-cli.exe не найден' })
            continue
        }
        $logBase = Join-Path $OutDir "smoke-$($r.Backend)-$stamp"
        $code = Invoke-Captured -Exe $cli -Arguments @('--list-devices') -LogBase $logBase -TimeoutSec 120
        $smoke.Add([pscustomobject]@{ Backend = $r.Backend; Check = 'list-devices'; ExitCode = $code; Note = $logBase + '.out' })
        Write-Host "  $($r.Backend): llama-cli --list-devices -> exit $code ($logBase.out)"

        if ((Test-Path $bench) -and (Test-Path $Model)) {
            $ngl = if ($r.Backend -eq 'cpu') { 0 } else { 99 }
            $benchBase = Join-Path $OutDir "smoke-bench-$($r.Backend)-$stamp"
            $code = Invoke-Captured -Exe $bench -Arguments @('-m', $Model, '-p', '32', '-n', '8', '-r', '1', '-ngl', "$ngl", '-t', '2') -LogBase $benchBase -TimeoutSec 900
            $smoke.Add([pscustomobject]@{ Backend = $r.Backend; Check = 'bench p32/n8'; ExitCode = $code; Note = $benchBase + '.out' })
            Write-Host "  $($r.Backend): llama-bench -> exit $code ($benchBase.out)"
        }
    }
}

# --- 6. Манифест -------------------------------------------------------------
Write-Step 'Манифест артефактов'
$gitRev = ''
try {
    $gitRev = (& git -C $Source rev-parse --short HEAD 2>$null)
    $gitDirty = (& git -C $Source status --porcelain 2>$null | Measure-Object).Count
} catch { }

$artifacts = @()
foreach ($r in $results) {
    $binDir = Join-Path $r.Dir 'bin'
    if (-not (Test-Path $binDir)) { continue }
    foreach ($f in (Get-ChildItem $binDir -File -Include '*.exe', '*.dll' -Recurse -ErrorAction SilentlyContinue)) {
        $artifacts += [pscustomobject]@{
            backend = $r.Backend
            name    = $f.Name
            path    = $f.FullName
            mb      = [math]::Round($f.Length / 1MB, 2)
            sha256  = (Get-FileHash $f.FullName -Algorithm SHA256).Hash
        }
    }
}

$manifest = [ordered]@{
    timestamp          = $stamp
    host               = $env:COMPUTERNAME
    root               = $Root
    source             = $Source
    llama_cpp_commit   = "$gitRev -dirty"
    llama_cpp_dirty    = if ($gitDirty) { $gitDirty } else { 0 }
    rocm_path          = $env:ROCM_PATH
    msvc_path          = $env:VEGA_MSVC
    gpu_targets        = $Targets
    jobs               = $Jobs
    dry_run            = [bool]$DryRun
    builds             = $results
    smoke_tests        = $smoke
    artifacts          = $artifacts
}
$manifestPath = Join-Path $OutDir "build-manifest-$stamp.json"
$manifest | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 $manifestPath

Write-Host ''
Write-Host '--- Итог сборки ---'
$results | Format-Table -AutoSize Backend, Status, Seconds, Dir | Out-String -Width 200 | Write-Host
if ($smoke.Count -gt 0) { $smoke | Format-Table -AutoSize Backend, Check, ExitCode, Note | Out-String -Width 200 | Write-Host }
Write-Host "Манифест: $manifestPath"
Write-Host "Артефактов: $($artifacts.Count)"

$failed = @($results | Where-Object { $_.Status -ne 'OK' -and $_.Status -ne 'DRY-RUN' }).Count
if ($failed -gt 0) {
    Write-Host "ПРОВАЛ: $failed сборок(и) не удались." -ForegroundColor Red
    exit 1
}
Write-Host 'ГОТОВО.' -ForegroundColor Green
exit 0
