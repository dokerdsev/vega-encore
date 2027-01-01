# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# hip-kernel-bringup.ps1 — bring-up HIP-ядра на ДРАЙВЕРНОМ рантайме (C:\Windows\System32\amdhip64.dll).
#
# Зачем отдельный скрипт: портативные wheels ROCm 7.x gfx900 не поддерживают (см.
# docs/development-story.md), а драйвер Adrenalin ставит в System32 свой HIP 5.7 runtime, который эту
# карту видит и исполняет ядра. Но 5.7-рантайм не экспортирует версионированные
# символы R06xx, на которые рассчитаны заголовки HIP SDK 7.x, поэтому линковать нужно
# через import-lib, сгенерированный прямо из системной DLL.
#
# Что делает:
#   1. находит C:\Windows\System32\amdhip64.dll, печатает версию;
#   2. генерирует amdhip64.def/lib из экспортов этой DLL (dumpbin + lib);
#   3. компилирует tests\add_arrays.hip (clang++ из портативного HIP SDK, gfx900, code object v4);
#   4. запускает и печатает результат самопроверки ядра (a+b против CPU-эталона).
#
# Пример:
#   powershell -ExecutionPolicy Bypass -File .\scripts\hip-kernel-bringup.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\hip-kernel-bringup.ps1 -CodeObjectVersion 4 -Keep

[CmdletBinding()]
param(
    [string]$DriverDll = 'C:\Windows\System32\amdhip64.dll',
    [string]$Source = '',
    [string]$WorkDir = 'N:\vega-hip\bringup',
    [int]$CodeObjectVersion = 4,
    [switch]$Keep
)

$ErrorActionPreference = 'Stop'

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path } else { (Get-Location).Path }
$projectRoot = Split-Path -Parent $scriptDir
if (-not $Source) { $Source = Join-Path $projectRoot 'tests\add_arrays.hip' }

function Step([string]$t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }
function Ok([string]$t) { Write-Host "    OK   $t" -ForegroundColor Green }
function Info([string]$t) { Write-Host "    ..   $t" -ForegroundColor DarkGray }
function Fail([string]$t) { Write-Host "    FAIL $t" -ForegroundColor Red; exit 1 }

Step "Драйверный HIP runtime"
if (-not (Test-Path $DriverDll)) { Fail "нет $DriverDll — драйвер не поставляет HIP runtime" }
$dll = Get-Item $DriverDll
Ok ("{0} ({1:N0} байт, версия {2})" -f $dll.FullName, $dll.Length, $dll.VersionInfo.FileVersion)

Step "Окружение (портативный MSVC + clang из HIP SDK)"
$env:VEGA_ROOT = if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' }
. (Join-Path $scriptDir 'env.ps1')
$core = $env:ROCM_PATH
$clang = Join-Path $core 'lib\llvm\bin\clang++.exe'
if (-not (Test-Path $clang)) { Fail "нет clang++ в $core" }
Ok "clang++: $clang"
$env:PATH = (Join-Path $core 'lib\llvm\bin') + ';' + (Join-Path $core 'bin') + ';' + $env:PATH

Step "Import-lib из системной amdhip64.dll (обход отсутствия R06xx символов)"
New-Item -ItemType Directory -Force $WorkDir | Out-Null
$dumpbin = (Get-Command dumpbin.exe -ErrorAction SilentlyContinue).Source
$lib = (Get-Command lib.exe -ErrorAction SilentlyContinue).Source
if (-not $dumpbin -or -not $lib) { Fail 'dumpbin/lib не найдены — нужен env.ps1 (портативный MSVC)' }
$exports = (& $dumpbin /exports $DriverDll 2>&1 | Out-String)
$names = @($exports -split "`r?`n" | Where-Object { $_ -match '^\s+\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+(\S+)\s*$' } | ForEach-Object { $Matches[1] } | Sort-Object -Unique)
if ($names.Count -eq 0) { Fail 'не удалось разобрать экспорты amdhip64.dll' }
Info "экспортов найдено: $($names.Count)"
$defPath = Join-Path $WorkDir 'amdhip64.def'
$libPath = Join-Path $WorkDir 'amdhip64.lib'
$def = "LIBRARY amdhip64.dll`r`nEXPORTS`r`n" + (($names | ForEach-Object { "  $_" }) -join "`r`n")
[System.IO.File]::WriteAllText($defPath, $def, (New-Object System.Text.UTF8Encoding($false)))
& $lib /def:$defPath /machine:x64 "/out:$libPath" *> $null
if (-not (Test-Path $libPath)) { Fail "lib не создал $libPath" }
Ok "import-lib: $libPath"

Step "Компиляция ядра ($($Source))"
$exe = Join-Path $WorkDir 'add_arrays_driver.exe'
$covFlag = '-mcode-object-version=' + $CodeObjectVersion
& $clang -x hip --offload-arch=gfx900 --hip-path=$core $covFlag -I"$core\include" $Source -o $exe -L"$WorkDir" -lamdhip64 2>&1 | ForEach-Object { Write-Host "      $_" }
if (-not (Test-Path $exe)) { Fail 'компиляция не дала exe' }
Ok ("exe: {0:N0} байт (code object v{1})" -f (Get-Item $exe).Length, $CodeObjectVersion)

Step "Запуск на driver-рантайме"
Push-Location $WorkDir
try {
    $out = & $exe 2>&1 | Out-String
    $code = $LASTEXITCODE
} finally { Pop-Location }
($out.Trim() -split "`r?`n") | ForEach-Object { Write-Host "      $_" }
if ($code -ne 0) { Fail "ядро не отработало (exit=$code)" }
if ($out -notmatch 'RESULT: OK') { Fail 'ядро отработало, но самопроверка не OK' }
Ok 'ядро исполнено на GPU, a+b совпало с CPU-эталоном'

if (-not $Keep) {
    Remove-Item (Join-Path $WorkDir '*.def') -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $WorkDir '*.exp') -ErrorAction SilentlyContinue
}
Write-Host ''
Write-Host 'ГОТОВО: HIP-ядро работает на драйверном рантайме.' -ForegroundColor Green
Write-Host 'Ядро работает. Для llama.cpp на этом рантайме нужна прослойка amdhip64_7.dll (shim/) и сборка с code object v4 — см. docs/development-story.md.'
exit 0
