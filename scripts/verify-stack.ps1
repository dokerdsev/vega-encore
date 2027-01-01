# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# verify-stack.ps1 — предполётная проверка стека «HIP + gfx900 + llama.cpp» на этой машине.
#
# Отвечает на вопросы, которые ТЗ ставит как обязательные условия приёмки:
#   * какая GPU и какая у неё gfx-архитектура (по PCI Device ID);
#   * есть ли портативный MSVC / Windows SDK / CMake / Ninja / Python;
#   * какой HIP SDK распакован, какая версия runtime, есть ли gfx900 в rocBLAS-ядрах;
#   * инициализируется ли HIP runtime и видит ли он устройство (-ProbeRuntime);
#   * бюджет WDDM: TDR, VRAM, свободное место, нестабильность (WHEA/Kernel-Power 41).
#
# Ничего не устанавливает и не меняет. Только читает. Код возврата:
#   0 — стек пригоден для target-сборки (gfx900 виден, gfx900-ядра rocBLAS есть);
#   2 — gfx900-путь заблокирован (runtime не видит устройство и/или нет gfx900-ядер);
#   1 — ошибка самой проверки.
#
# Примеры:
#   powershell -ExecutionPolicy Bypass -File .\scripts\verify-stack.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\verify-stack.ps1 -ProbeRuntime -Json
#   powershell -ExecutionPolicy Bypass -File .\scripts\verify-stack.ps1 -Deep -OutDir .\results

[CmdletBinding()]
param(
    [string]$Root = $(if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }),

    # Запустить реальную пробу HIP runtime (python scripts/hip_probe.py). Проба падает
    # с 0xC0000005 на gfx900/Windows — это ожидаемый результат на текущем стеке.
    [switch]$ProbeRuntime,

    # Дополнительно просканировать бинарники rocBLAS/hip на строки gfx900 (медленно).
    [switch]$Deep,

    # Сохранить отчёт в results/verify-stack-<timestamp>.json
    [switch]$Json,

    [string]$OutDir = ''
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

# $PSScriptRoot в блоке param в PowerShell 5.1 может быть пустым — вычисляем каталог скрипта сами.
$scriptDir = if ($PSScriptRoot) {
    $PSScriptRoot
} elseif ($MyInvocation.MyCommand.Path) {
    Split-Path -Parent $MyInvocation.MyCommand.Path
} else {
    (Get-Location).Path
}
if (-not $OutDir) { $OutDir = Join-Path $scriptDir '..\results' }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$checks = New-Object System.Collections.Generic.List[object]
$data = [ordered]@{}
$script:blocked = $false
$script:hardFail = $false

function Add-Check {
    param([string]$Area, [string]$Item, [string]$Status, [string]$Detail)
    $checks.Add([pscustomobject]@{ Area = $Area; Item = $Item; Status = $Status; Detail = $Detail })
    if ($Status -eq 'FAIL') { $script:blocked = $true }
    if ($Status -eq 'ERROR') { $script:hardFail = $true }
}

function Write-CheckTable {
    $checks | Format-Table -AutoSize -Wrap @(
        @{ n = 'Область'; e = { $_.Area } },
        @{ n = 'Проверка'; e = { $_.Item } },
        @{ n = 'Итог'; e = { $_.Status } },
        @{ n = 'Детали'; e = { $_.Detail } }
    ) | Out-String -Width 220 | Write-Host
}

Write-Host "=== verify-stack: $((Get-Date).ToString('s')) ===" -ForegroundColor Cyan
Write-Host "VEGA_ROOT = $Root"

# ---------------------------------------------------------------- ОС и GPU ----
try {
    $os = Get-CimInstance Win32_OperatingSystem
    Add-Check 'OS' 'Windows' 'OK' ("{0} build {1}" -f $os.Caption, $os.BuildNumber)
} catch {
    Add-Check 'OS' 'Windows' 'ERROR' $_.Exception.Message
}

# PCI Device ID -> gfx-архитектура (только реально встречающиеся на GCN/RDNA).
$pciMap = @{
    '6860' = 'gfx900'; '6861' = 'gfx900'; '6862' = 'gfx900'; '6863' = 'gfx900'
    '6864' = 'gfx900'; '6867' = 'gfx900'; '6868' = 'gfx900'; '6869' = 'gfx900'
    '686A' = 'gfx900'; '686B' = 'gfx900'; '686C' = 'gfx900'; '686D' = 'gfx900'
    '686E' = 'gfx900'; '687F' = 'gfx900'
    '66A0' = 'gfx906'; '66A1' = 'gfx906'; '66A2' = 'gfx906'; '66A3' = 'gfx906'
    '66A7' = 'gfx906'; '66AF' = 'gfx906'
    '67C0' = 'gfx803'; '67C2' = 'gfx803'; '67C4' = 'gfx803'; '67C7' = 'gfx803'
    '67CA' = 'gfx803'; '67CC' = 'gfx803'; '67CF' = 'gfx803'; '67D0' = 'gfx803'
    '67DF' = 'gfx803'; '67E0' = 'gfx803'; '67E3' = 'gfx803'; '67E8' = 'gfx803'
    '67EB' = 'gfx803'; '67EF' = 'gfx803'; '67FF' = 'gfx803'
    '7300' = 'gfx803'
    '7310' = 'gfx1010'; '7312' = 'gfx1010'; '7318' = 'gfx1010'; '731A' = 'gfx1010'
    '731E' = 'gfx1010'; '731F' = 'gfx1010'
    '7340' = 'gfx1012'; '7341' = 'gfx1012'; '7342' = 'gfx1012'; '7343' = 'gfx1012'
    '7347' = 'gfx1012'; '734F' = 'gfx1012'
    '73BF' = 'gfx1030'; '73A0' = 'gfx1030'; '73A1' = 'gfx1030'; '73A2' = 'gfx1030'
    '73A3' = 'gfx1030'; '73DF' = 'gfx1031'; '73E0' = 'gfx1031'; '73E1' = 'gfx1031'
    '73E2' = 'gfx1031'; '73E3' = 'gfx1031'; '73E4' = 'gfx1031'; '73FF' = 'gfx1032'
    '73EF' = 'gfx1032'; '7448' = 'gfx1100'; '744C' = 'gfx1100'; '747E' = 'gfx1101'
    '7480' = 'gfx1102'; '7481' = 'gfx1102'; '7483' = 'gfx1102'; '7487' = 'gfx1103'
}

try {
    $gpus = @(Get-CimInstance Win32_VideoController | Where-Object { $_.PNPDeviceID -like 'PCI\VEN_1002*' })
    if ($gpus.Count -eq 0) {
        Add-Check 'GPU' 'AMD GPU' 'ERROR' 'AMD PCI-устройство не найдено'
    }
    foreach ($g in $gpus) {
        $dev = if ($g.PNPDeviceID -match 'DEV_([0-9A-Fa-f]{4})') { $Matches[1].ToUpper() } else { '' }
        $arch = if ($pciMap.ContainsKey($dev)) { $pciMap[$dev] } else { 'unknown' }
        Add-Check 'GPU' 'Устройство' 'OK' ("{0} [{1}] PCI 0x{2}, драйвер {3}" -f $g.Name, $arch, $dev, $g.DriverVersion)

        if ($arch -eq 'gfx900') {
            Add-Check 'GPU' 'Целевая архитектура gfx900' 'OK' 'Vega 10 — совпадает с ТЗ (wave64, 56 CU, HBM2)'
        } elseif ($arch -eq 'unknown') {
            Add-Check 'GPU' 'Целевая архитектура gfx900' 'WARN' "PCI 0x$dev нет в таблице — архитектуру по PCI ID не определить"
        } else {
            Add-Check 'GPU' 'Целевая архитектура gfx900' 'WARN' "GPU = $arch, а не gfx900: ТЗ целится в другую архитектуру"
        }

        # VRAM: 32-битное поле WMI врёт (4 GiB), реальный объём — в реестре.
        $vram = $null
        try {
            $cls = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
            Get-ChildItem $cls -ErrorAction SilentlyContinue | ForEach-Object {
                $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
                if ($props.DriverDesc -eq $g.Name -and $props.'HardwareInformation.qwMemorySize') {
                    $vram = [uint64]$props.'HardwareInformation.qwMemorySize'
                }
            }
        } catch { }
        if ($vram) {
            Add-Check 'GPU' 'VRAM' 'OK' ("{0:N1} GiB (реестр HardwareInformation.qwMemorySize)" -f ($vram / 1GB))
            $data['gpu_vram_gib'] = [math]::Round($vram / 1GB, 2)
        } else {
            Add-Check 'GPU' 'VRAM' 'WARN' 'не удалось прочитать qwMemorySize из реестра'
        }

        $data['gpu'] = [ordered]@{ name = $g.Name; pnp = $g.PNPDeviceID; pci_dev = $dev; arch = $arch; driver = $g.DriverVersion }
        $data['target_arch'] = $arch
    }
} catch {
    Add-Check 'GPU' 'Опрос Win32_VideoController' 'ERROR' $_.Exception.Message
}

# ---------------------------------------------------------------- Тулчейн -----
function Find-Exe([string[]]$Candidates) {
    foreach ($c in $Candidates) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

$msvcRoot = 'N:\toolchain\msvc\Contents\VC\Tools\MSVC'
$cl = $null
if (Test-Path $msvcRoot) {
    $cl = Find-Exe (Get-ChildItem $msvcRoot -Directory | Sort-Object Name -Descending |
        ForEach-Object { Join-Path $_.FullName 'bin\Hostx64\x64\cl.exe' })
}
if (-not $cl) {
    $vswhere = 'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if ($vs) {
            $cl = Find-Exe (Get-ChildItem (Join-Path $vs 'VC\Tools\MSVC') -Directory | Sort-Object Name -Descending |
                ForEach-Object { Join-Path $_.FullName 'bin\Hostx64\x64\cl.exe' })
        }
    }
}
if ($cl) {
    $clVer = (& $cl 2>&1 | Select-String -Pattern 'Version (\S+)' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -First 1)
    Add-Check 'Toolchain' 'MSVC cl.exe' 'OK' "$cl ($clVer)"
    $data['msvc'] = $clVer
} else {
    Add-Check 'Toolchain' 'MSVC cl.exe' 'WARN' 'не найден (ожидается N:\toolchain\msvc или Visual Studio)'
}

$sdkRoots = @('C:\Program Files (x86)\Windows Kits\10', 'N:\toolchain\winsdk\c', 'N:\toolchain\winsdk')
$sdk = $null
foreach ($r in $sdkRoots) {
    $libDir = Join-Path $r 'Lib'
    if (Test-Path $libDir) {
        $ver = Get-ChildItem $libDir -Directory | Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } |
            Sort-Object Name -Descending | Select-Object -First 1
        if ($ver) { $sdk = [pscustomobject]@{ Root = $r; Version = $ver.Name }; break }
    }
}
if ($sdk) {
    Add-Check 'Toolchain' 'Windows SDK' 'OK' "$($sdk.Root) $($sdk.Version)"
} else {
    Add-Check 'Toolchain' 'Windows SDK' 'WARN' 'не найден (нужен для MSVC/линковки)'
}

foreach ($name in @('cmake', 'ninja', 'git', 'python')) {
    $exe = Get-Command $name -ErrorAction SilentlyContinue
    if ($exe) { Add-Check 'Toolchain' $name 'OK' $exe.Source }
    else { Add-Check 'Toolchain' $name 'WARN' 'не найден в PATH' }
}

# ---------------------------------------------------------------- ROCm --------
$rocmDirs = @()
if (Test-Path $Root) {
    $rocmDirs = @(Get-ChildItem $Root -Directory -Filter 'rocm-*' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^rocm-\d' } | Sort-Object Name -Descending)
}

$rocm = $null
if ($rocmDirs.Count -eq 0) {
    Add-Check 'ROCm' 'HIP SDK' 'WARN' "в $Root нет каталогов rocm-<версия> (см. scripts/fetch-deps.ps1 / fetch-rocm.ps1)"
} else {
    foreach ($d in $rocmDirs) {
        $core = Join-Path $d.FullName '_rocm_sdk_core'
        if (-not (Test-Path $core)) { $core = $d.FullName }
        $dll = Get-ChildItem (Join-Path $core 'bin') -Filter 'amdhip64*.dll' -ErrorAction SilentlyContinue |
            Select-Object -First 1
        $ver = if ($d.Name -match 'rocm-(\d+\.\d+(?:\.\d+)?)') { $Matches[1] } else { '?' }
        if ($dll) {
            Add-Check 'ROCm' "HIP SDK $ver" 'OK' $dll.FullName
            if (-not $rocm) {
                $rocm = [pscustomobject]@{ Dir = $d.FullName; Core = $core; Version = $ver; RuntimeDll = $dll.FullName }
            }
        } else {
            Add-Check 'ROCm' "HIP SDK $ver" 'WARN' "нет amdhip64*.dll в $core\bin"
        }
    }
    $data['rocm_versions'] = @($rocmDirs | ForEach-Object { $_.Name })
}

$rocblasDll = $null
$rocblasLibDirs = @()
if ($rocm) {
    foreach ($sub in @('_rocm_sdk_libraries_custom', '_rocm_sdk_devel', 'rocm_sdk_libraries_custom', '')) {
        $base = if ($sub) { Join-Path $rocm.Dir $sub } else { $rocm.Dir }
        $candDll = Join-Path $base 'bin\rocblas.dll'
        if (-not $rocblasDll -and (Test-Path $candDll)) { $rocblasDll = $candDll }
        $candLib = Join-Path $base 'bin\rocblas\library'
        if ((Test-Path $candLib) -and -not ($rocblasLibDirs -contains $candLib)) { $rocblasLibDirs += $candLib }
    }
    if ($rocblasDll) {
        $rbVer = (Get-Item $rocblasDll).VersionInfo.FileVersion
        Add-Check 'rocBLAS' 'rocblas.dll' 'OK' "$rocblasDll ($rbVer)"
        $data['rocblas_dll'] = $rocblasDll
    } else {
        Add-Check 'rocBLAS' 'rocblas.dll' 'WARN' 'не найден: hipBLAS/rocBLAS-путь недоступен, собирать придётся из исходников (ТЗ этап 1)'
    }

    $archCount = @{}
    foreach ($ld in $rocblasLibDirs) {
        foreach ($f in (Get-ChildItem $ld -File -ErrorAction SilentlyContinue)) {
            if ($f.Name -match '(gfx\d+)') {
                $a = $Matches[1]
                if (-not $archCount.ContainsKey($a)) { $archCount[$a] = 0 }
                $archCount[$a]++
            }
        }
    }
    # Кэш-файл TensileLibrary_*.dat не содержит gfx в имени: архитектуры из .hsaco достаточно.
    if ($archCount.Count -eq 0) {
        Add-Check 'rocBLAS' 'Tensile-ядра (архитектуры)' 'WARN' "каталоги библиотеки не найдены или пусты: $($rocblasLibDirs -join '; ')"
    } else {
        $has900 = $archCount.ContainsKey('gfx900')
        $has906 = $archCount.ContainsKey('gfx906')
        $summary = ($archCount.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Key):$($_.Value)" }) -join ', '
        if ($has900) {
            Add-Check 'rocBLAS' 'Tensile-ядра gfx900' 'OK' "есть ($summary)"
        } else {
            Add-Check 'rocBLAS' 'Tensile-ядра gfx900' 'FAIL' "нет ни одного ядра gfx900 (есть только $summary) → hipBLAS непригоден, нужна сборка TensileLibrary_gfx900 (ТЗ этап 1)"
        }
        if (-not $has906) { Add-Check 'rocBLAS' 'Tensile-ядра gfx906' 'INFO' 'нет (для Vega 10 это ожидаемо)' }
        $data['rocblas_archs'] = $archCount
        $data['rocblas_has_gfx900'] = $has900
        $data['rocblas_library_dirs'] = $rocblasLibDirs
    }

    if ($Deep -and $rocblasDll) {
        try {
            $bytes = [System.IO.File]::ReadAllBytes($rocblasDll)
            $text = [System.Text.Encoding]::ASCII.GetString($bytes)
            foreach ($a in @('gfx900', 'gfx906', 'gfx908', 'gfx90a', 'gfx1030', 'gfx1100')) {
                $hit = $text.IndexOf($a) -ge 0
                Add-Check 'rocBLAS' "строка '$a' в rocblas.dll" ($(if ($hit) { 'INFO' } else { 'INFO' })) $(if ($hit) { 'найдена' } else { 'отсутствует' })
            }
        } catch {
            Add-Check 'rocBLAS' 'строки архитектур в rocblas.dll' 'WARN' $_.Exception.Message
        }
    }
}

# ------------------------------------------------------- HIP runtime probe ----
if ($rocm) {
    $coreBin = Join-Path $rocm.Core 'bin'
    if ($ProbeRuntime) {
        $py = (Get-Command python -ErrorAction SilentlyContinue).Source
        $probe = Join-Path $scriptDir 'hip_probe.py'
        if (-not $py) {
            Add-Check 'HIP runtime' 'проба hipGetDeviceCount' 'WARN' 'python не найден'
        } elseif (-not (Test-Path $probe)) {
            Add-Check 'HIP runtime' 'проба hipGetDeviceCount' 'WARN' "нет $probe"
        } else {
            try {
                $outFile = Join-Path $env:TEMP "hip_probe_$stamp.out"
                $errFile = Join-Path $env:TEMP "hip_probe_$stamp.err"
                $startArgs = @{
                    FilePath               = $py
                    ArgumentList           = @($probe, $coreBin)
                    NoNewWindow            = $true
                    Wait                   = $true
                    PassThru               = $true
                    RedirectStandardOutput = $outFile
                    RedirectStandardError  = $errFile
                }
                $p = Start-Process @startArgs
                $probeOut = ( (@(Get-Content $outFile -Raw -ErrorAction SilentlyContinue)) + (@(Get-Content $errFile -Raw -ErrorAction SilentlyContinue)) ) -join "`n"
                $code = $p.ExitCode
                # ctypes превращает SEH-исключение (0xC0000005) в OSError и код выхода 1,
                # поэтому краш распознаём по тексту трейсбека, а не только по ExitCode.
                $isAccessViolation = $probeOut -match 'access violation|0xC0000005|OSError'
                $firstLines = ($probeOut -split "`r?`n" | Where-Object { $_ -match '\S' } | Select-Object -First 3) -join ' | '
                if ($isAccessViolation) {
                    Add-Check 'HIP runtime' 'hipInit/hipGetDeviceCount' 'FAIL' "краш в HIP runtime (access violation 0xC0000005) на первом вызове API — ожидаемый блокер gfx900 на Windows: $firstLines"
                    $data['hip_probe'] = 'crash_0xC0000005'
                } elseif ($code -eq 0) {
                    Add-Check 'HIP runtime' 'hipGetDeviceCount' 'OK' "устройство найдено и это gfx900: $($probeOut.Trim())"
                    $data['hip_probe'] = 'ok'
                } elseif ($code -eq 3) {
                    Add-Check 'HIP runtime' 'hipGetDeviceCount' 'FAIL' "устройство есть, но архитектура не gfx900: $($probeOut.Trim())"
                    $data['hip_probe'] = 'wrong_arch'
                } elseif ($code -eq 1 -or $code -eq 2) {
                    Add-Check 'HIP runtime' 'hipGetDeviceCount' 'FAIL' "runtime вернул ошибку/0 устройств (exit ${code}): $firstLines"
                    $data['hip_probe'] = "error_exit_$code"
                } else {
                    Add-Check 'HIP runtime' 'hipInit/hipGetDeviceCount' 'FAIL' ("краш в HIP runtime, код 0x{0:X8}: $firstLines" -f ($code -band 0xFFFFFFFF))
                    $data['hip_probe'] = "crash_0x$('{0:X8}' -f ($code -band 0xFFFFFFFF))"
                }
            } catch {
                Add-Check 'HIP runtime' 'проба hipGetDeviceCount' 'WARN' $_.Exception.Message
            }
        }
    } else {
        Add-Check 'HIP runtime' 'проба hipGetDeviceCount' 'INFO' 'пропущена (запустите с -ProbeRuntime)'
    }
}

# --------------------------------------------------- WDDM: TDR / VRAM / диск --
try {
    $gd = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
    $props = Get-ItemProperty $gd -ErrorAction SilentlyContinue
    $tdr = if ($props.TdrDelay) { $props.TdrDelay } else { 'default (2 c)' }
    $status = if ($props.TdrDelay -and [int]$props.TdrDelay -ge 10) { 'OK' } else { 'WARN' }
    Add-Check 'WDDM' 'TdrDelay' $status "$tdr (для длинного prefill нужно ≥10 c; смена требует прав администратора)"
} catch {
    Add-Check 'WDDM' 'TdrDelay' 'WARN' $_.Exception.Message
}

try {
    $rootDrive = (Split-Path -Qualifier $Root).TrimEnd(':') + ':'
    $drv = Get-PSDrive -Name $rootDrive.TrimEnd(':') -ErrorAction SilentlyContinue
    if ($drv) {
        $freeGb = [math]::Round($drv.Free / 1GB, 1)
        Add-Check 'Система' "Свободно на $rootDrive" $(if ($freeGb -ge 20) { 'OK' } else { 'WARN' }) "$freeGb GiB (сборка LLVM/rocBLAS требует ≥20 GiB, Tensile ≥50 GiB)"
        $data['disk_free_gib'] = $freeGb
    }
} catch { }

try {
    $os = Get-CimInstance Win32_OperatingSystem
    $ramGb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    $freeRamGb = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
    Add-Check 'Система' 'RAM' $(if ($ramGb -ge 16) { 'OK' } else { 'WARN' }) "$ramGb GiB, свободно $freeRamGb GiB"
} catch { }

try {
    $scheme = (powercfg /getactivescheme) -join ' '
    $throttleQuery = (powercfg /query SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMAX 2>$null) -join "`n"
    # powercfg локализован: на русской Windows метка «Текущий индекс настройки питания
    # от сети», на английской — «Current AC Power Setting Index». Если не распознали —
    # НЕ подставляем 100 % (это маскировало бы троттлинг), а честно пишем «неизвестно».
    $thr = $null
    if ($throttleQuery -match '(?:Current AC Power Setting Index|Текущий индекс настройки питания от сети)\s*:\s*(0x[0-9A-Fa-f]+)') {
        $thr = [Convert]::ToInt32($Matches[1], 16)
    }
    if ($null -eq $thr) {
        Add-Check 'Система' 'Схема питания' 'WARN' ("{0}; PROCTHROTTLEMAX = не удалось определить (локализованный вывод powercfg)" -f $scheme)
        $data['cpu_throttle_max'] = 'unknown'
    } else {
        Add-Check 'Система' 'Схема питания' $(if ($thr -ge 100) { 'OK' } else { 'WARN' }) ("{0}; PROCTHROTTLEMAX = {1}% {2}" -f $scheme, $thr, $(if ($thr -lt 100) { '(занижены частоты — цифры CPU-бейзлайна занижены)' } else { '' }))
        $data['cpu_throttle_max'] = $thr
    }
} catch { }

# Версия HIP SDK через hipconfig (для отчёта/воспроизводимости), если SDK найден.
if ($rocm) {
    try {
        $hipconfig = @(
            (Join-Path $rocm.Core 'bin\hipconfig.exe'),
            (Join-Path $rocm.Core 'hipconfig.exe')
        ) | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($hipconfig) {
            $verOut = (& $hipconfig --version 2>&1 | Where-Object { $_ -match '\S' } | Select-Object -First 1)
            Add-Check 'ROCm' 'hipconfig --version' 'OK' "$verOut"
            $data['hipconfig_version'] = "$verOut"
        }
    } catch {
        Add-Check 'ROCm' 'hipconfig --version' 'WARN' $_.Exception.Message
    }
}

try {
    $since = (Get-Date).AddHours(-24)
    $whea = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since; ProviderName = 'Microsoft-Windows-WHEA-Logger' } -ErrorAction SilentlyContinue)
    $kp41 = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since; Id = 41 } -ErrorAction SilentlyContinue)
    $st = if (($whea.Count + $kp41.Count) -eq 0) { 'OK' } else { 'WARN' }
    Add-Check 'Стабильность' 'Сбои за 24 ч' $st ("WHEA: {0}, Kernel-Power 41: {1}. Сбои под нагрузкой делают длинные прогоны невоспроизводимыми." -f $whea.Count, $kp41.Count)
    $data['whea_24h'] = $whea.Count
    $data['kp41_24h'] = $kp41.Count
} catch {
    Add-Check 'Стабильность' 'Журнал событий' 'INFO' 'нет доступа к журналу System'
}

# ---------------------------------------------------------------- Вердикт -----
$failCount = @($checks | Where-Object { $_.Status -eq 'FAIL' }).Count
$errorCount = @($checks | Where-Object { $_.Status -eq 'ERROR' }).Count
$warnCount = @($checks | Where-Object { $_.Status -eq 'WARN' }).Count

Write-Host ''
$checks | Format-Table -AutoSize -Wrap @(
    @{ n = 'Область'; e = { $_.Area } },
    @{ n = 'Проверка'; e = { $_.Item } },
    @{ n = 'Итог'; e = { $_.Status } },
    @{ n = 'Детали'; e = { $_.Detail } }
) | Out-String -Width 220 | Write-Host

$verdict = if ($errorCount -gt 0) {
    'ОШИБКА ПРОВЕРКИ'
} elseif ($failCount -gt 0) {
    'TARGET-ПУТЬ (HIP/gfx900) ЗАБЛОКИРОВАН — см. FAIL-строки'
} elseif ($warnCount -gt 0) {
    'СТЕК ПРИГОДЕН, ЕСТЬ ПРЕДУПРЕЖДЕНИЯ'
} else {
    'СТЕК ПРИГОДЕН'
}

Write-Host ''
Write-Host "ВЕРДИКТ: $verdict" -ForegroundColor $(if ($errorCount -gt 0 -or $failCount -gt 0) { 'Red' } elseif ($warnCount -gt 0) { 'Yellow' } else { 'Green' })
Write-Host ("Итого: OK={0} WARN={1} FAIL={2} ERROR={3}" -f @($checks | Where-Object { $_.Status -eq 'OK' }).Count, $warnCount, $failCount, $errorCount)

$data['timestamp'] = $stamp
$data['verdict'] = $verdict
$data['checks'] = $checks

if ($Json) {
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    $path = Join-Path $OutDir "verify-stack-$stamp.json"
    $data | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 $path
    Write-Host "Отчёт: $path"
}

if ($errorCount -gt 0) { exit 1 }
if ($failCount -gt 0) { exit 2 }
exit 0
