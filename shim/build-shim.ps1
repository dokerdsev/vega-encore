# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# build-shim.ps1 — собрать amdhip64_7.dll-прослойку над драйверным HIP 5.7 runtime.
#
# Зачем: llama.cpp/rocBLAS собраны против HIP SDK 7.x и импортируют из amdhip64_7.dll
# версионированный символ hipGetDevicePropertiesR0600, которого в 5.7 нет. Прослойка:
#   * все экспорты системной C:\Windows\System32\amdhip64.dll переадресуются как есть
#     (EXPORTS name=amdhip64.name в .def);
#   * hipGetDevicePropertiesR0600 реализуется здесь: вызов 5.7-функции + перекладка
#     полей старой структуры в новую (сгенерировано gen_shim.py).
#
# ВНИМАНИЕ: значения по умолчанию содержат пути автора (N:\vega-hip\bringup,
# N:\vega-hip\rocm-7.2.1\_rocm_sdk_core). Если у вас другая раскладка — передайте
# -WorkDir и -HipSdkCore явно.
#
# Пример:
#   powershell -ExecutionPolicy Bypass -File .\shim\build-shim.ps1
# Результат: .\shim\out\amdhip64_7.dll (+ .def/.lib). Требует env.ps1 (MSVC) и
# import-lib системной DLL (генерируется scripts/hip-kernel-bringup.ps1 или здесь же).

[CmdletBinding()]
param(
    [string]$DriverDll = 'C:\Windows\System32\amdhip64.dll',
    [string]$WorkDir = 'N:\vega-hip\bringup',
    [string]$OutDir = '',
    [string]$HipSdkCore = ''
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path } else { (Get-Location).Path }
$projectRoot = Split-Path -Parent $scriptDir
if (-not $OutDir) { $OutDir = Join-Path $scriptDir 'out' }
if (-not $HipSdkCore) { $HipSdkCore = if ($env:ROCM_PATH) { $env:ROCM_PATH } else { 'N:\vega-hip\rocm-7.2.1\_rocm_sdk_core' } }
$src = Join-Path $scriptDir 'amdhip64_7_shim.c'
if (-not (Test-Path $src)) { throw "нет исходника shim: $src (сгенерируйте gen_shim.py)" }

function Step([string]$t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }
function Info([string]$t) { Write-Host "    ..   $t" -ForegroundColor DarkGray }
function Fail([string]$t) { Write-Host "    FAIL $t" -ForegroundColor Red; exit 1 }

Step 'Окружение (портативный MSVC)'
if (-not $env:VEGA_ROOT) { $env:VEGA_ROOT = 'N:\vega-hip' }
. (Join-Path $projectRoot 'scripts\env.ps1')
$dumpbin = (Get-Command dumpbin.exe -ErrorAction SilentlyContinue).Source
$lib = (Get-Command lib.exe -ErrorAction SilentlyContinue).Source
$cl = (Get-Command cl.exe -ErrorAction SilentlyContinue).Source
if (-not $dumpbin -or -not $lib -or -not $cl) { Fail 'нужны cl/dumpbin/lib (env.ps1)' }

Step 'Импорт-библиотека системной amdhip64.dll'
New-Item -ItemType Directory -Force $WorkDir | Out-Null
$libPath = Join-Path $WorkDir 'amdhip64.lib'
$defSystem = Join-Path $WorkDir 'amdhip64_sys.def'
$exports = (& $dumpbin /exports $DriverDll 2>&1 | Out-String)
$names = @($exports -split "`r?`n" | Where-Object { $_ -match '^\s+\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+(\S+)\s*$' } | ForEach-Object { $Matches[1] } | Sort-Object -Unique)
if ($names.Count -eq 0) { Fail 'не удалось разобрать экспорты системной DLL' }
$defSys = "LIBRARY amdhip64.dll`r`nEXPORTS`r`n" + (($names | ForEach-Object { "  $_" }) -join "`r`n")
[System.IO.File]::WriteAllText($defSystem, $defSys, (New-Object System.Text.UTF8Encoding($false)))
& $lib /def:$defSystem /machine:x64 "/out:$libPath" *> $null
if (-not (Test-Path $libPath)) { Fail "не создан $libPath" }
Info "экспортов: $($names.Count), import-lib: $libPath"

Step 'Сборка прослойки amdhip64_7.dll'
New-Item -ItemType Directory -Force $OutDir | Out-Null
$shimDef = Join-Path $OutDir 'amdhip64_7_shim.def'
$lines = @('LIBRARY amdhip64_7.dll', 'EXPORTS')
foreach ($n in $names) {
    # own implementation takes precedence; everything else forwards to the driver runtime
    if ($n -eq 'hipGetDevicePropertiesR0600') { continue }
    $lines += "  $n=amdhip64.$n"
}
$lines += '  hipGetDevicePropertiesR0600'
 $lines += '  hipExtGetLastError'
[System.IO.File]::WriteAllText($shimDef, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
$outDll = Join-Path $OutDir 'amdhip64_7.dll'
Remove-Item $outDll -ErrorAction SilentlyContinue
$hipInclude = Join-Path $HipSdkCore 'include'
$clArgs = @(
    '/nologo', '/LD', '/O2', '/MD', '/EHsc', '/TP',
    "/I$hipInclude",
    $src,
    "/Fe$outDll",
    '/link', "/DEF:$shimDef", "/OUT:$outDll", $libPath,
    'user32.lib', 'advapi32.lib', 'shell32.lib', 'ole32.lib', 'ws2_32.lib'
)
& $cl @clArgs 2>&1 | ForEach-Object { Write-Host "      $_" }
if (-not (Test-Path $outDll)) { Fail 'прослойка не собралась' }
Info ("amdhip64_7.dll: {0:N0} байт" -f (Get-Item $outDll).Length)

Step 'Проверка: hipGetDevicePropertiesR0600 через прослойку (ctypes)'
$py = (Get-Command python -ErrorAction SilentlyContinue).Source
if ($py) {
    $check = Join-Path $OutDir 'check_props.py'
    $pyCode = @'
import ctypes, sys
dll = sys.argv[1]
h = ctypes.CDLL(dll)
print('hipInit:', h.hipInit(0))
n = ctypes.c_int(0); print('hipGetDeviceCount:', h.hipGetDeviceCount(ctypes.byref(n)), n.value)
buf = ctypes.create_string_buffer(4096)
r = h.hipGetDevicePropertiesR0600(buf, 0)
raw = bytes(buf)
name = raw[:256].split(b'\x00', 1)[0].decode(errors='replace')
arch = raw[raw.find(b'gfx'):raw.find(b'\x00', raw.find(b'gfx'))].decode(errors='replace') if b'gfx' in raw else '<none>'
print('R0600 rc:', r, '| name:', name, '| gcnArchName:', arch)
sys.exit(0 if r == 0 and name and arch.startswith('gfx900') else 1)
'@
    [System.IO.File]::WriteAllText($check, $pyCode, (New-Object System.Text.UTF8Encoding($false)))
    $out = & $py $check $outDll 2>&1 | Out-String
    ($out.Trim() -split "`r?`n") | ForEach-Object { Write-Host "      $_" }
    if ($LASTEXITCODE -ne 0) { Fail 'R0600 через прослойку не отдал gfx900' }
} else { Info 'python не найден — проверка пропущена' }

Write-Host ''
Write-Host "ГОТОВО: $outDll" -ForegroundColor Green
Write-Host 'Дальше: положить прослойку рядом с ggml-hip.dll (build\hip\bin) и собрать ggml-hip с -mcode-object-version=4 (см. docs/11-diary.md, запись 9).'
exit 0
