# SPDX-License-Identifier: MIT
# Copyright (c) 2027 Vega Encore contributors
# build-gfx900-mmq.ps1 — собрать РАБОЧУЮ HIP-сборку llama.cpp для gfx900 под Windows.
#
# Конфигурация (проверена в v1.0.0):
#   * clang++ из HIP SDK 7.2.1, --offload-arch=gfx900;
#   * -mcode-object-version=4  (драйверный HIP 5.7 не принимает code object v5/v6);
#   * --no-offload-compress;
#   * -DGGML_CUDA_FORCE_MMQ    (prefill идёт через MMQ-ядра ggml, не в rocBLAS);
#   * после сборки в bin копируется прослойка amdhip64_7.dll (из shim/out или из
#     N:\vega-hip\build\hip\bin), без неё бинарники HIP SDK 7.x на 5.7-рантайм не загрузятся.
#
# Запуск:
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-gfx900-mmq.ps1
#   powershell -ExecutionPolicy Bypass -File .\scripts\build-gfx900-mmq.ps1 -Jobs 3 -Keep
#
# Требует: $env:VEGA_ROOT (каталог с rocm-7.2.1\, src\llama.cpp, build\) — по умолчанию N:\vega-hip.

[CmdletBinding()]
param(
    [string]$VegaRoot = '',
    [string]$LlamaSrc = '',
    [string]$BuildDir = '',
    [int]$Jobs = 3,
    [switch]$ForceReconfigure,
    [switch]$SkipShimCopy
)

$ErrorActionPreference = 'Continue'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($MyInvocation.MyCommand.Path) { Split-Path -Parent $MyInvocation.MyCommand.Path } else { (Get-Location).Path }
$projectRoot = Split-Path -Parent $scriptDir

if (-not $VegaRoot) { $VegaRoot = if ($env:VEGA_ROOT) { $env:VEGA_ROOT } else { 'N:\vega-hip' } }
if (-not $LlamaSrc) { $LlamaSrc = Join-Path $VegaRoot 'src\llama.cpp' }
if (-not $BuildDir) { $BuildDir = Join-Path $VegaRoot 'build\hip' }
$env:VEGA_ROOT = $VegaRoot

function Step([string]$t) { Write-Host ''; Write-Host "==> $t" -ForegroundColor Cyan }
function Info([string]$t) { Write-Host "    ..   $t" -ForegroundColor DarkGray }
function Fail([string]$t) { Write-Host "    FAIL $t" -ForegroundColor Red; exit 1 }

Step 'Окружение (портативный MSVC + clang из HIP SDK)'
. (Join-Path $scriptDir 'env.ps1')
$core = $env:ROCM_PATH
if (-not (Test-Path (Join-Path $core 'lib\llvm\bin\clang++.exe'))) { Fail "нет clang++ в $core — запустите scripts\fetch-deps.ps1" }
$env:HIP_PLATFORM = 'amd'
$env:PATH = (Join-Path $core 'lib\llvm\bin') + ';' + (Join-Path $core 'bin') + ';' + $env:PATH
Info "VEGA_ROOT = $VegaRoot"
Info "llama.cpp  = $LlamaSrc"

if (-not (Test-Path (Join-Path $LlamaSrc 'CMakeLists.txt'))) { Fail "нет исходников llama.cpp в $LlamaSrc (scripts\fetch-deps.ps1)" }
if (-not (Test-Path (Join-Path $core 'lib\amdhip64.lib'))) {
    # в wheel-раскладке import-lib может лежать в lib\
    Info 'amdhip64.lib не в lib\ — проверит CMake/hipBLAS'
}

$flags = '--offload-arch=gfx900 --hip-path=' + ($core -replace '\\', '/') +
         ' -I' + (($core -replace '\\', '/') + '/include') +
         ' -mcode-object-version=4 --no-offload-compress'
$logDir = Join-Path $VegaRoot 'results'
New-Item -ItemType Directory -Force $logDir | Out-Null
$cfgLog = Join-Path $logDir 'build-mmq-configure.log'
$buildLog = Join-Path $logDir 'build-mmq-build.log'

Step 'Конфигурация CMake (GGML_HIP=ON, gfx900, cov4, FORCE_MMQ)'
$needCfg = $ForceReconfigure -or -not (Test-Path (Join-Path $BuildDir 'build.ninja'))
if ($needCfg) {
    $quoted = '"' + $flags + '"'
    $cmd = 'cmake -S "' + $LlamaSrc + '" -B "' + $BuildDir + '" -G Ninja' +
           ' -DCMAKE_BUILD_TYPE=Release' +
           ' -DGGML_HIP=ON -DGGML_HIP_GRAPHS=OFF -DGGML_CUDA_FORCE_MMQ=ON' +
           ' -DCMAKE_C_COMPILER="' + (Join-Path $core 'lib\llvm\bin\clang.exe') + '"' +
           ' -DCMAKE_CXX_COMPILER="' + (Join-Path $core 'lib\llvm\bin\clang++.exe') + '"' +
           ' -DCMAKE_CXX_FLAGS=' + $quoted +
           ' > "' + $cfgLog + '" 2>&1'
    $p = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', $cmd) -NoNewWindow -Wait -PassThru
    if ($p.ExitCode -ne 0) { Get-Content $cfgLog | Select-Object -Last 15 | ForEach-Object { Write-Host "      $_" }; Fail 'CMake configure failed' }
    Info 'configure OK'
} else {
    Info 'используется существующая конфигурация (передайте -ForceReconfigure для пересоздания)'
}

Step "Сборка (-j $Jobs, ~40-60 мин; лог: $buildLog)"
$cmd = 'cmake --build "' + $BuildDir + '" --config Release -j ' + $Jobs + ' --target llama-cli llama-bench llama-server > "' + $buildLog + '" 2>&1'
$p = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', $cmd) -NoNewWindow -Wait -PassThru
if ($p.ExitCode -ne 0) { Get-Content $buildLog | Select-Object -Last 20 | ForEach-Object { Write-Host "      $_" }; Fail 'build failed' }

$bin = Join-Path $BuildDir 'bin'
if (-not (Test-Path (Join-Path $bin 'llama-cli.exe'))) { Fail "нет $bin\llama-cli.exe" }
Info "bin: $bin"

Step 'Прослойка amdhip64_7.dll'
if ($SkipShimCopy) { Info 'пропущено (-SkipShimCopy)' }
else {
    $shimSrc = Join-Path $projectRoot 'shim\out\amdhip64_7.dll'
    if (-not (Test-Path $shimSrc)) { $shimSrc = Join-Path (Join-Path $VegaRoot 'build\hip\bin') 'amdhip64_7.dll' }
    if (Test-Path $shimSrc) {
        Copy-Item $shimSrc (Join-Path $bin 'amdhip64_7.dll') -Force
        Info "скопирована: $shimSrc"
    } else {
        Write-Host '    ВНИМАНИЕ: не найден amdhip64_7.dll. Соберите shim/build-shim.ps1 и повторите.' -ForegroundColor Yellow
    }
}

Write-Host ''
Write-Host 'ГОТОВО. Проверка:' -ForegroundColor Green
Write-Host "  . .\scripts\hip-env.ps1"
Write-Host "  & '$bin\llama-cli.exe' --list-devices   # ROCm0: Radeon RX Vega"
Write-Host '  powershell -ExecutionPolicy Bypass -File .\scripts\hip-llamacpp-smoke.ps1'
exit 0
